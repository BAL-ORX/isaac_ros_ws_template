# `config/entrypoint_additions/` — project-level, VISIBLE

Container-startup scripts specific to this project. Hand-edited per project,
like everything else under `config/` — see [`../README.md`](../README.md).
Generic startup scripts that every project needs belong in
[`scripts/entrypoint_additions/`](../../scripts/entrypoint_additions/) instead.

## How they run

`scripts/docker/Dockerfile.orx` copies this directory **and**
`scripts/entrypoint_additions/` into `/usr/local/bin/scripts/entrypoint_additions/`
in the dev image. At container start the base Isaac ROS image's
`workspace-entrypoint.sh` scans that merged directory alphabetically:

- files whose name contains `.user.` are run via `gosu ${USERNAME}` (as the
  container's non-root user),
- everything else is `source`d as root.

These run in the **standalone deploy image too**, not just the dev container:
`scripts/docker/Dockerfile.deploy` builds `FROM` the dev image (so it inherits
this directory) and sets
`ENTRYPOINT ["/usr/local/bin/scripts/workspace-entrypoint.sh"]`. Scripts here
must therefore tolerate a plain `docker run` with no `--privileged` — anything
requiring host privileges (e.g. `sysctl -w`) needs to fail soft.

Changes here only reach the image on a rebuild: `./run_dev_orx.sh --rebuild`.

## Naming rules

Every `*.sh` file must match `NN-name.sh` (e.g. `50-example.sh`,
`60-my-project.user.sh`), where `NN` is a two-digit prefix in the range
**50-99**, reserved for this directory. `scripts/entrypoint_additions/`
reserves **00-49**, so template scripts always run before project scripts once
the two directories are merged into one flat, alphabetically-scanned
directory. A basename must not appear in both directories — a `COPY` from the
second source silently overwrites a same-named file from the first.

`isaac_infra::check_entrypoint_additions` (`scripts/lib/common.sh`) enforces
all three rules before every build and aborts loudly on any violation. See
constraints C21-C23 and the "Entrypoint additions" section in
[`doc/ISAAC_ROS_SETUP.doclang.md`](../../doc/ISAAC_ROS_SETUP.doclang.md).

## Current contents

- `50-example.sh` — placeholder showing the naming convention. Safe to delete
  once this project has real startup scripts; keep this README so the
  directory survives in git.
