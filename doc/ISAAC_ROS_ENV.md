# Isaac ROS Development Environment

A reproducible Docker-based workflow for ROS 2 development on top of the [Isaac ROS CLI](https://nvidia-isaac-ros.github.io/getting_started/dev_env_setup.html). The same mechanism works for any project — only the files under [`config/`](#configuration-files) need to change.

---

## File layout

```
run_dev_orx.sh          — thin wrapper: start (or rebuild) the dev container
launch_orx.sh           — thin wrapper: build the ROS 2 package and run a launch file inside the container
build_package_orx.sh    — thin wrapper: colcon build (delegates to scripts/build_package.sh)

config/                  — VISIBLE: everything you edit when adapting this template
  project.env             — project identity (registry, package, launch file, deploy tag)
  cyclone_profile.xml     — CycloneDDS network config (network interface, multicast, buffers)
  config_orx.yaml         — ROS node params (e.g. H264 decoder topic remaps)
  dockerargs              — extra docker run flags (privileges, env vars)
  docker/
    Dockerfile.project    — project-specific apt packages + rosdep install

scripts/                  — HIDDEN/IMMUTABLE: do not hand-edit, see scripts/NOEDIT.md
  run_dev.sh, launch.sh, build_package.sh, deploy.sh, lib/common.sh
                           — real mechanism behind the three root wrappers + the deploy image build
  .isaac_ros_common-config, .build_image_layers.yaml
                           — static isaac-ros-cli config (CLI-mandated path, fixed content)
  .isaac-ros-cli/config.yaml
                           — GENERATED on every run_dev.sh/launch.sh invocation, gitignored
  docker/
    Dockerfile.orx         — generic infra packages every project needs
    Dockerfile.deploy, entrypoint.sh
                           — standalone deploy image recipe (plain `docker build`, decoupled from isaac-ros CLI)
```

Why two Dockerfiles for the dependency layer? `Dockerfile.orx` (in `scripts/`) installs
packages every project on this template needs regardless of its own dependencies (e.g.
`rmw_cyclonedds_cpp`) and never changes per project. `Dockerfile.project` (in `config/`)
installs whatever *your* packages declare via `rosdep`. Splitting them this way is what
lets `scripts/.build_image_layers.yaml` and the image-key list stay fixed across every
project — see [Docker image layer architecture](#docker-image-layer-architecture).

---

## Daily workflow

### 1. Start the dev container

```bash
./run_dev_orx.sh
```

What it does, in order:

1. Checks for a locally cached image (`cached_isaac_run_dev_image_local:latest`).
2. If none exists, pulls the pre-built image from the registry defined in `config/project.env`.
3. If the pull fails, builds the image locally from `Dockerfile.orx` + `Dockerfile.project`.
4. Injects CycloneDDS configuration (see [CycloneDDS](#cyclonedds)).
5. Starts the container via `isaac-ros activate` and drops you into a shell at `/workspaces/isaac_ros-dev`.

The workspace root is bind-mounted at `/workspaces/isaac_ros-dev` — edits on the host are immediately visible inside the container.

### 2. Build the ROS 2 package

```bash
# From inside the container:
bash scripts/build_package.sh

# Or from the host (delegates to the same script):
bash build_package_orx.sh
```

This runs `colcon build --symlink-install`. With `--symlink-install`, Python and launch files are symlinked so you do not need to rebuild after editing them — only C++ changes require a rebuild.

### 3. Run a launch file

```bash
# From inside the container:
source install/setup.bash
ros2 launch <LAUNCH_PKG> <LAUNCH_FILE>
```

Or from the host in one command (builds if needed, then launches):

```bash
./launch_orx.sh
```

The default package and launch file come from `config/project.env`. Pass a different launch file as the first argument:

```bash
./launch_orx.sh other_launch.launch.py [launch_args...]
```

---

## Rebuilding the Docker image

Rebuild when you modify `config/docker/Dockerfile.project` (new apt packages, changed `package.xml` dependencies) — or, much more rarely, `scripts/docker/Dockerfile.orx`:

```bash
./run_dev_orx.sh --rebuild
```

This calls `isaac-ros activate --build-local`, builds all layers in the order defined in `scripts/.build_image_layers.yaml`, then:
- Tags the result as `cached_isaac_run_dev_image_local:latest` (used locally).
- Tags it as `<REGISTRY>/<PROJECT_NAME>:dev` so it can be pushed to the registry.

To publish to the registry after a local build:

```bash
docker push <REGISTRY>/<PROJECT_NAME>:dev
```

---

## Standalone deploy image

Unlike `:dev`, the `:deploy`-tagged image bakes in a full colcon build of `src/` and a
`ros2 launch` entrypoint, so it can be pulled from the registry and run with no source
checkout at all.

### Build and push

```bash
# Prerequisite: ./run_dev_orx.sh has been run at least once, so :dev exists locally.
./scripts/deploy.sh build   # build only, tag locally as ${REGISTRY}/${PROJECT_NAME}:${DEPLOY_TAG}
./scripts/deploy.sh push    # build + push to the registry
```

`scripts/deploy.sh` is invoked directly (no root wrapper) — it's a release action, not a
daily dev command.

### Run it (no repo required)

```bash
docker run -it --rm \
    --privileged \
    --volume /run/udev:/run/udev:ro \
    <REGISTRY>/<PROJECT_NAME>:<DEPLOY_TAG>
```

`--privileged` and the udev volume mount are still required `docker run` flags — they
can't be baked into an image. Everything else (launch file, ROS domain, DDS profile) has
a sane default baked in, but stays overridable:

```bash
# Different launch file
docker run -it --rm --privileged --volume /run/udev:/run/udev:ro \
    -e LAUNCH_FILE=other_launch.launch.py \
    <REGISTRY>/<PROJECT_NAME>:<DEPLOY_TAG>

# Different ROS_DOMAIN_ID
docker run -it --rm --privileged --volume /run/udev:/run/udev:ro \
    -e ROS_DOMAIN_ID=5 \
    <REGISTRY>/<PROJECT_NAME>:<DEPLOY_TAG>

# Custom CycloneDDS profile — mount over the baked-in default
docker run -it --rm --privileged --volume /run/udev:/run/udev:ro \
    -v /host/my_dds.xml:/workspaces/isaac_ros-dev/config/cyclone_profile.xml:ro \
    <REGISTRY>/<PROJECT_NAME>:<DEPLOY_TAG>
```

---

## Configuration files

### `config/project.env` — project identity

Single source of truth sourced by `scripts/run_dev.sh`, `scripts/launch.sh`, and `scripts/deploy.sh`. The only file that changes between projects (aside from the Docker and DDS configs):

```bash
PROJECT_NAME="my-project"               # used to name the registry image
REGISTRY="registry.example.com/my-org" # container registry prefix
LAUNCH_PKG="my_package"                 # ROS 2 package containing the default launch file
LAUNCH_FILE="my_node.launch.py"         # default launch file
DEPLOY_TAG="deploy"                     # tag suffix for the standalone deploy image
```

The dev image is derived as `${REGISTRY}/${PROJECT_NAME}:dev`; the deploy image as
`${REGISTRY}/${PROJECT_NAME}:${DEPLOY_TAG}`.

### `scripts/` — do not edit

Everything under `scripts/` is machine-owned: either static template mechanism, or
(for `scripts/.isaac-ros-cli/config.yaml`) regenerated fresh on every invocation from
`config/project.env`. See `scripts/NOEDIT.md`. If you think you need to edit something
in `scripts/`, you almost certainly want to edit the corresponding file in `config/`
instead.

### `config/docker/Dockerfile.project` — project dependency layer

The Docker layer you maintain. It runs on top of `scripts/docker/Dockerfile.orx` and:

1. Installs any project-specific apt packages.
2. Copies only `package.xml` files (not source code) and runs `rosdep install` — this layer is Docker-cached until a `package.xml` changes, so `colcon build` inside the container never needs a network call.

```dockerfile
ARG BASE_IMAGE
FROM ${BASE_IMAGE}

RUN apt-get update && apt-get install -y --no-install-recommends \
    ros-jazzy-my-dep \
    && rm -rf /var/lib/apt/lists/*

COPY --parents src/**/package.xml /tmp/src
RUN apt-get update \
    && rosdep update \
    && rosdep install --from-paths /tmp/src --ignore-src -r -y \
    && rm -rf /tmp/src /var/lib/apt/lists/*
```

### `config/dockerargs` — docker run flags

Extra flags appended to every `docker run` call for the **dev** container (the deploy
image bakes its own defaults instead, see [Standalone deploy image](#standalone-deploy-image)):

```
--privileged
--volume /run/udev:/run/udev:ro
-e RMW_IMPLEMENTATION=rmw_cyclonedds_cpp
-e ROS_DOMAIN_ID=1
```

`CYCLONEDDS_URI` is intentionally absent here — it is injected dynamically by
`scripts/run_dev.sh` and `scripts/launch.sh` (see [CycloneDDS](#cyclonedds)).

---

## CycloneDDS

The container uses CycloneDDS as the ROS 2 middleware (`RMW_IMPLEMENTATION=rmw_cyclonedds_cpp`). The network interface, multicast, and socket buffer settings are in `config/cyclone_profile.xml`.

**Default** — the workspace profile is used automatically; no action needed:

```bash
./run_dev_orx.sh
```

**External profile** — to share a single DDS config across multiple projects, set `CYCLONEDDS_PROFILE` on the host before running. The file is bind-mounted read-only into the container:

```bash
export CYCLONEDDS_PROFILE=/shared/configs/robot_dds.xml
./run_dev_orx.sh
# or
CYCLONEDDS_PROFILE=/shared/configs/robot_dds.xml ./launch_orx.sh
```

**Socket buffer size warning** — if you see `failed to increase socket receive buffer size`, run on the host:

```bash
sudo sysctl -w net.core.rmem_max=10485760
sudo sysctl -w net.core.rmem_default=10485760
```

To make this persistent, add those two lines to `/etc/sysctl.d/99-cyclonedds.conf`.

**Changing the network interface** — edit `config/cyclone_profile.xml`:

```xml
<NetworkInterface name="eth0" multicast="true" />
```

Use `ip link` on the host to find the correct interface name.

---

## Docker image layer architecture

| Layer | Dockerfile location | Purpose |
|-------|-------------------|---------|
| `isaac_ros` | `/etc/isaac-ros-cli/docker/Dockerfile.isaac_ros` | NVIDIA base (CUDA, cuDNN, Isaac ROS) |
| `noble` | `/etc/isaac-ros-cli/docker/Dockerfile.noble` | Ubuntu Noble base tweaks |
| `orx` | `scripts/docker/Dockerfile.orx` | Generic infra packages, never project-specific |
| `project` | `config/docker/Dockerfile.project` | This project's ROS packages and rosdep deps |

`scripts/.build_image_layers.yaml`'s `image_key_order` is a single dotted entry,
`isaac_ros.orx.project` — the isaac-ros CLI only reads the *first* list entry and splits
it by `.` to get the build order, so a second list entry would silently be ignored. This
single combined key is what makes the file project-independent: the key names (`orx`,
`project`) are fixed template conventions, not derived from `PROJECT_NAME`.

---

## Docker args loading order

When `isaac-ros activate` starts the container it collects docker run flags from three sources:

```
1. $DOCKER_ARGS_FILE              loaded FIRST  (set by scripts/run_dev.sh / scripts/launch.sh)
2. ~/.isaac_ros_dev-dockerargs    user-level
3. scripts/.isaac_ros_dev-dockerargs  loaded LAST (not used by this template — see below)
```

This template no longer relies on the CLI's native discovery of source 3 at all:
`config/dockerargs` is read directly by `scripts/lib/common.sh` and injected entirely
through `$DOCKER_ARGS_FILE` (source 1), which is always reliably read. Because
`CYCLONEDDS_URI` only ever appears in source 1, the value resolved from
`CYCLONEDDS_PROFILE` (or the workspace default) always takes effect.

---

## Adapting to a new project

Copy this repository structure and change the following files:

| File | What to change |
|------|---------------|
| `config/project.env` | `PROJECT_NAME`, `REGISTRY`, `LAUNCH_PKG`, `LAUNCH_FILE`, `DEPLOY_TAG` |
| `config/docker/Dockerfile.project` | apt packages, `COPY --parents src/**/package.xml` |
| `config/cyclone_profile.xml` | `NetworkInterface name` (match your host NIC) |
| `config/config_orx.yaml` | ROS node params, if your packages use it |

Nothing under `scripts/` needs to change — that's the point of the split. The root
wrappers (`run_dev_orx.sh`, `launch_orx.sh`, `build_package_orx.sh`) are fully generic
and require no changes either.

---

## Quick reference

| Task | Command |
|------|---------|
| Start dev container | `./run_dev_orx.sh` |
| Rebuild Docker image | `./run_dev_orx.sh --rebuild` |
| Build ROS 2 package | `bash scripts/build_package.sh` |
| Run default launch file | `./launch_orx.sh` |
| Run a different launch file | `./launch_orx.sh other.launch.py [args]` |
| Use an external DDS profile | `CYCLONEDDS_PROFILE=/path/to/dds.xml ./run_dev_orx.sh` |
| Push dev image to registry | `docker push <REGISTRY>/<PROJECT_NAME>:dev` |
| Build standalone deploy image | `./scripts/deploy.sh build` |
| Build + push standalone deploy image | `./scripts/deploy.sh push` |
| Run standalone deploy image (no repo) | `docker run --privileged --volume /run/udev:/run/udev:ro <REGISTRY>/<PROJECT_NAME>:<DEPLOY_TAG>` |
