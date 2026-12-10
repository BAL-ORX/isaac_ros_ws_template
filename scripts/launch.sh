#!/usr/bin/env bash
# scripts/launch.sh — build (if needed) and run a ROS 2 launch file in the Isaac ROS container.
# Real logic for the root launch_orx.sh wrapper. See scripts/NOEDIT.md — this
# file is part of the template's fixed mechanism, not project config.
#
# If the dev container (from run_dev_orx.sh) is already running, exec-s into it.
# Otherwise starts it in the background via isaac_infra::activate_start.
#
# Usage:
#   ./launch_orx.sh [LAUNCH_FILE [LAUNCH_ARGS...]]
#   CYCLONEDDS_PROFILE=/path/to/dds.xml ./launch_orx.sh   # use an external CycloneDDS config
#
# Examples:
#   ./launch_orx.sh
#   ./launch_orx.sh zed_camera.launch.py

set -euo pipefail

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

# Allow the launch file to be overridden as the first argument
LAUNCH_FILE="${1:-${LAUNCH_FILE}}"
shift 2>/dev/null || true
LAUNCH_ARGS="${*:-}"

# Container name — derived from PROJECT_NAME by the same helper that renders it
# into the generated CLI config, so both always agree.
CONTAINER="$(isaac_infra::container_name)"

# ── Project consistency guard ────────────────────────────────────────────────
# launch can be invoked without run_dev (e.g. when juggling multiple projects),
# so it guards independently using the project-specific CACHED_LOCAL.
_cached_id=$(docker inspect --format '{{.Id}}' "${CACHED_LOCAL}" 2>/dev/null || true)
if [[ -z "${_cached_id}" ]]; then
    echo "[launch] No local image found — pulling ${DEV_IMAGE}..."
    docker pull "${DEV_IMAGE}" && docker tag "${DEV_IMAGE}" "${CACHED_LOCAL}" \
        || { echo "[launch] ERROR: image not found. Run ./run_dev_orx.sh --rebuild"; exit 1; }
else
    isaac_infra::consistency_guard
fi
unset _cached_id

# ── Startup script (runs inside the container via docker exec) ──────────────
# Host variables expand now; \${...} expands inside the container.
# docker exec runs it as root. The build drops to the base image's non-root
# USERNAME (mapped to the host uid) so build/, install/ and log/ stay owned by
# the host user. ros2 launch stays root: camera drivers need device nodes and
# sysfs (e.g. RealSense HID iio) that the non-root user reaches only on hosts
# with the vendor's udev rules. It runs without bytecode caching, since Python
# would otherwise write root-owned __pycache__ next to the launch files and
# nodes in install/ and src/.
read -r -d '' STARTUP <<HEREDOC || true
set -e
WS=/workspaces/isaac_ros-dev

# Source ROS — no-op if workspace-entrypoint already did it, required otherwise
source "/opt/ros/\${ROS_DISTRO:-lyrical}/setup.bash" 2>/dev/null || true

if [ ! -f "\${WS}/install/${LAUNCH_PKG}/share/${LAUNCH_PKG}/package.xml" ]; then
    echo "[launch] No colcon build found — building..."
    cd "\${WS}"
    gosu "\${USERNAME}" bash "\${WS}/scripts/build_package.sh"
fi

source "\${WS}/install/setup.bash"
export PYTHONDONTWRITEBYTECODE=1
exec ros2 launch ${LAUNCH_PKG} ${LAUNCH_FILE}${LAUNCH_ARGS:+ ${LAUNCH_ARGS}}
HEREDOC

# Stamp the global tag just before activate — minimises the race window when
# multiple projects start simultaneously.
isaac_infra::stamp_global_cache

isaac_infra::setup_xauth

# HOME override for the `isaac-ros activate` call below — see
# isaac_infra::isolated_home. Must come after setup_xauth, which reads the
# real ~/.Xauthority via `xauth nlist`.
# Docker reads registry logins and buildx builders from $DOCKER_CONFIG, which
# defaults to ~/.docker; pin the real one so the HOME override cannot hide them.
export DOCKER_CONFIG="${DOCKER_CONFIG:-${HOME}/.docker}"
HOME="$(isaac_infra::isolated_home)"
export HOME

# ── Ensure a container is running ───────────────────────────────────────────
if ! docker ps --quiet --filter "name=^/${CONTAINER}$" | grep -q .; then
    echo "[launch] Starting container..."

    # --detach so activate returns immediately, plus CYCLONEDDS_URI injected here
    # so it overrides the workspace dockerargs. isaac_infra::activate_start puts
    # the workspace ROOT — not scripts/ — at /workspaces/isaac_ros-dev; see the
    # ISAAC_ROS_WS comment block in lib/common.sh.
    _DETACH_ARGS="$(isaac_infra::build_docker_args_file --detach)"
    export DOCKER_ARGS_FILE="${_DETACH_ARGS}"
    isaac_infra::activate_start --use-cached-build-image
    unset DOCKER_ARGS_FILE

    rm -f "${_DETACH_ARGS}"

    # Stop the container when this script exits (Ctrl-C, error, or normal exit).
    # ${CONTAINER} is deliberately expanded now, not when the trap fires: it is
    # fixed for the whole run, and baking it in keeps the handler correct even
    # if the variable is unset by the time we exit.
    # shellcheck disable=SC2064
    trap "echo '[launch] Stopping container...'; docker stop '${CONTAINER}' > /dev/null" EXIT
else
    echo "[launch] Attaching to running container ${CONTAINER}..."
fi

# ── Run build + launch inside the container ─────────────────────────────────
docker exec -it "${CONTAINER}" /bin/bash -c "${STARTUP}"
