# `config/` — project-specific, VISIBLE

Everything in this directory is what changes when this template is forked
for a new project. Nothing under `scripts/` should ever need to change — see
`scripts/NOEDIT.md`. For the full mechanism behind these files, see
[`doc/ISAAC_ROS_ENV.md`](../doc/ISAAC_ROS_ENV.md).

## Layout

```
config/
├── project.env             — project identity: PROJECT_NAME, REGISTRY, LAUNCH_PKG,
│                              LAUNCH_FILE, DEPLOY_TAG
├── cyclone_profile.xml      — CycloneDDS network config (network interface, multicast)
├── config.yaml              — default ROS node parameter configs
├── dockerargs               — extra `docker run` flags for the dev container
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

## Package-specific layers (not under `config/`)

A ROS package under `src/<pkg>/` (including a git submodule) can ship its
own `docker/Dockerfile.<key>` to add a layer specific to that package (e.g. a
compression-node Dockerfile). These are auto-discovered the same way, built
after `project`, with the package's own directory as build context. The key
must be globally unique across all packages under `src/`. See `doc/
ISAAC_ROS_ENV.md`'s "Docker image layer architecture" section for the full
discovery rules.

## No edits needed elsewhere

Adding any of the above — even a brand-new vendor or package layer — never
requires touching `scripts/`. The image layer composition
(`scripts/.build_image_layers.yaml`, `scripts/.isaac-ros-cli/config.yaml`) is
regenerated from what's on disk on every `run_dev_orx.sh`/`launch_orx.sh`
invocation.
