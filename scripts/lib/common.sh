#!/usr/bin/env bash
# scripts/lib/common.sh — shared helpers for run_dev.sh / launch.sh / deploy.sh.
# Sourced, not executed. Assumes WORKSPACE is already set by the caller, and
# that config/project.env has already been sourced (for PROJECT_NAME/REGISTRY).

# Image tag names, derived from config/project.env's PROJECT_NAME/REGISTRY.
isaac_infra::set_image_vars() {
    DEV_IMAGE="${REGISTRY}/${PROJECT_NAME}:dev"
    CACHED="cached_isaac_run_dev_image_local:latest"
    CACHED_LOCAL="cached_isaac_run_dev_image_local_${PROJECT_NAME}:latest"
}

# OCI annotations describing what an image was built from, as `docker build`
# arguments, one per line. Template version has no OCI key, so it gets a
# reverse-DNS one. https://github.com/opencontainers/image-spec/blob/main/annotations.md
# ref.name and version are always set, to replace the base image's Ubuntu ones.
# version is `git describe` against the project's own semver tags (not
# template/*): the tag itself on a tagged commit, e.g. 1.2.0-4-gabc1234 after
# it, and empty if no such tag is reachable.
isaac_infra::oci_label_args() {
    local source revision version
    source="${CI_PROJECT_URL:-$(git -C "${WORKSPACE}" remote get-url origin 2>/dev/null \
        | sed -E 's#^git@([^:]+):#https://\1/#; s#\.git$##')}"
    revision="$(git -C "${WORKSPACE}" rev-parse HEAD 2>/dev/null || true)"
    version="$(git -C "${WORKSPACE}" describe --tags \
        --match '[0-9]*.[0-9]*.[0-9]*' --match 'v[0-9]*.[0-9]*.[0-9]*' 2>/dev/null || true)"
    printf -- '--label\n%s\n' \
        "org.opencontainers.image.title=${PROJECT_NAME}" \
        "org.opencontainers.image.ref.name=${PROJECT_NAME}" \
        "org.opencontainers.image.version=${version}" \
        "org.opencontainers.image.created=$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
        "org.opencontainers.image.vendor=OR-X" \
        "ch.uzh.bal-orx.template.version=$(cat "${WORKSPACE}/scripts/TEMPLATE_VERSION")"
    [[ -z "${source}" ]] || printf -- '--label\n%s\n' "org.opencontainers.image.source=${source}"
    [[ -z "${revision}" ]] || printf -- '--label\n%s\n' "org.opencontainers.image.revision=${revision}"
}

# Tag a copy of a local image carrying the labels above. The isaac-ros CLI
# passes no custom build args, so the labels cannot come from Dockerfile.orx;
# this FROM-only build changes the image config and adds no layer.
# Args: $1 = local source image; the rest are passed to `docker build` (-t ...).
isaac_infra::label_image() {
    local image="$1"; shift
    local -a labels
    mapfile -t labels < <(isaac_infra::oci_label_args)
    printf 'FROM %s\n' "${image}" \
        | docker build --quiet --provenance=false "${labels[@]}" "$@" - >/dev/null
}

# Push a local image as <image>-<arch>, then point <image> at a manifest list
# of every <image>-<arch> in the registry. Each platform thereby adds itself to
# the shared tag instead of replacing the other's, and `docker pull <image>`
# resolves to the puller's platform.
# Args: $1 = image reference with tag, present locally.
isaac_infra::push_multiarch() {
    local image="$1" arch a
    local -a sources=()
    arch=$(docker image inspect --format '{{.Architecture}}' "${image}")
    docker tag "${image}" "${image}-${arch}"
    docker push "${image}-${arch}"
    for a in amd64 arm64; do
        if docker buildx imagetools inspect "${image}-${a}" &>/dev/null; then
            sources+=("${image}-${a}")
        fi
    done
    echo "[isaac-infra] Pointing ${image} at ${sources[*]}" >&2
    docker buildx imagetools create --tag "${image}" "${sources[@]}"
}

