#!/usr/bin/env bash
# run_dev_orx.sh — thin wrapper; real logic lives in scripts/run_dev.sh.
# See doc/template/README.md for usage.
exec "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/scripts/run_dev.sh" "$@"
