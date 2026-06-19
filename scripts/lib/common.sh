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

# Generate scripts/.isaac-ros-cli/config.yaml from PROJECT_NAME. This file's
# path is CLI-mandated, but its content is now fully derivable, so it is a
# build artifact (gitignored), regenerated idempotently on every invocation —
# never hand-edited. additional_image_keys is fixed by the template's
# orx/project Dockerfile split (see scripts/docker/Dockerfile.orx and
# config/docker/Dockerfile.project), not project-specific.
isaac_infra::render_cli_config() {
    mkdir -p "${WORKSPACE}/scripts/.isaac-ros-cli"
    cat > "${WORKSPACE}/scripts/.isaac-ros-cli/config.yaml" <<EOF
docker:
  run:
    container_name: ${PROJECT_NAME}_dev_container
  image:
    additional_image_keys:
      - orx
      - project
EOF
}
