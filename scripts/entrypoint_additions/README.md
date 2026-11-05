# `scripts/entrypoint_additions/` — template startup scripts

Scripts here run at every container start, in both the dev container and the
deploy image. They belong to the template, so don't edit them in a project (see
[`../NOEDIT.md`](../NOEDIT.md)). Put project scripts in
[`config/entrypoint_additions/`](../../config/entrypoint_additions/README.md),
which also describes the naming rules. This directory uses prefixes `00`-`49`.

| Script | What it does |
| --- | --- |
| `01-orx.sh` | Re-sets `ROS_DOMAIN_ID`, which the CLI blanks when the host shell has none set. Also raises the socket receive buffer for CycloneDDS and fixes ownership of the user's home directory. |
| `02-orx.user.sh` | Adds the project banner, the prompt and terminal title, and ROS sourcing to the container user's `~/.bashrc`. The banner warns when the workspace's `scripts/TEMPLATE_VERSION` differs from the image's. Also fixes rosdep permissions. |
