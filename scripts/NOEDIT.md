# Do not edit anything in this directory by hand

`scripts/` exists at this exact path because the Isaac ROS CLI hardcodes it
(`isaac_ros_common_config_utils.py` looks for the build config at
`$ISAAC_ROS_WS/../scripts/`, and that is its only candidate). This template also
uses it to host the run_dev/launch/build_package/deploy mechanism, since it's
already fixed infrastructure.

The CLI overloads `ISAAC_ROS_WS` for both its config lookups and the container's
bind-mount source, which want different values, so `run_dev.sh`/`launch.sh` run
two separate `isaac-ros activate` passes with different values — see
"`ISAAC_ROS_WS` overloading" in `doc/ISAAC_ROS_SETUP.doclang.md`. Both passes use
only public `isaac-ros activate` flags, and doing so requires isaac-ros-cli
**>= 2.4.0** (`--build-only`/`--start-only`); `isaac_infra::require_cli_version`
enforces that.

Nothing in here is project-specific:

- `run_dev.sh`, `launch.sh`, `build_package.sh`, `deploy.sh`, `lib/common.sh` —
  generic mechanism, identical across every project using this template.
- `doctor.sh` — runs every structural and constraint check from
  `doc/ISAAC_ROS_SETUP.doclang.md`'s @validation section. Run it after any
  change to this directory; exit status 1 means something drifted.
- `package_registry.sh`, `lib/registry.sh` — release/build/publish ROS
  packages to the BAL-ORX rosdep registry; see `doc/ORX_PACKAGE_REGISTRY.md`.
- `.isaac_ros_common-config`, `.isaac-home/.config/isaac-ros-cli/config.yaml`,
  `.build_image_layers.yaml` — **generated fresh on every
  `run_dev.sh`/`launch.sh` invocation** by
  `isaac_infra::discover_image_keys`/`render_common_config`/`render_cli_config`/
  `render_build_image_layers` in `lib/common.sh`, from `config/project.env`'s
  `PROJECT_NAME` plus whatever Dockerfiles are found under `config/docker/`.
  All three are gitignored; don't hand-edit them, your changes will be
  overwritten on the next run. Note: `.isaac_ros_common-config`'s search dirs
  are a fixed, literal list, not a wildcard — the installed isaac-ros-cli
  does not glob-expand this list.
- `docker/Dockerfile.orx` — generic packages every project needs.
- `docker/Dockerfile.deploy` — standalone deploy image recipe, built via plain
  `docker build` (see `scripts/deploy.sh`), decoupled from the isaac-ros CLI.

**One deliberate exception:** `TEMPLATE_VERSION` is a plain, hand-maintained
version string — but it is only ever bumped by the *template repo's*
maintainer, as part of a commit that changes the mechanism, never by a
project that has forked/merged from the template. See "Template versioning"
in `doc/ISAAC_ROS_ENV.md` for the bump convention and how a project tracks
which template version it's synced to.

To adapt this template to a new project, edit files under `config/` instead:
`config/project.env`, `config/cyclone_profile.xml`, `config/config.yaml`,
`config/dockerargs`, `config/docker/Dockerfile.project`. Optional vendor
layers (`config/docker/Dockerfile.<key>`) are auto-discovered too — see
`config/README.md`.
