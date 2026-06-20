#!/usr/bin/env bash
# scripts/run_dev.sh — start the Isaac ROS dev container for this workspace.
# Real logic for the root run_dev_orx.sh wrapper. See scripts/NOEDIT.md —
# this file is part of the template's fixed mechanism, not project config.
#
# Image resolution order:
#   1. Already cached locally as cached_isaac_run_dev_image_local_${PROJECT_NAME}:latest → use it
#   2. Pull DEV_IMAGE from the registry                                                   → tag + use it
#   3. Build locally via isaac-ros activate (uses scripts/ config)                        → tag + use it
#
# Usage:
#   ./run_dev_orx.sh                                        # normal start
#   ./run_dev_orx.sh --rebuild                              # force a local rebuild, then start
#   CYCLONEDDS_PROFILE=/path/to/dds.xml ./run_dev_orx.sh   # use an external CycloneDDS config
#   ./run_dev_orx.sh [activate flags]                       # any other flags forwarded to isaac-ros activate

set -euo pipefail

WORKSPACE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

source "${WORKSPACE}/scripts/lib/common.sh"

# Project-specific values (PROJECT_NAME, REGISTRY, LAUNCH_PKG, LAUNCH_FILE, DEPLOY_TAG)
source "${WORKSPACE}/config/project.env"

isaac_infra::set_image_vars
isaac_infra::discover_image_keys
isaac_infra::check_entrypoint_additions
isaac_infra::render_common_config
isaac_infra::render_cli_config
isaac_infra::render_build_image_layers

# ── Docker args ───────────────────────────────────────────────────────────────
# The Isaac ROS CLI reads dockerargs from $ISAAC_ROS_WS/scripts/.isaac_ros_dev-dockerargs,
# but run_dev.py and isaac_ros_common_config_utils.py disagree on what ISAAC_ROS_WS means
# (workspace root vs scripts/ dir). We work around this by reading config/dockerargs
# ourselves and injecting all flags via DOCKER_ARGS_FILE, which is always reliably read.
export DOCKER_ARGS_FILE="$(isaac_infra::build_docker_args_file)"

isaac_infra::setup_xauth

# HOME override for the remainder of this script, scoped to the `isaac-ros
# activate` subprocess calls below — see isaac_infra::isolated_home. Must come
# after setup_xauth, which reads the real ~/.Xauthority via `xauth nlist`.
export HOME="$(isaac_infra::isolated_home)"

# ── Image resolution ─────────────────────────────────────────────────────────
# All image state is tracked via CACHED_LOCAL (project-specific tag) so that
# multiple projects can coexist on the same machine without fighting over the
# global CACHED tag. CACHED is only written at the last moment, just before
# `isaac-ros activate`, to minimise the race window.
#
# Resolution order:
#   1. --rebuild flag       → build via `isaac-ros activate --build-local`;
#                              tag result as CACHED_LOCAL and DEV_IMAGE.
#                              Run GC to remove stale dependency-layer hashes.
#   2. CACHED_LOCAL exists  → nothing to do, use it.
#   3. Pull from registry   → pull DEV_IMAGE, tag as CACHED_LOCAL.
#   4. Pull failed          → fall back to a local build (same as --rebuild).
#
# NB: `isaac-ros activate --build-local` doesn't just build — it's the
# `activate` command, so it also launches the container for this run. Whenever
# that path is taken, skip the final launch below to avoid activating twice.
ALREADY_ACTIVATED=false
if [[ "${1:-}" == "--rebuild" ]]; then
    shift
    echo "[run_dev] --rebuild: building image locally via isaac-ros activate..."
    ISAAC_DIR="${WORKSPACE}" ISAAC_ROS_WS="${WORKSPACE}/scripts" \
        isaac-ros activate --build-local "$@"
    docker tag "${CACHED}" "${CACHED_LOCAL}"
    docker tag "${CACHED}" "${DEV_IMAGE}"
    _new_id=$(docker inspect --format '{{.Id}}' "${CACHED}")
    while IFS=' ' read -r _tag _id; do
        if [[ "${_id}" == "${_new_id}" ]]; then
            echo "[run_dev] Removing redundant nvcr tag: ${_tag}"
            docker rmi "${_tag}" 2>/dev/null || true
        fi
    done < <(docker images --no-trunc \
        --format '{{.Repository}}:{{.Tag}} {{.ID}}' \
        | grep -E 'nvcr\.io/nvidia/isaac/ros[:/]')
    unset _new_id _tag _id
    ALREADY_ACTIVATED=true
elif ! docker image inspect "${CACHED_LOCAL}" &>/dev/null; then
    echo "[run_dev] No local image found, pulling ${DEV_IMAGE}..."
    if docker pull "${DEV_IMAGE}"; then
        docker tag "${DEV_IMAGE}" "${CACHED_LOCAL}"
    else
        echo "[run_dev] Pull failed — building locally via isaac-ros activate..."
        ISAAC_DIR="${WORKSPACE}" ISAAC_ROS_WS="${WORKSPACE}/scripts" \
            isaac-ros activate --build-local "$@"
        docker tag "${CACHED}" "${CACHED_LOCAL}"
        docker tag "${CACHED}" "${DEV_IMAGE}"
        ALREADY_ACTIVATED=true
    fi
fi

if [[ "${ALREADY_ACTIVATED}" == true ]]; then
    exit 0
fi

# ── Project consistency guard ────────────────────────────────────────────────
# CACHED_LOCAL is project-specific, so it won't be clobbered by other projects.
# This guard catches the rarer case where DEV_IMAGE was updated remotely (CI
# push) and local CACHED_LOCAL is stale.
isaac_infra::consistency_guard

# Stamp the global tag just before exec — minimises the race window when
# multiple projects start simultaneously.
isaac_infra::stamp_global_cache

# ── Launch via isaac-ros activate ────────────────────────────────────────────
# ISAAC_DIR      → workspace root, mounted at /workspaces/isaac_ros-dev
# ISAAC_ROS_WS   → points at scripts/ so the CLI discovers:
#                    scripts/.isaac_ros_common-config  (Dockerfile search dirs)
#                    scripts/.isaac_ros_dev-dockerargs (extra docker run flags)
export ISAAC_DIR="${WORKSPACE}"
export ISAAC_ROS_WS="${WORKSPACE}/scripts"

exec isaac-ros activate --use-cached-build-image "$@"
