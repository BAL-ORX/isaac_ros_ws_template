#!/usr/bin/env bash
# build_package_orx.sh — thin wrapper; real logic lives in scripts/build_package.sh.
exec "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/scripts/build_package.sh" "$@"
