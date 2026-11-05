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
#   ./run_dev_orx.sh --build-only                           # resolve the image, then stop (no container)
#   CYCLONEDDS_PROFILE=/path/to/dds.xml ./run_dev_orx.sh   # use an external CycloneDDS config
#   ./run_dev_orx.sh [activate flags]                       # any other flags forwarded to isaac-ros activate

set -euo pipefail

# ── Options ──────────────────────────────────────────────────────────────────
# Leading flags belonging to this script are consumed here; parsing stops at the
# first unrecognised argument, so everything after it reaches `isaac-ros
# activate` untouched. --build-only stops after the image is resolved, which is
# what lets CI (and a pre-warm run) produce the image without a container — see
# scripts/ci/image-dev.gitlab-ci.yml.
REBUILD=false
START=true
while [[ $# -gt 0 ]]; do
    case "$1" in
        --rebuild)    REBUILD=true; shift ;;
        --build-only) START=false;  shift ;;
        *) break ;;
    esac
done

WORKSPACE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

source "${WORKSPACE}/scripts/lib/common.sh"

# Project-specific values (PROJECT_NAME, REGISTRY, LAUNCH_PKG, LAUNCH_FILE, DEPLOY_TAG)
source "${WORKSPACE}/config/project.env"

isaac_infra::require_cli_version
isaac_infra::set_image_vars
isaac_infra::discover_image_keys
isaac_infra::check_entrypoint_additions
isaac_infra::render_common_config
isaac_infra::render_cli_config
isaac_infra::render_build_image_layers

# ── Docker args ───────────────────────────────────────────────────────────────
# The Isaac ROS CLI reads dockerargs from $ISAAC_ROS_WS/scripts/.isaac_ros_dev-dockerargs,
# which is one of several mutually inconsistent readings of $ISAAC_ROS_WS in the CLI
# (see the ISAAC_ROS_WS comment block in lib/common.sh). We sidestep that by reading
# config/dockerargs ourselves and injecting all flags via DOCKER_ARGS_FILE, which is
# always reliably read.
DOCKER_ARGS_FILE="$(isaac_infra::build_docker_args_file)"
export DOCKER_ARGS_FILE

isaac_infra::setup_xauth

# HOME override for the remainder of this script, for the `isaac-ros activate`
# calls below — see isaac_infra::isolated_home. Must come after setup_xauth,
# which reads the real ~/.Xauthority via `xauth nlist`.
# Docker reads registry logins and buildx builders from $DOCKER_CONFIG, which
# defaults to ~/.docker; pin the real one so the HOME override cannot hide them.
export DOCKER_CONFIG="${DOCKER_CONFIG:-${HOME}/.docker}"
HOME="$(isaac_infra::isolated_home)"
export HOME

# ── Image resolution ─────────────────────────────────────────────────────────
# All image state is tracked via CACHED_LOCAL (project-specific tag) so that
# multiple projects can coexist on the same machine without fighting over the
# global CACHED tag. CACHED is only written at the last moment, just before
# `isaac-ros activate`, to minimise the race window.
#
# Resolution order:
#   1. --rebuild flag       → build via `isaac-ros activate --build-local`;
#                              label the result (isaac_infra::label_image)
#                              and tag it as CACHED_LOCAL and DEV_IMAGE.
#                              Run GC to remove stale dependency-layer hashes.
#   2. CACHED_LOCAL exists  → nothing to do, use it.
#   3. Pull from registry   → pull DEV_IMAGE, tag as CACHED_LOCAL.
#   4. Pull failed          → fall back to a local build (same as --rebuild).
#
# A failed build aborts the script here, under `set -e`, before any of the
# `isaac_infra::label_image "${CACHED}" ...` lines below can run. That matters
# because `isaac-ros activate` exits 0 even when the build failed, leaving $CACHED
# pointing at some other project's image; isaac_infra::activate_build recovers
# the real status and reports it — see the comment block above it in
# lib/common.sh.
#
# NB: `--build-only` (via isaac_infra::activate_build) keeps `activate` from also
# launching a container, so every path below falls through to the single launch
# at the end of this script. That separation is mandatory, not cosmetic: the
# build and launch passes need different ISAAC_ROS_WS values — see the
# ISAAC_ROS_WS comment block in lib/common.sh.
if [[ "${REBUILD}" == true ]]; then
    echo "[run_dev] --rebuild: building image locally (build pass, no container)..."
    isaac_infra::activate_build --build-local "$@"
    isaac_infra::label_image "${CACHED}" -t "${CACHED_LOCAL}" -t "${DEV_IMAGE}"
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
elif ! docker image inspect "${CACHED_LOCAL}" &>/dev/null; then
    echo "[run_dev] No local image found, pulling ${DEV_IMAGE}..."
    if docker pull "${DEV_IMAGE}"; then
        docker tag "${DEV_IMAGE}" "${CACHED_LOCAL}"
    else
        echo "[run_dev] Pull failed — building locally (build pass, no container)..."
        isaac_infra::activate_build --build-local "$@"
        isaac_infra::label_image "${CACHED}" -t "${CACHED_LOCAL}" -t "${DEV_IMAGE}"
    fi
fi

# ── Project consistency guard ────────────────────────────────────────────────
# CACHED_LOCAL is project-specific, so it won't be clobbered by other projects.
# This guard catches the rarer case where DEV_IMAGE was updated remotely (CI
# push) and local CACHED_LOCAL is stale.
isaac_infra::consistency_guard

# ── --build-only: stop here ──────────────────────────────────────────────────
# The image now exists locally under both CACHED_LOCAL and DEV_IMAGE, which is
# all a build agent needs. Stopping short of stamp_global_cache leaves the
# shared $CACHED tag alone, so a concurrent launch on the same host keeps
# pointing at its own project's image.
if [[ "${START}" == false ]]; then
    echo "[run_dev] --build-only: ${DEV_IMAGE} is ready; not starting a container."
    exit 0
fi

# Stamp the global tag just before exec — minimises the race window when
# multiple projects start simultaneously.
isaac_infra::stamp_global_cache

# ── Launch (phase 2) ─────────────────────────────────────────────────────────
# isaac_infra::activate_start runs `isaac-ros activate --start-only` with
# ISAAC_ROS_WS pointed at the workspace ROOT, which is what the CLI turns into
# the /workspaces/isaac_ros-dev bind mount. Do not export ISAAC_DIR here — CLI
# 2.4.0+ ignores it entirely. See the ISAAC_ROS_WS block in lib/common.sh.
isaac_infra::activate_start --exec --use-cached-build-image "$@"
