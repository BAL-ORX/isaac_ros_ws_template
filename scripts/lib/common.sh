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
#   IMAGE_KEY_ORDER          — ordered array, e.g. (isaac_ros orx zed project h264)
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
#   src/*/docker/*        — package-specific layers (e.g. a submodule's own
#                            compression-node Dockerfile), sorted
#                            alphabetically, context overridden to ".." so
#                            each package's Dockerfile sees its own package
#                            directory as build context.
#
# Package-specific keys must be globally unique across src/*/docker/, since
# context_overrides is keyed by suffix name only, not by directory — a
# collision would silently misroute a build context. This is checked here
# and aborts loudly rather than letting it through.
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

    local pkg_keys=() pkg_dir
    declare -ga IMAGE_PKG_DOCKER_DIRS=()
    declare -A pkg_key_owner=()
    for f in "${WORKSPACE}"/src/*/docker/Dockerfile.*; do
        [[ -f "${f}" ]] || continue
        base="$(basename "${f}")"
        key="${base#Dockerfile.}"
        pkg_dir="$(basename "$(dirname "$(dirname "${f}")")")"
        if [[ -n "${pkg_key_owner[${key}]:-}" && "${pkg_key_owner[${key}]}" != "${pkg_dir}" ]]; then
            echo "[isaac-infra] ERROR: duplicate package image key '${key}' defined in both '${pkg_key_owner[${key}]}' and '${pkg_dir}' — package-specific Dockerfile keys must be globally unique across src/*/docker/." >&2
            exit 1
        fi
        pkg_key_owner[${key}]="${pkg_dir}"
        pkg_keys+=("${key}")
        IMAGE_PKG_DOCKER_DIRS+=("$(dirname "${f}")")
    done
    if ((${#pkg_keys[@]} > 0)); then
        mapfile -t pkg_keys < <(printf '%s\n' "${pkg_keys[@]}" | sort -u)
    fi
    if ((${#IMAGE_PKG_DOCKER_DIRS[@]} > 0)); then
        mapfile -t IMAGE_PKG_DOCKER_DIRS < <(printf '%s\n' "${IMAGE_PKG_DOCKER_DIRS[@]}" | sort -u)
    fi
    for key in "${pkg_keys[@]}"; do
        IMAGE_CONTEXT_OVERRIDES[${key}]=".."
    done
    IMAGE_KEY_ORDER+=("${pkg_keys[@]}")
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

# Generate scripts/.isaac_ros_common-config's Dockerfile search dirs from the
# discovered IMAGE_PKG_DOCKER_DIRS (call isaac_infra::discover_image_keys
# first). The installed isaac-ros-cli does not glob-expand entries in this
# file (build_image_layers.py's resolve_dockerfiles() checks Path.is_file()
# literally), so every package's docker/ dir must be listed out explicitly —
# a wildcard like "../src/*/docker" silently never matches anything.
isaac_infra::render_common_config() {
    local dirs=(/etc/isaac-ros-cli/docker docker ../config/docker)
    local d
    for d in "${IMAGE_PKG_DOCKER_DIRS[@]}"; do
        dirs+=("../$(realpath --relative-to="${WORKSPACE}" "${d}")")
    done
    echo "CONFIG_DOCKER_SEARCH_DIRS=(${dirs[*]})" \
        > "${WORKSPACE}/scripts/.isaac_ros_common-config"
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
        echo "  - nvcr.io/nvidia/isaac/ros"
        echo "remote_builder: {}"
    } > "${WORKSPACE}/scripts/.build_image_layers.yaml"
}