# Build a docker-args temp file: static flags from config/dockerargs +
# CYCLONEDDS_URI resolved from $CYCLONEDDS_PROFILE or the workspace default.
# Echoes the temp file path on stdout; caller is responsible for cleanup.
# Args: $1 = optional leading line to prepend (e.g. "--detach"), may be empty.
isaac_infra::build_docker_args_file() {
    local prepend="${1:-}"
    local out
    out=$(mktemp)
    [[ -n "${prepend}" ]] && echo "${prepend}" >> "${out}"
    grep -v '^\s*#' "${WORKSPACE}/config/dockerargs" | grep -v '^\s*$' >> "${out}"
    if [[ -n "${CYCLONEDDS_PROFILE:-}" ]]; then
        [[ -f "${CYCLONEDDS_PROFILE}" ]] || {
            echo "[isaac-infra] ERROR: CYCLONEDDS_PROFILE not found: ${CYCLONEDDS_PROFILE}" >&2
            exit 1
        }
        echo "-v ${CYCLONEDDS_PROFILE}:/cyclone_profile.xml:ro" >> "${out}"
        echo "-e CYCLONEDDS_URI=/cyclone_profile.xml" >> "${out}"
        echo "[isaac-infra] Using external CycloneDDS profile: ${CYCLONEDDS_PROFILE}" >&2
    else
        echo "-e CYCLONEDDS_URI=/workspaces/isaac_ros-dev/config/cyclone_profile.xml" >> "${out}"
    fi
    echo "${out}"
}

# ── ISAAC_ROS_WS: one variable, two irreconcilable meanings ──────────────────
# The Isaac ROS CLI derives both its config lookups and the container's
# bind-mount source from $ISAAC_ROS_WS, and the two want different values.
#
# Config lookups (all anchored inside the repo, all needing scripts/):
#   a. isaac_ros_cli/config/loader.py — $ISAAC_ROS_WS/.isaac-ros-cli/config.yaml
#      (WORKSPACE scope). Sidestepped entirely by this template: the generated
#      config is written to the USER scope instead — see render_cli_config.
#   b. isaac_ros_common_config_utils.py — $ISAAC_ROS_WS/../scripts/.build_image_layers.yaml
#      is the ONLY candidate (this file is byte-identical from CLI 2.3.0 to
#      2.7.0). It pins $ISAAC_ROS_WS to some child of the workspace root.
#   c. build_image_layers.py — tries $ISAAC_ROS_WS/../scripts/.isaac_ros_common-config
#      AND $ISAAC_ROS_WS/scripts/.isaac_ros_common-config, so it is satisfied by
#      either the workspace root or scripts/. This second candidate is what
#      makes the launch pass below possible.
#
# Mount source (needs the workspace ROOT):
#   d. commands/activate/docker.py's _get_isaac_ros_ws_from_environment() returns
#      $ISAAC_ROS_WS in preference to $ISAAC_DIR and passes it to run_dev.py as
#      --isaac-dir, which becomes `-v {isaac_dir}:/workspaces/isaac_ros-dev`.
#      --isaac-dir also outranks $ISAAC_DIR in run_dev.py's get_isaac_dir(), so
#      exporting ISAAC_DIR has no effect whatsoever on CLI 2.4.0+.
#
# CLI 2.3.0 preferred $ISAAC_DIR in (d), which is why a single
# ISAAC_ROS_WS=WORKSPACE/scripts used to satisfy everything. 2.4.0 inverted that
# preference, so scripts/ — not the workspace root — gets mounted at
# /workspaces/isaac_ros-dev: no src/, no config/, colcon builds nothing, and the
# image's baked-in /workspaces/isaac_ros-dev/config/... paths dangle.
#
# (b) and (d) are mutually exclusive, so the two phases are split into two
# separate `isaac-ros activate` invocations with different ISAAC_ROS_WS values.
# Both stay on the CLI's public flag surface — no reaching into isaac_ros_cli's
# Python modules, no calling run_dev.py directly:
#
#   phase   entry point                            ISAAC_ROS_WS   needs
#   build   isaac-ros activate --build-only        <root>/scripts b, c, (a via USER)
#   launch  isaac-ros activate --start-only        <root>         c, d, (a via USER)
#
# In the launch pass (b) misses and silently falls back to the CLI's own
# /etc/isaac-ros-cli/.build_image_layers.yaml. That is harmless, and deliberately
# so: run_dev.py only reads two things out of that file, and neither can differ
# for us. `image_key_order` feeds get_build_order(), whose output is then
# discarded because --use-cached-build-image replaces the computed image name
# with $CACHED outright; and `cache_from_registry_names` is
# nvcr.io/nvidia/isaac/ros in the stock file, identical to CACHE_FROM_REGISTRY_NAMES
# below. What the launch pass does still genuinely need is (c): run_dev.py's
# resolve_target_image() calls get_image_name(..., include_hash=True) BEFORE it
# honours --use-cached-build-image, and that exits 1 if the layer Dockerfiles
# cannot be resolved. They resolve because .isaac_ros_common-config is found via
# candidate (c2), and because build_image_layers.py anchors relative
# docker_search_dirs to that file's own directory — NOT to the process cwd, and
# not to --isaac-dir.
#
# Minimum CLI version: 2.7.0 (Isaac ROS 5.1, ROS 2 Lyrical base image). The
# workarounds below were verified against its sources.
ISAAC_CLI_MIN_VERSION="2.7.0"

