# `config/entrypoint_additions/` — project startup scripts

Scripts here run at every container start, in both the dev container and the
deploy image. Generic scripts that every project needs live in
[`scripts/entrypoint_additions/`](../../scripts/entrypoint_additions/README.md)
instead.

- Name each file `NN-name.sh`, with `NN` between `50` and `99`. Template
  scripts use `00`-`49`, so they run first. A name must not also appear in the
  template's directory.
- Files whose name contains `.user.` (e.g. `60-setup.user.sh`) run as the
  container's non-root user. All others are `source`d as root.
- Scripts must work headless and without `--privileged`, as in a plain
  `docker run` of the deploy image. Privileged steps must fail gracefully.
- Changes reach the image only after `./run_dev_orx.sh --rebuild`.

The scripts check these rules before every build. The full design is in the
"Entrypoint additions" section of the
[spec](../../doc/template/ISAAC_ROS_SETUP.doclang.md).

`50-example.sh` is a placeholder. Delete it once you have real scripts, but
keep this README so that the directory stays in git.
