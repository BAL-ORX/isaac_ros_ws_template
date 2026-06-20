# `config/` — project-specific, VISIBLE

Everything in this directory is what changes when this template is forked
for a new project. Nothing under `scripts/` should ever need to change — see
`scripts/NOEDIT.md`. For the full mechanism behind these files, see
[`doc/ISAAC_ROS_ENV.md`](../doc/ISAAC_ROS_ENV.md).

## Layout

```
config/
├── project.env              — project identity: PROJECT_NAME, REGISTRY, LAUNCH_PKG,
│                              LAUNCH_FILE, DEPLOY_TAG
├── cyclone_profile.xml      — CycloneDDS network config (network interface, multicast)
├── config.yaml              — default ROS node parameter configs
├── dockerargs               — extra `docker run` flags for the dev container
├── entrypoint_additions     — extra `docker run` flags for the dev container
│   └── ...
└── docker/
    ├── Dockerfile.project   — REQUIRED: this project's apt packages + rosdep install
    └── Dockerfile.<key>     — OPTIONAL: vendor/extra layers (e.g. Dockerfile.zed),
                                auto-discovered, built between `orx` and `project`
```

## Files

- **`project.env`** — sourced by `scripts/run_dev.sh`, `scripts/launch.sh`, and
  `scripts/deploy.sh`. Set `PROJECT_NAME`, `REGISTRY`, `LAUNCH_PKG`,
  `LAUNCH_FILE`, `DEPLOY_TAG` here. This is the only file every new project
  must edit.

- **`cyclone_profile.xml`** — CycloneDDS config used by default. Edit
  `<NetworkInterface name="...">` to match the host NIC (`ip link` to find
  it). Can be overridden per-host without editing this file by setting
  `CYCLONEDDS_PROFILE=/path/to/other.xml` before running `run_dev_orx.sh`/
  `launch_orx.sh`.

- **`config.yaml`** — default parameter values for the project's ROS nodes,
  baked into the standalone deploy image and mountable into the dev
  container. See the structure comment at the top of the file.

- **`dockerargs`** — extra flags appended to every `docker run` for the dev
  container (comments and blank lines are stripped before use). Must **not**
  contain `-e CYCLONEDDS_URI` — that's injected dynamically based on
  `CYCLONEDDS_PROFILE`/`cyclone_profile.xml`.

- **`docker/Dockerfile.project`** — required. Installs this project's apt
  packages and runs `rosdep install` against `src/**/package.xml` (only
  `package.xml` files are copied in, not source, so this layer stays cached
  until a dependency actually changes).

- **`docker/Dockerfile.<key>`** (optional) — any other `Dockerfile.<key>`
  dropped in this directory is auto-discovered as a vendor/extra image layer
  (e.g. a ZED SDK layer), built after `orx` and before `project`, in
  alphabetical order by key. Its build context defaults to `config/docker/`
  itself (not the workspace root), so bring any auxiliary assets it needs
  (install scripts, arch-specific package lists) as siblings here, e.g.
  `config/docker/zed/install_zed.sh`, referenced from `Dockerfile.zed` with a
  path relative to `config/docker/`.

  If the Dockerfile you want actually lives inside a package under `src/`
  (e.g. a git submodule ships its own compression-node Dockerfile), don't
  point discovery at `src/` — instead symlink it in:
  `ln -s ../../src/<pkg>/docker/Dockerfile.<key> config/docker/Dockerfile.<key>`.
  It's then discovered as an ordinary vendor layer above. Since build context
  is still `config/docker/` itself, any sibling assets that Dockerfile
  `COPY`s must also be symlinked (or copied) into `config/docker/`.

## Project-level entrypoint additions

Scripts here are merged (by `config/docker/Dockerfile.project`) into
`/usr/local/bin/scripts/entrypoint_additions/` in the dev image, alongside
any template-level scripts from `scripts/entrypoint_additions/`. The base
Isaac ROS image's `workspace-entrypoint.sh` scans that merged directory at
container start: files whose name contains `.user.` are run via
`gosu ${USERNAME}` (as the container's non-root user), everything else is
`source`d as root.

Every file must match `NN-name.sh` (e.g. `50-example.sh`,
`60-my-project.user.sh`), where `NN` is a two-digit numeric prefix in the
range **50-99**, reserved for this directory. Template-level scripts (in
`scripts/entrypoint_additions/`) reserve **00-49**. Since both directories
get merged into one flat directory that's scanned alphabetically, this range
split guarantees all template scripts run before all project scripts, with
fully explicit ordering otherwise.

See `doc/ISAAC_ROS_SETUP.doclang.md`'s "Entrypoint additions" section for
the full design.

## No edits needed elsewhere

Adding any of the above — even a brand-new vendor layer — never requires
touching `scripts/`. The image layer composition
(`scripts/.build_image_layers.yaml`, `scripts/.isaac-ros-cli/config.yaml`) is
regenerated from what's on disk on every `run_dev_orx.sh`/`launch_orx.sh`
invocation.