# Fail early and legibly if the installed CLI predates --build-only/--start-only,
# rather than letting click report an unhelpful "no such option".
isaac_infra::require_cli_version() {
    local have
    have="$(dpkg-query -W -f='${Version}' isaac-ros-cli 2>/dev/null)" || return 0
    [[ -n "${have}" ]] || return 0
    dpkg --compare-versions "${have}" ge "${ISAAC_CLI_MIN_VERSION}" && return 0
    echo "[isaac-infra] ERROR: isaac-ros-cli ${have} is too old for this template." >&2
    echo "[isaac-infra] Need >= ${ISAAC_CLI_MIN_VERSION} (Isaac ROS 5.1). Projects on Isaac ROS 4.x stay on template 0.7." >&2
    exit 1
}

# Docker container name for this project's dev container. Derived, never stored
# as a literal — this is the single source of truth, used both to render the CLI
# config and to look the container up from launch.sh.
isaac_infra::container_name() {
    echo "${PROJECT_NAME}_dev_container"
}

# ── git-LFS false positive in the build pass ─────────────────────────────────
# Work around a spurious "LFS file ... is missing" abort in isaac-ros-cli's
# run_dev.py (2.4.0 to 2.7.0). TWO independent bugs have to line up for it to
# fire, which is why it reproduces on some machines and not others:
#
#   1. git-lfs <= 3.4.x computes the presence marker printed by `git lfs
#      ls-files` with a bare stat() of each repo-root-relative path, resolved
#      against the PROCESS cwd. Run from a subdirectory every stat misses, so
#      every file is reported '-' (pointer only) even when the real object is
#      checked out and correctly smudged. Fixed upstream in 3.5.0 — but Ubuntu
#      24.04 noble still ships 3.4.1, so stock Jetson/JetPack hosts have it.
#   2. run_dev.py's check_lfs_files() runs `git lfs ls-files` with cwd=isaac_dir
#      and then joins isaac_dir (== $ISAAC_ROS_WS) with each path it prints —
#      which are root-relative on every git-lfs version. The build pass pins
#      ISAAC_ROS_WS to WORKSPACE/scripts (see the ISAAC_ROS_WS block above), so
#      the join yields WORKSPACE/scripts/src/... instead of WORKSPACE/src/...
#
# Either bug alone is harmless. Bug 2's join sits behind a `if "-" in ...` gate
# that only bug 1 opens, and bug 1's bogus marker is otherwise only used to
# build a path that would have resolved anyway. Together, `isaac-ros activate
# --build-only` exits 1 on a fully intact checkout.
#
# Mirroring the LFS-bearing top-level workspace directories into scripts/ as
# symlinks makes that join land on the real file regardless of git-lfs version.
# Scoped to the directories `git lfs ls-files` actually reports — queried from
# the workspace ROOT, where the marker is irrelevant and the paths are correct
# on every version — so build/, install/ and log/ are never mirrored (they are
# not covered by the scripts/* .gitignore entries, and a gitignore rule ending
# in `/` does not match a symlink anyway). Symlinks only, not a bind mount, and
# irrelevant to the Docker build context: COPY paths there are anchored at
# WORKSPACE, not $ISAAC_ROS_WS. isaac_infra::activate_build removes them again
# as soon as the CLI returns, so they are not part of the tree's steady state.
declare -ga ISAAC_LFS_MIRRORS=()

