# `scripts/entrypoint_additions/` — template-level, FIXED

Container-startup scripts shipped with the template itself. Generic mechanism,
identical across every project — do not hand-edit per project, see
[`../NOEDIT.md`](../NOEDIT.md). Project-specific startup scripts go in
[`config/entrypoint_additions/`](../../config/entrypoint_additions/) instead.

## How they run

`scripts/docker/Dockerfile.orx` copies this directory **and**
`config/entrypoint_additions/` into `/usr/local/bin/scripts/entrypoint_additions/`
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

## Naming rules

Every `*.sh` file must match `NN-name.sh`, where `NN` is a two-digit prefix in
the range **00-49**, reserved for this directory.
`config/entrypoint_additions/` reserves **50-99**, so template scripts always
run before project scripts once the two directories are merged into one flat,
alphabetically-scanned directory. A basename must not appear in both
directories — a `COPY` from the second source silently overwrites a same-named
file from the first.

`isaac_infra::check_entrypoint_additions` (`../lib/common.sh`) enforces all
three rules before every build and aborts loudly on any violation. See
constraints C21-C23 and the "Entrypoint additions" section in
[`doc/ISAAC_ROS_SETUP.doclang.md`](../../doc/ISAAC_ROS_SETUP.doclang.md).

## Current contents

- `01-orx.sh` — re-asserts `ROS_DOMAIN_ID` (the CLI's unconditional
  `-e ROS_DOMAIN_ID` passthrough blanks it when the host shell has none set)
  and raises the socket receive buffer for CycloneDDS.
- `02-orx.user.sh` — appends project-identity banner, prompt/title tweaks and
  ROS sourcing to the container user's `~/.bashrc`; fixes rosdep permissions.
