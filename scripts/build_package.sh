#!/usr/bin/env bash

# Source before strict mode: ROS setup scripts may reference unset variables,
# which would trigger set -u and silently kill the script before colcon runs.
source /opt/ros/${ROS_DISTRO:-lyrical}/setup.bash 2>/dev/null || true

set -euo pipefail

# colcon runs one make per package in parallel, each with -j$(nproc), so a C++
# workspace can start nproc^2 compilers. At up to ~2 GB each that exhausts a
# Jetson's RAM. Cap both packages and make jobs by available memory; an
# explicit MAKEFLAGS still wins.
jobs=$(( $(awk '/^MemAvailable:/ {print $2}' /proc/meminfo) / (2 * 1024 * 1024) ))
jobs=$(( jobs < $(nproc) ? jobs : $(nproc) ))
jobs=$(( jobs > 0 ? jobs : 1 ))
export MAKEFLAGS="${MAKEFLAGS:--j${jobs} -l${jobs}}"

# Dev builds symlink Python and launch files into install/, so edits need no
# rebuild. The deploy image sets ORX_SYMLINK_INSTALL=false to copy them instead.
install_args=()
[[ "${ORX_SYMLINK_INSTALL:-true}" == true ]] && install_args=(--symlink-install)

# rosdep install is not needed here — all workspace dependencies are
# pre-installed in the Docker image by scripts/docker/Dockerfile.orx (rosdep
# over every src/**/package.xml) plus config/docker/Dockerfile.project.
colcon build \
    "${install_args[@]}" \
    --base-paths src/ \
    --cmake-args=-DCMAKE_BUILD_TYPE=Release \
    --parallel-workers "${jobs}" \
    "$@"
