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
#   project               — always last among the config/docker/ keys.
#
# A layer whose Dockerfile actually lives inside a package under src/ (e.g. a
# git submodule) is brought in the same way, via a plain symlink placed at
# config/docker/Dockerfile.<key> pointing at the package's file — it is then
# indistinguishable from any other vendor layer here. There is no separate
# src/*/docker/ auto-discovery: earlier template versions globbed
# src/*/docker/Dockerfile.* directly, but third-party packages vendored under
# src/ (e.g. git submodules) routinely ship their own unrelated docker/
# directory for their own out-of-tree workflows, which that glob could not
# tell apart from an intentional layer for this template.
isaac_infra::discover_image_keys() {
    declare -ga IMAGE_KEY_ORDER=(isaac_ros orx)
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
    IMAGE_CONTEXT_OVERRIDES[project]="../.."
}

# Validate scripts/entrypoint_additions/ (template-level) and
# config/entrypoint_additions/ (project-level) before config/docker/Dockerfile.project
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

# Generate scripts/.isaac-ros-cli/config.yaml from PROJECT_NAME and the
# discovered IMAGE_KEY_ORDER (call isaac_infra::discover_image_keys first).
# This file's path is CLI-mandated, but its content is fully derivable, so it
# is a build artifact (gitignored), regenerated idempotently on every
# invocation — never hand-edited.
isaac_infra::render_cli_config() {
    mkdir -p "${WORKSPACE}/scripts/.isaac-ros-cli"
    {
        echo "docker:"
        echo "  run:"
        echo "    container_name: ${PROJECT_NAME}_dev_container"
        echo "  image:"
        echo "    additional_image_keys:"
        local key
        for key in "${IMAGE_KEY_ORDER[@]}"; do
            [[ "${key}" == "isaac_ros" ]] && continue
            echo "      - ${key}"
        done
    } > "${WORKSPACE}/scripts/.isaac-ros-cli/config.yaml"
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
# Path.is_file() literally), so this must never contain a wildcard.
isaac_infra::render_common_config() {
    local dirs=(/etc/isaac-ros-cli/docker docker ../config/docker)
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
# first). Like scripts/.isaac-ros-cli/config.yaml, this is now a build
# artifact (gitignored), never hand-edited — see doc constraints C13/C16.
isaac_infra::render_build_image_layers() {
    local order_str
    order_str="$(IFS=.; echo "${IMAGE_KEY_ORDER[*]}")"
    {
        echo "image_key_order:"
        echo "  - ${order_str}"
        echo ""
        echo "context_overrides:"
        echo "  noble: .."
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