isaac_infra::mirror_workspace_for_lfs_check() {
    ISAAC_LFS_MIRRORS=()
    command -v git-lfs >/dev/null 2>&1 || return 0
    git -C "${WORKSPACE}" rev-parse --git-dir >/dev/null 2>&1 || return 0

    local top link
    while read -r top; do
        [[ -n "${top}" && "${top}" != "scripts" ]] || continue
        [[ -d "${WORKSPACE}/${top}" ]] || continue
        link="${WORKSPACE}/scripts/${top}"
        # Refresh an existing symlink (repoints a stale/dangling one), create a
        # missing one, and never touch a real file or directory in scripts/.
        if [[ -L "${link}" ]]; then
            ln -sfn "../${top}" "${link}"
        elif [[ ! -e "${link}" ]]; then
            ln -s "../${top}" "${link}"
        else
            continue
        fi
        ISAAC_LFS_MIRRORS+=("${link}")
    done < <(git -C "${WORKSPACE}" lfs ls-files 2>/dev/null \
                 | sed -n 's|^[0-9a-f]* [-*] ||p' | cut -d/ -f1 | sort -u)
    # Explicit: under `set -e` a loop whose final body command is a false test
    # would otherwise return non-zero and abort the caller.
    return 0
}

# Remove only the symlinks isaac_infra::mirror_workspace_for_lfs_check created.
isaac_infra::unmirror_workspace_for_lfs_check() {
    local link
    ((${#ISAAC_LFS_MIRRORS[@]} == 0)) && return 0
    for link in "${ISAAC_LFS_MIRRORS[@]}"; do
        [[ -L "${link}" ]] && rm -f "${link}"
    done
    ISAAC_LFS_MIRRORS=()
    return 0
}

# ── `isaac-ros activate` never reports failure ───────────────────────────────
# The CLI swallows the build's exit status: commands/activate/docker.py's
# activate_docker() delegates to run_dev.py with `subprocess.run(cmd,
# check=False)` and returns None, so click always exits 0 — even though
# run_dev.py itself does exit 1 on a failed build ("Error: Failed to build or
# pull image ..."). `set -e` in the callers therefore cannot see a build
# failure, and they would sail straight on to the launch pass.
#
# That is worse than a missing error message. On the failure path run_dev.py
# exits BEFORE touching the global $CACHED tag, which is left pointing at
# whatever image the last SUCCESSFUL build on this machine produced — quite
# possibly a different project's. run_dev.sh would then tag that foreign image
# as this project's CACHED_LOCAL and DEV_IMAGE and drop the user into an
# unrelated environment, with only $PROJECT_NAME inside the container to hint
# that anything is wrong.
#
# The signal we recover is $CACHED itself. Every success path in run_dev.py's
# ensure_image_available() goes through make_docker_image_available(), which
# does `docker rmi $CACHED` followed by `docker tag <resolved image> $CACHED`;
# the failure path does neither. So if we clear $CACHED ourselves first, its
# presence afterwards is an exact success/failure discriminator.
#
# Comparing $CACHED's image ID across the build would NOT work in its place: a
# fully cache-hit rebuild legitimately reproduces the previous image ID, so an
# unchanged ID cannot be read as failure.
#
# Clearing $CACHED is safe. It is a transient stamp, never an authoritative
# reference — isaac_infra::stamp_global_cache rewrites it before every launch
# and run_dev.py rewrites it on every successful build, while the image it
# names is owned by some project's CACHED_LOCAL/DEV_IMAGE tags, which removing
# one tag does not touch. Nor does it cost anything on the rebuild: Docker's
# layer cache is keyed by content, not by this tag.
isaac_infra::clear_global_cache() {
    docker rmi "${CACHED}" &>/dev/null || true
}

# Remove the CLI's composed image tags (<registry>:isaac_ros-orx..._<md5>-<platform>)
# so that the next build always runs. The CLI reuses a local image with that
# tag, and <md5> covers only the Dockerfiles, not src/**/package.xml. A stale
# tag would therefore return another project's image or miss new rosdep deps.
# Only the tags are removed; the BuildKit cache keeps unchanged builds fast.
isaac_infra::drop_composed_images() {
    local registry ref
    for registry in "${CACHE_FROM_REGISTRY_NAMES[@]}"; do
        while read -r ref; do
            docker rmi "${ref}" &>/dev/null || true
            if docker image inspect "${ref}" &>/dev/null; then
                echo "[isaac-infra] WARNING: could not remove '${ref}'; the CLI may reuse it instead of building." >&2
            fi
        done < <(docker images --format '{{.Repository}}:{{.Tag}}' "${registry}" \
                     | grep -E ":isaac_ros-orx[^:]*_[0-9a-f]{32}-" || true)
    done
}

# Phase 1 — build/pull the image, WITHOUT starting a container. --build-only is
# what lets every caller fall through to isaac_infra::activate_start afterwards
# instead of letting `activate` double as the launch. Extra args are forwarded.
#
# Returns non-zero if the build did not produce an image, so that callers under
# `set -e` abort instead of launching a stale one — see the comment block above.
#
# MUST NOT be combined with --use-cached-build-image: run_dev.py's
# ensure_image_available() returns immediately in that case, so the build would
# silently no-op and leave $CACHED pointing at a stale image.
isaac_infra::activate_build() {
    local rc=0

    # Clear the global stamp so that its presence afterwards means "this build
    # pass produced an image". Verified rather than assumed: `docker rmi` on a
    # tag fails if it is the image's last reference and a container still holds
    # it, and silently keeping a stale $CACHED here would put us right back at
    # the bug this guards against.
    isaac_infra::clear_global_cache
    local stale_cache=false
    if docker image inspect "${CACHED}" &>/dev/null; then
        stale_cache=true
        echo "[isaac-infra] WARNING: could not clear the global '${CACHED}' tag; a failed build may go undetected." >&2
    fi

    isaac_infra::drop_composed_images

    isaac_infra::mirror_workspace_for_lfs_check
    ISAAC_ROS_WS="${WORKSPACE}/scripts" \
        isaac-ros activate --build-only "$@" || rc=$?
    isaac_infra::unmirror_workspace_for_lfs_check

    # Kept for the day the CLI stops passing check=False; today it is always 0.
    if ((rc != 0)); then
        echo "[isaac-infra] ERROR: 'isaac-ros activate --build-only' failed (exit ${rc})." >&2
        return "${rc}"
    fi

    if [[ "${stale_cache}" == false ]] && ! docker image inspect "${CACHED}" &>/dev/null; then
        echo "[isaac-infra] ERROR: the image build for '${PROJECT_NAME}' failed — no image was produced." >&2
        echo "[isaac-infra] The build log is above; the usual cause is an error in config/docker/Dockerfile.project." >&2
        echo "[isaac-infra] Aborting rather than starting a container, which would run whichever image" >&2
        echo "[isaac-infra] the last successful build on this machine left behind — possibly another project's." >&2
        return 1
    fi

    return 0
}

# Phase 2 — start (or attach to) the container, with the workspace ROOT mounted.
# Requires the image to exist locally already; callers stamp $CACHED via
# isaac_infra::stamp_global_cache and pass --use-cached-build-image first.
# $1 may be `--exec` to replace the current process (interactive use).
isaac_infra::activate_start() {
    local use_exec=false
    [[ "${1:-}" == "--exec" ]] && { use_exec=true; shift; }

    if [[ "${use_exec}" == true ]]; then
        exec env ISAAC_ROS_WS="${WORKSPACE}" isaac-ros activate --start-only "$@"
    else
        ISAAC_ROS_WS="${WORKSPACE}" isaac-ros activate --start-only "$@"
    fi
}

# Build an isolated $HOME for the `isaac-ros activate` subprocess only.
# The installed isaac-ros-cli (run_dev.py's get_docker_args()) unconditionally
# bind-mounts $HOME/.bashrc, .bash_profile, .profile, .dircolors (whichever
# exist) read-only into the container at the same paths, plus $HOME/.Xauthority
# unconditionally — so a real, dotfile-laden $HOME leaks host bash
# customizations into the container's interactive shell. Docker rejects a
# second -v for the same target ("Duplicate mount point"), so config/dockerargs
# can't override this; the only lever is $HOME itself. Point it at a directory
# with none of those bash config files so nothing gets mounted over the
# image's own ~/.bashrc. X11 auth is already handled independently via
# isaac_infra::setup_xauth's /tmp/.docker.xauth, so the vestigial .Xauthority
# mount just needs to exist as a file, not be real.
isaac_infra::isolated_home() {
    local home_dir="${WORKSPACE}/scripts/.isaac-home"
    mkdir -p "${home_dir}"
    touch "${home_dir}/.Xauthority"
    touch "${home_dir}/.gitconfig"
    touch "${home_dir}/.bash_history"
    echo "${home_dir}"
}

# Ensure /tmp/.docker.xauth exists with a FamilyWild cookie for X11 forwarding.
isaac_infra::setup_xauth() {
    [[ -n "${DISPLAY:-}" ]] || return 0
    local xauth_file=/tmp/.docker.xauth
    touch "${xauth_file}"
    xauth nlist "${DISPLAY}" 2>/dev/null \
        | sed -e 's/^..../ffff/' \
        | xauth -f "${xauth_file}" nmerge - 2>/dev/null || true
    chmod 777 "${xauth_file}"
}

# Reconcile project-specific CACHED_LOCAL with DEV_IMAGE by image ID.
isaac_infra::consistency_guard() {
    local cached_id dev_id
    cached_id=$(docker inspect --format '{{.Id}}' "${CACHED_LOCAL}" 2>/dev/null || true)
    dev_id=$(docker inspect --format '{{.Id}}' "${DEV_IMAGE}" 2>/dev/null || true)
    if [[ -n "${dev_id}" && "${cached_id}" != "${dev_id}" ]]; then
        echo "[isaac-infra] Updating local cache from ${DEV_IMAGE}..." >&2
        docker tag "${DEV_IMAGE}" "${CACHED_LOCAL}"
    fi
}

# Stamp the global CACHED tag from CACHED_LOCAL — call immediately before
# isaac-ros activate to minimise the race window (see doc constraint C12).
isaac_infra::stamp_global_cache() {
    docker tag "${CACHED_LOCAL}" "${CACHED}"
}

# Discover the full Docker image layer composition from what's actually on
# disk — no per-project hand-maintained key lists. Sets two globals:
#   IMAGE_KEY_ORDER          — ordered array, e.g. (isaac_ros orx zed project)
#   IMAGE_CONTEXT_OVERRIDES  — assoc array, key -> context_overrides path
#
# Layer sources, in final order:
#   isaac_ros, orx        — always present, fixed template infra layers.
#   config/docker/*       — vendor/extra layers: every Dockerfile.<key> in
#                            config/docker/ other than Dockerfile.project,
#                            sorted alphabetically. No context override is
#                            set for these, so they default to config/docker/
#                            itself as build context — vendor Dockerfiles
#                            bring their own auxiliary assets (scripts,
#                            arch-specific package lists, ...) as siblings
#                            under config/docker/, not the whole repo.
#   project               — always last. Like the vendor layers it gets no
#                            context override, so it too can COPY only from
#                            config/docker/ and never reaches src/.
#
# A layer whose Dockerfile actually lives inside a package under src/ (e.g. a
# git submodule) is brought in the same way, via a plain symlink placed at
# config/docker/Dockerfile.<key> pointing at the package's file — it is then
# indistinguishable from any other vendor layer here. There is deliberately no
# src/*/docker/ auto-discovery: third-party packages vendored under src/ (e.g.
# git submodules) routinely ship their own unrelated docker/ directory, which a
# glob could not tell apart from an intentional layer for this template.
isaac_infra::discover_image_keys() {
    declare -ga IMAGE_KEY_ORDER=(isaac_ros orx)
    # Overrides are relative to the search dir each Dockerfile is found in:
    # isaac_ros -> /etc/isaac-ros-cli (the layout the CLI's own Dockerfile
    # expects), orx -> the workspace root.
    declare -gA IMAGE_CONTEXT_OVERRIDES=([isaac_ros]=".." [orx]="../..")

    local f base key
    local vendor_keys=()
    for f in "${WORKSPACE}"/config/docker/Dockerfile.*; do
        [[ -f "${f}" ]] || continue
        base="$(basename "${f}")"
        key="${base#Dockerfile.}"
        [[ "${key}" == "project" ]] && continue
        vendor_keys+=("${key}")
    done
    if ((${#vendor_keys[@]} > 0)); then
        mapfile -t vendor_keys < <(printf '%s\n' "${vendor_keys[@]}" | sort)
    fi
    IMAGE_KEY_ORDER+=("${vendor_keys[@]}")
    IMAGE_KEY_ORDER+=(project)
}

# Validate scripts/entrypoint_additions/ (template-level) and
# config/entrypoint_additions/ (project-level) before scripts/docker/Dockerfile.orx
# merges both into /usr/local/bin/scripts/entrypoint_additions/ in the image
# (the base Isaac ROS image's workspace-entrypoint.sh scans that merged,
# alphabetically-sorted directory at container start). Since the merge
# itself can't detect or resolve ambiguity, every rule that guarantees a
# deterministic combined order must be enforced here, before the build:
#   - every *.sh file's basename must match NN-name.sh (two-digit prefix).
#   - scripts/entrypoint_additions/ is reserved for prefixes 00-49,
#     config/entrypoint_additions/ for 50-99, so template scripts always run
#     before project scripts.
#   - a basename must not appear in both directories (silent COPY overwrite).
isaac_infra::check_entrypoint_additions() {
    local scripts_dir="${WORKSPACE}/scripts/entrypoint_additions"
    local config_dir="${WORKSPACE}/config/entrypoint_additions"
    local f base prefix
    declare -A scripts_names=()

    for f in "${scripts_dir}"/*.sh; do
        [[ -f "${f}" ]] || continue
        base="$(basename "${f}")"
        if [[ ! "${base}" =~ ^([0-9]{2})-.+\.sh$ ]]; then
            echo "[isaac-infra] ERROR: entrypoint addition 'scripts/entrypoint_additions/${base}' does not match the required NN-name.sh naming convention." >&2
            exit 1
        fi
        prefix="${BASH_REMATCH[1]}"
        if ((10#${prefix} > 49)); then
            echo "[isaac-infra] ERROR: entrypoint addition 'scripts/entrypoint_additions/${base}' uses prefix ${prefix}, outside the reserved 00-49 range for scripts/entrypoint_additions/." >&2
            exit 1
        fi
        scripts_names[${base}]=1
    done

    for f in "${config_dir}"/*.sh; do
        [[ -f "${f}" ]] || continue
        base="$(basename "${f}")"
        if [[ ! "${base}" =~ ^([0-9]{2})-.+\.sh$ ]]; then
            echo "[isaac-infra] ERROR: entrypoint addition 'config/entrypoint_additions/${base}' does not match the required NN-name.sh naming convention." >&2
            exit 1
        fi
        prefix="${BASH_REMATCH[1]}"
        if ((10#${prefix} < 50)); then
            echo "[isaac-infra] ERROR: entrypoint addition 'config/entrypoint_additions/${base}' uses prefix ${prefix}, outside the reserved 50-99 range for config/entrypoint_additions/." >&2
            exit 1
        fi
        if [[ -n "${scripts_names[${base}]:-}" ]]; then
            echo "[isaac-infra] ERROR: entrypoint addition '${base}' defined in both scripts/entrypoint_additions/ and config/entrypoint_additions/ — filenames must be unique across both directories." >&2
            exit 1
        fi
    done
}

# Generate the CLI's config.yaml (container_name + image keys) from PROJECT_NAME
# and the discovered IMAGE_KEY_ORDER (call isaac_infra::discover_image_keys
# first). Content is fully derivable, so this is a build artifact (gitignored),
# regenerated idempotently on every invocation — never hand-edited.
#
# It is written to the CLI's USER config scope inside this project's isolated
# $HOME (isaac_infra::isolated_home), NOT to the WORKSPACE scope
# ($ISAAC_ROS_WS/.isaac-ros-cli/config.yaml). config/loader.py resolves the USER
# scope from $HOME, which this template already controls per project, so the
# generated config is found identically in both the build and launch passes
# regardless of what ISAAC_ROS_WS is set to — see the ISAAC_ROS_WS block above.
# Precedence is READ_ONLY < SYSTEM < USER < WORKSPACE; nothing writes the
# WORKSPACE scope any more, so USER always wins over the stock defaults.
#
# Emitted keys must exist in the CLI's config schema: as of 2.4.0 config.yaml is
# validated by pydantic with extra=forbid (config/validator.py), so an unknown
# or misspelled key is now a hard error rather than being ignored. `version` is
# optional in an overlay and comes from the stock read-only config.
isaac_infra::render_cli_config() {
    local cfg_dir
    cfg_dir="$(isaac_infra::isolated_home)/.config/isaac-ros-cli"
    mkdir -p "${cfg_dir}"
    {
        echo "docker:"
        echo "  run:"
        echo "    container_name: $(isaac_infra::container_name)"
        echo "  image:"
        echo "    additional_image_keys:"
        local key
        for key in "${IMAGE_KEY_ORDER[@]}"; do
            [[ "${key}" == "isaac_ros" ]] && continue
            echo "      - ${key}"
        done
    } > "${cfg_dir}/config.yaml"

    # Drop the pre-0.3.0 WORKSPACE-scope copy if it is still lying around: the
    # build pass sets ISAAC_ROS_WS=WORKSPACE/scripts, so a stale file there would
    # outrank the USER-scope one generated above and silently reinstate an old
    # container name or image key set.
    rm -f "${WORKSPACE}/scripts/.isaac-ros-cli/config.yaml"
    rmdir "${WORKSPACE}/scripts/.isaac-ros-cli" 2>/dev/null || true
}

# Registries isaac-ros-cli's build_image_layers.py may use as a per-layer
# build-cache namespace. Single source of truth for both
# render_common_config (BASE_DOCKER_REGISTRY_NAMES) and
# render_build_image_layers (cache_from_registry_names) — they must agree,
# see the BASE_DOCKER_REGISTRY_NAMES note below.
declare -ga CACHE_FROM_REGISTRY_NAMES=(nvcr.io/nvidia/isaac/ros)

# Generate scripts/.isaac_ros_common-config's Dockerfile search dirs. Fixed,
# literal list — the installed isaac-ros-cli does not glob-expand entries in
# this file (build_image_layers.py's resolve_dockerfiles() checks
# Path.is_file() literally), so this must never contain a wildcard. The CLI
# takes the first directory that has a key's Dockerfile, so the template's
# layers win over the project's, and the project's over the CLI's built-ins
# (it ships e.g. Dockerfile.zed and Dockerfile.realsense).
isaac_infra::render_common_config() {
    local dirs=(docker ../config/docker /etc/isaac-ros-cli/docker)
    {
        echo "CONFIG_DOCKER_SEARCH_DIRS=(${dirs[*]})"
        # build_image_layers.py's Config.load_shell_common_config() reads this
        # as a bash array via extract_env_vars(); if it's left undeclared, its
        # fallback `echo ${BASE_DOCKER_REGISTRY_NAMES[@]}` on an unset array
        # silently yields an empty string, which gets parsed into
        # cache_from_registry_names_ as a bogus '' entry. Must list the exact
        # same registries as CACHE_FROM_REGISTRY_NAMES to avoid that.
        echo "BASE_DOCKER_REGISTRY_NAMES=(${CACHE_FROM_REGISTRY_NAMES[*]})"
    } > "${WORKSPACE}/scripts/.isaac_ros_common-config"
}

# Generate scripts/.build_image_layers.yaml from the discovered
# IMAGE_KEY_ORDER/IMAGE_CONTEXT_OVERRIDES (call isaac_infra::discover_image_keys
# first). Like the generated CLI config, this is now a build
# artifact (gitignored), never hand-edited — see doc constraints C13/C16.
isaac_infra::render_build_image_layers() {
    local order_str
    order_str="$(IFS=.; echo "${IMAGE_KEY_ORDER[*]}")"
    {
        echo "image_key_order:"
        echo "  - ${order_str}"
        echo ""
        echo "context_overrides:"
        local key
        for key in "${IMAGE_KEY_ORDER[@]}"; do
            [[ -n "${IMAGE_CONTEXT_OVERRIDES[${key}]:-}" ]] || continue
            echo "  ${key}: ${IMAGE_CONTEXT_OVERRIDES[${key}]}"
        done
        echo ""
        echo "cache_to_registry_names: []"
        echo "cache_from_registry_names:"
        local registry
        for registry in "${CACHE_FROM_REGISTRY_NAMES[@]}"; do
            echo "  - ${registry}"
        done
        echo "remote_builder: {}"
    } > "${WORKSPACE}/scripts/.build_image_layers.yaml"
}
