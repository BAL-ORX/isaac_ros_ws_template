#!/usr/bin/env bash
# Entrypoint for the standalone deploy image. Sources the colcon workspace
# and execs the launch file named by LAUNCH_PKG/LAUNCH_FILE (env vars, baked
# in at build time from config/project.env, overridable via
# `docker run -e LAUNCH_FILE=...`).
#
# Any arguments passed to `docker run <image> [args...]` are forwarded as
# extra ros2 launch arguments (e.g. `docker run <image> param:=value`).

# Source before strict mode: ROS setup scripts may reference unset variables,
# which would trigger set -u and silently kill the script before colcon runs.
source "/opt/ros/${ROS_DISTRO:-jazzy}/setup.bash"
source "/workspaces/isaac_ros-dev/install/setup.bash"

set -euo pipefail

exec ros2 launch "${LAUNCH_PKG}" "${LAUNCH_FILE}" "$@"
