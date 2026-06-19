#!/usr/bin/env bash
# launch_orx.sh — thin wrapper; real logic lives in scripts/launch.sh.
# See doc/ISAAC_ROS_ENV.md for usage.
exec "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/scripts/launch.sh" "$@"
