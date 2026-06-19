---
doclang: "1.0"
id: isaac-ros-dev-environment
title: Isaac ROS Development Environment — Setup Guide
purpose: >
  Enable an AI agent to understand, operate, and replicate this Isaac ROS
  containerised development environment for any ROS 2 package.
audience: AI agent
scope: >
  Covers how the environment works (conceptual model), how to use it day-to-day,
  how to build/run the standalone deploy image, and how to wire up a new ROS 2
  package from scratch.
---


# @context

## What this environment is

This is a Docker-based development environment built on the **Isaac ROS CLI**
(`isaac-ros activate`). It provides a reproducible container with CUDA, ROS 2
Jazzy, and project-specific dependencies pre-installed.

The key property is that the **workspace root on the host is bind-mounted** at
`/workspaces/isaac_ros-dev` inside the container. Every file the agent creates
or edits on the host is instantly visible inside the container without
rebuilding the image.

## Mental model: project-specific config vs. fixed mechanism

```
config/    — VISIBLE.   Everything that changes between projects.
scripts/   — HIDDEN.    Everything generic/fixed. Never hand-edited.
             (scripts/ exists at this exact path because the isaac-ros CLI
             hardcodes it — see @architecture — and this template also uses
             it to host its own run/launch/build/deploy mechanism, since
             that directory is already fixed infrastructure.)
```

```
Host filesystem  ←→  bind-mount  ←→  Container (/workspaces/isaac_ros-dev)
      ↑
  Docker image (read-only at runtime)
      = Base Isaac ROS image
      + scripts/docker/Dockerfile.orx       (generic infra packages, fixed)
      + config/docker/Dockerfile.project    (this project's deps)
      + optional vendor layers (e.g. ZED SDK)
```

Separating the image (slow to build, rarely changes) from the workspace
(fast to edit, changes constantly) is the core design principle — and within
the image, separating the generic infra layer from the project-specific layer
is what keeps `scripts/.build_image_layers.yaml` and
`scripts/.isaac-ros-cli/config.yaml` project-independent (the latter is fully
generated, never hand-edited at all — see @architecture).

## Runtime identity of this specific project

The following values are specific to this project. When adapting to a new
project, all of these change — but only in `config/project.env`, never in
`scripts/`.

| Variable | Current value |
|----------|--------------|
| PROJECT_NAME | `data_annotator` |
| REGISTRY | `cr.gitlab.uzh.ch/bal-orx` |
| LAUNCH_PKG | `data_annotator` |
| LAUNCH_FILE | `orx_data_annotator.launch.py` |
| DEPLOY_TAG | `deploy` |
| container_name | `${PROJECT_NAME}_dev_container` (generated, not stored as a literal) |
| IMAGE_KEY (custom layers) | `orx`, `project` — fixed names, never project-specific |


# @vocabulary

| Term | Definition |
|------|-----------|
| `WORKSPACE` | Absolute path of the repository root on the host machine. |
| `IMAGE_KEY` | Short string identifying a Docker layer; must match the suffix of `Dockerfile.<IMAGE_KEY>`. Two keys are always fixed: `orx` (generic, `scripts/docker/Dockerfile.orx`) and `project` (project-specific, `config/docker/Dockerfile.project`). Beyond those, additional keys are **auto-discovered**, not hand-listed — see @architecture's "Layer discovery" section. |
| `PROJECT_NAME` | Kebab/snake-ish name used for the Docker registry image tag. Example: `my-robot-driver`. |
| `REGISTRY` | Container registry prefix. Example: `registry.example.com/my-org`. |
| `LAUNCH_PKG` | ROS 2 package name that contains the default launch file. |
| `LAUNCH_FILE` | Default `.launch.py` file inside `LAUNCH_PKG`. |
| `DEPLOY_TAG` | Tag suffix for the standalone deploy image: `${REGISTRY}/${PROJECT_NAME}:${DEPLOY_TAG}`. |
| `CONTAINER_NAME` | Docker container name for the dev container; must be unique per project on the same host. Generated as `${PROJECT_NAME}_dev_container` — never hand-set. |
| `NIC` | Host network interface name (e.g. `eth0`, `enp10s0`). Find with `ip link`. |
| `cached_isaac_run_dev_image_local:latest` | The machine-global Docker image tag that `isaac-ros activate --use-cached-build-image` looks for. Written as late as possible (just before `exec`/`activate`) to minimise the race window when multiple projects start simultaneously. |
| `IMAGE_KEY_ORDER` / `IMAGE_CONTEXT_OVERRIDES` / `IMAGE_PKG_DOCKER_DIRS` | Bash globals set by `scripts/lib/common.sh`'s `isaac_infra::discover_image_keys` — the discovered, ordered list of Docker layer keys, their `context_overrides` paths, and the literal directories of every discovered `src/*/docker/` (needed because the installed CLI does not glob-expand search dirs). Not project-specific config; computed fresh from what's on disk every invocation. See @architecture. |
| `CACHED_LOCAL` | Project-specific tag: `cached_isaac_run_dev_image_local_${PROJECT_NAME}:latest`. Used for all image resolution and consistency checks; stamped to the global tag only at the last moment. |
| `DEV_IMAGE` | Registry image: `${REGISTRY}/${PROJECT_NAME}:dev`. |
| `DEPLOY_IMAGE` | Registry image: `${REGISTRY}/${PROJECT_NAME}:${DEPLOY_TAG}`. Standalone, runnable with no repo present. |
| `CYCLONEDDS_PROFILE` | Optional host environment variable. If set, its value must be an absolute path to an external CycloneDDS XML config that will be mounted into the container. |


# @architecture

## File layout

```
WORKSPACE/
├── run_dev_orx.sh             — thin wrapper -> scripts/run_dev.sh
├── launch_orx.sh              — thin wrapper -> scripts/launch.sh
├── build_package_orx.sh       — thin wrapper -> scripts/build_package.sh
│
├── config/                     — VISIBLE, project-specific
│   ├── project.env             — PROJECT_NAME, REGISTRY, LAUNCH_PKG, LAUNCH_FILE, DEPLOY_TAG
│   ├── cyclone_profile.xml     — CycloneDDS network config
│   ├── config.yaml             — ROS node params (project-specific)
│   ├── dockerargs              — extra `docker run` flags for the dev container
│   └── docker/
│       ├── Dockerfile.project  — project apt packages + rosdep install
│       └── Dockerfile.<vendor> — OPTIONAL vendor/extra layer(s), auto-discovered;
│                                  any sibling assets they need live alongside them here
│
├── src/
│   └── <some_pkg>/
│       └── docker/
│           └── Dockerfile.<key> — OPTIONAL package-specific layer, auto-discovered;
│                                   context = the package's own directory
│
└── scripts/                    — HIDDEN, fixed mechanism (see scripts/NOEDIT.md)
    ├── lib/common.sh           ← GENERIC, shared helpers, never edit
    ├── run_dev.sh              ← GENERIC, real body of run_dev_orx.sh
    ├── launch.sh               ← GENERIC, real body of launch_orx.sh
    ├── build_package.sh        ← GENERIC, real body of build_package_orx.sh
    ├── deploy.sh                — build/push the standalone deploy image (invoked directly)
    ├── .isaac_ros_common-config        — GENERATED on every invocation, gitignored
    │                                     (Dockerfile search dirs — each discovered
    │                                     src/<pkg>/docker/ listed explicitly; the
    │                                     installed CLI does not glob-expand this array)
    ├── .isaac_ros_dev-dockerargs       — DOES NOT EXIST in this template (see Docker args section)
    ├── .isaac-ros-cli/
    │   └── config.yaml                — GENERATED on every invocation, gitignored
    ├── .build_image_layers.yaml       — GENERATED on every invocation, gitignored
    │                                     (image_key_order, build contexts — see
    │                                     @architecture's "Layer discovery" section)
    ├── TEMPLATE_VERSION                — hand-maintained version string (template
    │                                     maintainer only — see "Template versioning"
    │                                     in doc/ISAAC_ROS_ENV.md)
    └── docker/
        ├── Dockerfile.orx             — generic infra packages, fixed
        ├── Dockerfile.deploy          — standalone deploy image recipe
        └── entrypoint.sh              — deploy image entrypoint
```

## Two separate CLI config systems

The Isaac ROS CLI has two loaders that read different files for different
purposes. An agent MUST keep them in sync — though in this template, both are
now project-independent or generated, so "keeping in sync" mostly means "don't
touch them."

| File | Loader | Purpose | Key field |
|------|--------|---------|-----------|
| `scripts/.isaac-ros-cli/config.yaml` | `config_loader.py` | Runtime: which keys to include in image name | `additional_image_keys` (generated — see "Layer discovery" below) |
| `scripts/.build_image_layers.yaml` | `build_image_layers.py` | Build-time: layer build sequence | `image_key_order` (generated, single dotted entry) |

**Verified CLI behaviour (read from `/usr/lib/isaac-ros-cli/build_image_layers.py`):**
`Config.load()` parses `image_key_order` as
`[str(key).split('.') for key in x][0]` — i.e. it takes **only the first list
entry** and splits it on `.` to get the ordered key sequence; any further list
entries are silently ignored. This is why N custom layers must be expressed
as **one** dotted entry (e.g. `isaac_ros.orx.zed.project.h264`), not separate
list items. `resolve_dockerfiles()` then matches Dockerfiles by trying
progressively shorter dotted suffixes of that key list against
`Dockerfile.<suffix>` in the configured search dirs, so each key resolves to
its own separate Dockerfile even though the ordering key is one combined
string.

**Invariant:** every key in `additional_image_keys` MUST appear (in the same
relative order) inside the single `image_key_order` entry's dot-separated
sequence, and vice versa. This template guarantees the invariant by computing
both from the same discovery pass — see "Layer discovery" below — rather than
hand-listing keys in two places.

## Layer discovery — beyond the fixed `orx`/`project` pair

Simple projects only ever need the two fixed layers, `orx` (generic infra,
`scripts/docker/Dockerfile.orx`) and `project` (project deps,
`config/docker/Dockerfile.project`). Complex projects sometimes need more:

- **Vendor layers** — e.g. a ZED SDK Dockerfile that installs
  arch-dependent packages via auxiliary scripts. These are project-level
  opt-ins.
- **Package-specific layers** — e.g. a compression-node Dockerfile that
  ships *inside* a git-submodule ROS package under `src/<pkg>/docker/`.

Hand-editing `.build_image_layers.yaml`/`.isaac_ros_common-config` per
project to support these would break the "scripts/ is immutable mechanism"
rule. Instead, both extra layer kinds are **auto-discovered from what's on
disk**, by `scripts/lib/common.sh`'s `isaac_infra::discover_image_keys`
(called once per `run_dev.sh`/`launch.sh` invocation, before
`render_common_config`/`render_cli_config`/`render_build_image_layers`):

| Layer kind | Discovered from | Sort order | `context_overrides` |
|---|---|---|---|
| `isaac_ros`, `orx` | always present | first, fixed | `..`, `../..` (workspace root) |
| vendor | `config/docker/Dockerfile.<key>` (any key other than `project`) | alphabetical, before `project` | none set — defaults to `config/docker/` itself, so vendor Dockerfiles bring auxiliary assets (scripts, package lists) as siblings under `config/docker/`, not via the whole repo |
| `project` | always present | always last among `config/docker/` keys | `../..` (workspace root, needed for `COPY --parents src/**/package.xml`) |
| package-specific | `src/*/docker/Dockerfile.<key>` | alphabetical, after `project` | `..` (so the package's own directory is the build context) |

Composed example matching the doc's earlier "vendor + package" scenario:
`isaac_ros.orx.zed.project.h264`.

**Collision rule:** `context_overrides` is keyed only by suffix name, not by
directory, so two packages defining the same key would silently misroute a
build context. `isaac_infra::discover_image_keys` checks for this while
scanning `src/*/docker/` and aborts with a clear error naming both
conflicting packages, before `isaac-ros activate` is ever invoked.
Package-specific keys MUST therefore be globally unique across the whole
`src/` tree.

**Verified CLI behaviour — no glob expansion in `CONFIG_DOCKER_SEARCH_DIRS`:**
the installed isaac-ros-cli's `resolve_dockerfiles()` checks each configured
search dir with `Path.is_file()` literally; it does **not** glob-expand
wildcard entries like `../src/*/docker`, even though the file is bash-sourced.
A literal wildcard in that array silently never matches anything. Because of
this, `isaac_infra::discover_image_keys` also collects the resolved,
literal directory list for every package Dockerfile it finds
(`IMAGE_PKG_DOCKER_DIRS`), and `isaac_infra::render_common_config` writes
each one out explicitly into a regenerated `.isaac_ros_common-config` —
`scripts/.isaac_ros_common-config` is therefore **also a generated,
gitignored artifact**, not the static file earlier template versions shipped.

To add a layer: just drop the Dockerfile (and, for vendor layers, its
auxiliary assets) in the right place and re-run — nothing under `scripts/`
needs hand-editing, even though `.isaac_ros_common-config` now changes
per-project too (it's generated, like the other two).

## Why all three CLI config files are generated, not committed

`scripts/.isaac-ros-cli/config.yaml`, `scripts/.build_image_layers.yaml`, and
`scripts/.isaac_ros_common-config` are all fully derivable from what's on
disk (project name plus discovered layer keys/directories). Rather than
hand-edit near-static files, `scripts/lib/common.sh`'s
`isaac_infra::render_cli_config`, `isaac_infra::render_build_image_layers`,
and `isaac_infra::render_common_config` regenerate them from
`config/project.env`'s `PROJECT_NAME` and the `IMAGE_KEY_ORDER`/
`IMAGE_CONTEXT_OVERRIDES`/`IMAGE_PKG_DOCKER_DIRS` globals set by
`isaac_infra::discover_image_keys`, at the start of every
`run_dev.sh`/`launch.sh` invocation. All three are gitignored. An agent must
never treat any of them as source of truth — read `config/project.env`'s
`PROJECT_NAME` for `container_name` (`${PROJECT_NAME}_dev_container`), and
read what's actually on disk under `config/docker/`/`src/*/docker/` for the
layer composition.

## Docker args loading — CLI limitation and workaround

`/usr/lib/isaac-ros-cli/run_dev.py` collects docker run flags from these
sources (read in order, Docker uses the **last** occurrence of any `-e KEY`):

```
Position 1 — $DOCKER_ARGS_FILE                   (always read — reliable)
Position 2 — ~/.isaac_ros_dev-dockerargs          (user-level, optional)
Position 3 — $ISAAC_ROS_WS/scripts/.isaac_ros_dev-dockerargs  OR
             /etc/isaac-ros-cli/.isaac_ros_dev-dockerargs     (fallback)
```

**Known CLI bug:** two modules in the CLI interpret `ISAAC_ROS_WS` differently:

| Module | Expects `ISAAC_ROS_WS` to be | Constructs path |
|--------|------------------------------|-----------------|
| `run_dev.py` (dockerargs) | workspace root | `$ISAAC_ROS_WS/scripts/.isaac_ros_dev-dockerargs` |
| `isaac_ros_common_config_utils.py` (build config) | scripts dir | `$ISAAC_ROS_WS/../scripts/.build_image_layers.yaml` |

These expectations are mutually exclusive. We set `ISAAC_ROS_WS="${WORKSPACE}/scripts"`
to satisfy the build config loader (this is also the literal, hardcoded
directory name both modules eventually resolve to for the build-config path —
it cannot be renamed). As a side effect, `run_dev.py` constructs
`${WORKSPACE}/scripts/scripts/.isaac_ros_dev-dockerargs` (double `scripts/`),
which does not exist, so it falls back to `/etc/isaac-ros-cli/.isaac_ros_dev-dockerargs`
(which only mounts user home directories — not our env vars).

**Workaround:** this template doesn't maintain a `scripts/.isaac_ros_dev-dockerargs`
file at all. `scripts/run_dev.sh` and `scripts/launch.sh` read `config/dockerargs`
directly (via `scripts/lib/common.sh`'s `isaac_infra::build_docker_args_file`,
stripping comments/blanks with `grep`) and write its content into the
`$DOCKER_ARGS_FILE` temp file, which IS always reliably read at position 1.
`CYCLONEDDS_URI` is appended after.

```
DOCKER_ARGS_FILE temp file (position 1) contains:
  1. content of config/dockerargs  (--privileged, -e RMW_IMPLEMENTATION, …)
  2. -e CYCLONEDDS_URI=…  (resolved from CYCLONEDDS_PROFILE or config/cyclone_profile.xml)
  [launch.sh only: --detach prepended at the top]
```

## Multi-project cache — design

`cached_isaac_run_dev_image_local:latest` is a **machine-global** Docker tag.
Any `isaac-ros activate --build-local` on any project on the host overwrites it.
All containers in this setup share `ROS_DOMAIN_ID=1` by design — they are
intended to communicate with each other over ROS.

**Simultaneous-startup safety:** each script maintains a **project-specific**
tag `CACHED_LOCAL = cached_isaac_run_dev_image_local_${PROJECT_NAME}:latest` for
all image resolution and consistency checks. The global tag is only written in
the final line before `isaac-ros activate`, minimising the race window to a
single `docker tag` call. This logic is centralised in
`scripts/lib/common.sh`'s `isaac_infra::stamp_global_cache` and
`isaac_infra::consistency_guard`, called identically from both
`scripts/run_dev.sh` and `scripts/launch.sh`.

## CycloneDDS configuration

The container always uses CycloneDDS as RMW:
`RMW_IMPLEMENTATION=rmw_cyclonedds_cpp` (set in `config/dockerargs`,
injected via `DOCKER_ARGS_FILE` by the run/launch scripts).

`CYCLONEDDS_URI` resolution at container start:

```
if $CYCLONEDDS_PROFILE is set on the host:
    → mount that file as /cyclone_profile.xml (read-only) inside container
    → set CYCLONEDDS_URI=/cyclone_profile.xml
else:
    → set CYCLONEDDS_URI=/workspaces/isaac_ros-dev/config/cyclone_profile.xml
       (the project's own XML file, visible via bind-mount)
```

This lets a single DDS config be shared across multiple projects by setting
`CYCLONEDDS_PROFILE` on the host.

## Standalone deploy image — build & runtime model

Decoupled entirely from the isaac-ros CLI: built via plain `docker build`,
never referenced from `scripts/.build_image_layers.yaml` or
`isaac-ros activate`.

| Aspect | Design |
|--------|--------|
| Base image | `${REGISTRY}/${PROJECT_NAME}:dev` (the already-built dev image), passed as `--build-arg BASE_IMAGE`. Must already exist locally — `scripts/deploy.sh` does not auto-pull it. |
| Source | `COPY src/` (full source, not just `package.xml` — unlike the dev dependency layers) |
| Build | `colcon build` runs **inside** `Dockerfile.deploy` (this is the one place in the whole template where `colcon build` happens inside a Dockerfile — explicitly allowed only for this file, see @constraints C4). |
| Baked config | `config/cyclone_profile.xml`, `config/config.yaml` are `COPY`-ed in at fixed in-image paths. |
| Baked-but-overridable | `LAUNCH_PKG`, `LAUNCH_FILE` — both `ARG` (build-time default from `config/project.env`) and `ENV` (so `docker run -e LAUNCH_FILE=...` overrides at runtime). |
| Baked, not overridable via image rebuild needed | `RMW_IMPLEMENTATION=rmw_cyclonedds_cpp`, `ROS_DOMAIN_ID=1`, `CYCLONEDDS_URI` (all plain `ENV`, still overridable via `docker run -e`). |
| Entrypoint | `scripts/docker/entrypoint.sh` — sources ROS + `install/setup.bash`, execs `ros2 launch "${LAUNCH_PKG}" "${LAUNCH_FILE}" "$@"`. |
| Runtime flags NOT baked in | `--privileged`, the udev volume mount — these are `docker run` flags, can't be image properties. Documented as required flags for the consumer. |


# @operations

## Operation: start the dev container

```bash
./run_dev_orx.sh
```

### What happens (in order)

1. Sources `config/project.env` to get `REGISTRY` and `PROJECT_NAME`.
2. Calls `isaac_infra::render_cli_config` to regenerate `scripts/.isaac-ros-cli/config.yaml`.
3. Builds a temp `$DOCKER_ARGS_FILE` via `isaac_infra::build_docker_args_file`:
   - Reads `config/dockerargs` (strips comments/blanks) and appends all lines.
   - Appends `-e CYCLONEDDS_URI=...` (resolved from `CYCLONEDDS_PROFILE` or `config/cyclone_profile.xml`).
4. Checks for `CACHED_LOCAL` (`cached_isaac_run_dev_image_local_${PROJECT_NAME}:latest`) locally.
   - If found → skip to step 6.
   - If not found → attempt `docker pull ${REGISTRY}/${PROJECT_NAME}:dev`.
     - If pull succeeds → `docker tag` it as `CACHED_LOCAL` → skip to step 6.
     - If pull fails → build locally (step 5 `--rebuild` path).
5. `--rebuild` flag or pull failure: runs
   `isaac-ros activate --build-local` with `ISAAC_DIR=WORKSPACE` and
   `ISAAC_ROS_WS=WORKSPACE/scripts`. Tags result as both `CACHED_LOCAL` and
   `DEV_IMAGE`. Then runs GC: removes all
   `nvcr.io/nvidia/isaac/ros[:/]*-amd64*` images whose ID no longer
   matches the freshly built cache (stale rebuilds).
6. Consistency guard (`isaac_infra::consistency_guard`): compares `CACHED_LOCAL`
   to `DEV_IMAGE` by image ID. If they differ (e.g. CI pushed a newer image),
   repoints `CACHED_LOCAL` to `DEV_IMAGE` — instant, no network.
7. Stamps the global tag (`isaac_infra::stamp_global_cache`) — the only moment
   the global tag is written, minimising the race window.
8. Runs `isaac-ros activate --use-cached-build-image` with
   `DOCKER_ARGS_FILE` set → drops user into container shell at
   `/workspaces/isaac_ros-dev`.

## Operation: build the ROS 2 package

```bash
# From inside the container:
bash scripts/build_package.sh

# From the host:
bash build_package_orx.sh   # delegates to scripts/build_package.sh
```

Runs:
```bash
colcon build --symlink-install --base-paths src/ \
    --cmake-args=-DCMAKE_BUILD_TYPE=Release \
    --parallel-workers $(nproc)
```

`--symlink-install` means Python and launch files are symlinked — no rebuild
needed after editing them. C++ changes require a rebuild.

`rosdep install` is NEVER called here. All dependencies are pre-installed in
the Docker image via `Dockerfile.orx` + `Dockerfile.project`.

## Operation: run a launch file

```bash
# From the host (builds if needed, then launches):
./launch_orx.sh [LAUNCH_FILE [LAUNCH_ARGS...]]

# From inside the container:
source install/setup.bash
ros2 launch $LAUNCH_PKG $LAUNCH_FILE
```

`launch_orx.sh` (→ `scripts/launch.sh`) behaviour:
1. Consistency guard on `CACHED_LOCAL` (project-specific tag). Launch can be
   invoked without run_dev, so it guards independently. If `CACHED_LOCAL` is
   missing entirely, it attempts to pull `DEV_IMAGE` first.
2. Stamps global tag (`isaac_infra::stamp_global_cache`).
3. If the container is not running → build a `$DOCKER_ARGS_FILE` containing
   `--detach`, all lines from `config/dockerargs`, and `CYCLONEDDS_URI`. Start
   the container, then register a `trap` to stop it on exit.
4. Check inside the container whether a colcon build exists
   (`install/$LAUNCH_PKG/share/$LAUNCH_PKG/package.xml`). If not → build first.
5. `docker exec` the launch command.

## Operation: rebuild the Docker image

```bash
./run_dev_orx.sh --rebuild
```

When to use: after changing `config/docker/Dockerfile.project` (new apt
packages, changed `package.xml` dependencies), or — rarely — `scripts/docker/Dockerfile.orx`.

After rebuilding, push to registry so teammates can pull without rebuilding:
```bash
docker push ${REGISTRY}/${PROJECT_NAME}:dev
```

## Operation: build and push the standalone deploy image

```bash
# Prerequisite: ${REGISTRY}/${PROJECT_NAME}:dev must already exist locally
# (run ./run_dev_orx.sh or ./run_dev_orx.sh --rebuild first).
./scripts/deploy.sh build   # build only, tag locally
./scripts/deploy.sh push    # build + push to the registry
```

Builds `scripts/docker/Dockerfile.deploy` with `docker build` (workspace root
as context — `.dockerignore` already excludes `build/ install/ log/ .git/`),
passing `BASE_IMAGE=${REGISTRY}/${PROJECT_NAME}:dev`,
`LAUNCH_PKG`/`LAUNCH_FILE` from `config/project.env` as build args, tagging the
result `${REGISTRY}/${PROJECT_NAME}:${DEPLOY_TAG}`.

## Operation: run the standalone deploy image (no repo clone required)

```bash
docker run -it --rm --privileged --volume /run/udev:/run/udev:ro \
    ${REGISTRY}/${PROJECT_NAME}:${DEPLOY_TAG}
```

This is the operation a consumer who only has the pulled image (no repo) runs.
Override examples:

```bash
# Different launch file
docker run -it --rm --privileged --volume /run/udev:/run/udev:ro \
    -e LAUNCH_FILE=other.launch.py \
    ${REGISTRY}/${PROJECT_NAME}:${DEPLOY_TAG}

# Custom CycloneDDS profile, mounted over the baked-in default
docker run -it --rm --privileged --volume /run/udev:/run/udev:ro \
    -v /host/my_dds.xml:/workspaces/isaac_ros-dev/config/cyclone_profile.xml:ro \
    ${REGISTRY}/${PROJECT_NAME}:${DEPLOY_TAG}
```


# @setup — wiring a new ROS 2 package

Follow these steps in order. Do NOT skip or reorder.

## Step 1 — Collect required information

Before creating any file, resolve these values. If any cannot be inferred,
ask the user.

| Symbol | How to resolve |
|--------|---------------|
| `PROJECT_NAME` | Repository name. Infer from directory name or ask. |
| `REGISTRY` | Container registry prefix. Ask the user. |
| `LAUNCH_PKG` | ROS 2 package name. Infer from `src/*/package.xml` where `<exec_depend>` suggests a node. |
| `LAUNCH_FILE` | Default launch file. Infer from `src/*/launch/*.launch.py`, or ask. |
| `DEPLOY_TAG` | Tag suffix for the standalone deploy image. Default `deploy` unless asked otherwise. |
| `NIC` | Run `ip link show` and ask user to confirm which interface to use. |
| `SUFFIX` | Naming suffix for the root wrapper scripts (e.g. `orx`). Ask the user. |

Note: there is no `IMAGE_KEY`/`CONTAINER_NAME` to resolve — both are fixed by
this template (`orx`/`project` keys; container name generated from
`PROJECT_NAME`).

## Step 2 — Validate prerequisites

```bash
which isaac-ros          # must succeed
ls src/*/package.xml     # must find at least one package
```

If either fails, report and stop.

## Step 3 — Create `config/project.env`

```bash
PROJECT_NAME="<PROJECT_NAME>"
REGISTRY="<REGISTRY>"
LAUNCH_PKG="<LAUNCH_PKG>"
LAUNCH_FILE="<LAUNCH_FILE>"
DEPLOY_TAG="<DEPLOY_TAG>"
```

## Step 4 — Create `config/docker/Dockerfile.project`

1. Scan `src/*/package.xml` for `<depend>`, `<build_depend>`, `<exec_depend>`.
2. Map each to a `ros-jazzy-*` apt package where available.
3. Do NOT install `ros-jazzy-rmw-cyclonedds-cpp` here — it's already in
   `scripts/docker/Dockerfile.orx`.

```dockerfile
ARG BASE_IMAGE
FROM ${BASE_IMAGE}

# Add any project-specific apt packages here.

COPY --parents src/**/package.xml /tmp/src
RUN apt-get update \
    && rosdep update \
    && rosdep install --from-paths /tmp/src --ignore-src -r -y \
    && rm -rf /tmp/src /var/lib/apt/lists/*
```

## Step 5 — Create `config/cyclone_profile.xml`

```xml
<CycloneDDS xmlns="https://cdds.io/config"
            xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"
            xsi:schemaLocation="https://cdds.io/config https://raw.githubusercontent.com/eclipse-cyclonedds/cyclonedds/master/etc/cyclonedds.xsd">
    <Domain id="any">
        <General>
            <Interfaces>
                <NetworkInterface name="<NIC>" multicast="true" />
            </Interfaces>
            <AllowMulticast>true</AllowMulticast>
            <EnableMulticastLoopback>true</EnableMulticastLoopback>
            <MaxMessageSize>65500B</MaxMessageSize>
        </General>
        <Internal>
            <SocketReceiveBufferSize min="10MB"/>
            <Watermarks>
                <WhcHigh>500kB</WhcHigh>
            </Watermarks>
        </Internal>
        <Discovery>
            <ParticipantIndex>auto</ParticipantIndex>
            <MaxAutoParticipantIndex>100</MaxAutoParticipantIndex>
        </Discovery>
    </Domain>
</CycloneDDS>
```

## Step 6 — Create `config/dockerargs`

```
--privileged
--volume /run/udev:/run/udev:ro
-e RMW_IMPLEMENTATION=rmw_cyclonedds_cpp
-e ROS_DOMAIN_ID=1
```

Rules:
- MUST NOT contain `-e CYCLONEDDS_URI` — injected dynamically by
  `scripts/run_dev.sh`/`scripts/launch.sh`.
- Comments (lines starting with `#`) and blank lines are stripped by `grep`
  before injection; they are safe to include for documentation.

## Step 7 — Create `.dockerignore` at workspace root

```
build/
install/
log/
.git/
```

Required because the workspace root is the Docker build context for both the
`project` layer and the standalone deploy image. Without this, colcon
artifacts (~GB) are sent to the Docker daemon on every build.

## Step 8 — Create the three root wrappers

```bash
#!/usr/bin/env bash
exec "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/scripts/run_dev.sh" "$@"
```
Save as `run_dev_<SUFFIX>.sh`; equivalent wrappers for `launch_<SUFFIX>.sh` →
`scripts/launch.sh` and `build_package_<SUFFIX>.sh` → `scripts/build_package.sh`.
`chmod +x` all three.

## Step 9 — Verify `scripts/` is untouched

Everything under `scripts/` (`run_dev.sh`, `launch.sh`, `build_package.sh`,
`deploy.sh`, `lib/common.sh`, `docker/Dockerfile.orx`,
`docker/Dockerfile.deploy`, `docker/entrypoint.sh`, `TEMPLATE_VERSION`) ships
with the template unmodified — note `.isaac_ros_common-config`,
`.build_image_layers.yaml`, and `.isaac-ros-cli/config.yaml` are all
generated artifacts (see @architecture's "Layer discovery"), so they aren't
part of this check. If any of these need to change to support a new
project, that is a sign the change belongs in `config/` instead — stop and
reconsider before editing `scripts/`.

## Step 10 (optional) — Add a vendor or package-specific layer

Only needed for complex projects. No edits to `scripts/` required — both
kinds are picked up automatically by `isaac_infra::discover_image_keys` on
the next `run_dev_<SUFFIX>.sh`/`launch_<SUFFIX>.sh` invocation.

- **Vendor layer** (e.g. ZED SDK): add `config/docker/Dockerfile.<key>`, plus
  any auxiliary assets it needs as siblings under `config/docker/` (its build
  context defaults to `config/docker/` itself, not the workspace root).
- **Package-specific layer**: add `src/<pkg>/docker/Dockerfile.<key>` inside
  the package (its build context is the package's own directory). The key
  MUST be globally unique across all packages under `src/` — see constraint
  C17.

After adding either, run `./run_dev_<SUFFIX>.sh --rebuild` and confirm the new
key appears in `scripts/.build_image_layers.yaml`'s `image_key_order` and
`scripts/.isaac-ros-cli/config.yaml`'s `additional_image_keys`.


# @constraints

These MUST hold at all times. Any agent modifying this environment MUST verify
each constraint after making changes.

| ID | Constraint |
|----|-----------|
| C1 | `CYCLONEDDS_URI` MUST NOT appear in `config/dockerargs`. |
| C2 | `ros-jazzy-rmw-cyclonedds-cpp` MUST be installed in `scripts/docker/Dockerfile.orx`, not in `config/docker/Dockerfile.project`. |
| C3 | `rosdep install` MUST NOT be called outside of `config/docker/Dockerfile.project`. |
| C4 | `colcon build` MUST NOT be called inside any Dockerfile **except** `scripts/docker/Dockerfile.deploy` (the standalone deploy image is the one deliberate exception — it bakes a full build into the image). |
| C5 | `additional_image_keys` (generated `scripts/.isaac-ros-cli/config.yaml`) MUST equal, in the same order, the dot-sequence in `scripts/.build_image_layers.yaml`'s single `image_key_order` entry (minus the leading `isaac_ros` key, which is implicit/base and never listed in `additional_image_keys`). Both MUST be produced by a single call to `isaac_infra::discover_image_keys` — never hand-listed separately. |
| C6 | The `context_overrides` entries for `isaac_ros`, `orx`, and `project` MUST resolve to the workspace root. Auto-discovered vendor keys (`config/docker/Dockerfile.<key>`) MUST NOT get an explicit override (so they default to `config/docker/` as context). Auto-discovered package keys (`src/*/docker/Dockerfile.<key>`) MUST be overridden to `..` (so the package's own directory is the context). |
| C7 | `.dockerignore` MUST exclude `build/`, `install/`, `log/`, `.git/`. |
| C8 | Only `package.xml` files are `COPY`-ed in `config/docker/Dockerfile.project` — never source files. (`scripts/docker/Dockerfile.deploy` is the deliberate exception — it `COPY`s full `src/`.) |
| C9 | Nothing under `scripts/` is hand-edited per project, with exactly one exception: `scripts/TEMPLATE_VERSION`, bumped only by the template repo's own maintainer, never by a project that forked/merged from it — see `scripts/NOEDIT.md` and "Template versioning" in `doc/ISAAC_ROS_ENV.md`. |
| C10 | `ISAAC_ROS_WS` MUST be `WORKSPACE/scripts` for all `isaac-ros activate` calls (required by `isaac_ros_common_config_utils.py` for build config discovery; this is also where this template's own mechanism scripts live — unchanged by the restructure). |
| C11 | `config/dockerargs` MUST be read by `scripts/run_dev.sh`/`scripts/launch.sh` (via `scripts/lib/common.sh`'s `isaac_infra::build_docker_args_file`) and injected into `$DOCKER_ARGS_FILE` — never rely on the CLI to find a `scripts/.isaac_ros_dev-dockerargs` file, which this template does not maintain. |
| C12 | The `CACHED_LOCAL`/global-tag-stamping logic MUST be implemented once in `scripts/lib/common.sh` (`isaac_infra::set_image_vars`, `isaac_infra::consistency_guard`, `isaac_infra::stamp_global_cache`) and used identically by both `scripts/run_dev.sh` and `scripts/launch.sh` — not duplicated inline. |
| C13 | `scripts/.isaac-ros-cli/config.yaml`, `scripts/.build_image_layers.yaml`, and `scripts/.isaac_ros_common-config` MUST all be generated artifacts (via `isaac_infra::render_cli_config`, `isaac_infra::render_build_image_layers`, and `isaac_infra::render_common_config` respectively), gitignored, never committed with project-specific content. |
| C14 | `scripts/docker/Dockerfile.deploy` MUST NOT be referenced by `scripts/.build_image_layers.yaml` or any `isaac-ros activate` invocation — it is built exclusively via plain `docker build`/buildx in `scripts/deploy.sh`, fully decoupled from the isaac-ros CLI. |
| C15 | `LAUNCH_PKG` and `LAUNCH_FILE` MUST be passed as both `ARG` and `ENV` in `scripts/docker/Dockerfile.deploy` so they have build-time defaults from `config/project.env` and remain overridable via `docker run -e`. |
| C16 | `image_key_order` in `scripts/.build_image_layers.yaml` MUST contain exactly one list entry (a dot-joined compound string) — the isaac-ros CLI silently ignores any entry beyond the first. |
| C17 | Package-specific image keys discovered from `src/*/docker/Dockerfile.<key>` MUST be unique across the whole `src/` tree. `isaac_infra::discover_image_keys` MUST abort with an error naming both conflicting packages if the same key is found under two different package directories — never let a collision pass through silently. |
| C18 | `scripts/CONFIG_DOCKER_SEARCH_DIRS` entries written by `isaac_infra::render_common_config` MUST be literal, fully-resolved directory paths, never a wildcard/glob pattern — the installed isaac-ros-cli's `resolve_dockerfiles()` checks each entry with a literal file existence test and does not glob-expand. |
| C19 | `scripts/TEMPLATE_VERSION` MUST exist, contain a single semver-shaped line, and be bumped only by the template repo's own maintainer in the same commit as the mechanism change it describes — never by a downstream project, and never accompanied by a changelog file (git history on the template's `main` is the source of truth for *why*; the file only records *that* and *how much*). |


# @validation

Run after completing setup or after any modification.

```bash
# 1. File existence
for f in \
    config/project.env \
    config/cyclone_profile.xml \
    config/dockerargs \
    config/docker/Dockerfile.project \
    run_dev_<SUFFIX>.sh \
    launch_<SUFFIX>.sh \
    build_package_<SUFFIX>.sh \
    .dockerignore \
    scripts/run_dev.sh \
    scripts/launch.sh \
    scripts/build_package.sh \
    scripts/deploy.sh \
    scripts/lib/common.sh \
    scripts/docker/Dockerfile.orx \
    scripts/docker/Dockerfile.deploy \
    scripts/docker/entrypoint.sh \
    scripts/NOEDIT.md \
    scripts/TEMPLATE_VERSION; do
    test -f "$f" || echo "MISSING: $f"
done

# 2. Executable bits
for f in run_dev_<SUFFIX>.sh launch_<SUFFIX>.sh build_package_<SUFFIX>.sh \
          scripts/run_dev.sh scripts/launch.sh scripts/build_package.sh \
          scripts/deploy.sh scripts/docker/entrypoint.sh; do
    test -x "$f" || echo "NOT EXECUTABLE: $f"
done

# 3. Bash syntax
for f in run_dev_<SUFFIX>.sh launch_<SUFFIX>.sh build_package_<SUFFIX>.sh \
          scripts/run_dev.sh scripts/launch.sh scripts/build_package.sh \
          scripts/deploy.sh scripts/lib/common.sh; do
    bash -n "$f"
done

# 4. Constraint C1 — CYCLONEDDS_URI absent from config/dockerargs
grep -q 'CYCLONEDDS_URI' config/dockerargs \
    && echo "VIOLATION C1: CYCLONEDDS_URI found in config/dockerargs"

# 4b. Constraint C11 — run/launch scripts use the shared dockerargs builder
grep -q "isaac_infra::build_docker_args_file" scripts/run_dev.sh \
    || echo "VIOLATION C11: run_dev.sh does not use the shared dockerargs builder"
grep -q "isaac_infra::build_docker_args_file" scripts/launch.sh \
    || echo "VIOLATION C11: launch.sh does not use the shared dockerargs builder"
test -f scripts/.isaac_ros_dev-dockerargs \
    && echo "VIOLATION C11: scripts/.isaac_ros_dev-dockerargs should not exist in this template"

# 4c. Constraint C12 — centralized cache-tag logic used by both scripts
for fn in isaac_infra::set_image_vars isaac_infra::consistency_guard isaac_infra::stamp_global_cache; do
    grep -q "$fn" scripts/lib/common.sh || echo "VIOLATION C12: $fn not defined in common.sh"
    grep -q "$fn" scripts/run_dev.sh || echo "VIOLATION C12: $fn not called from run_dev.sh"
    grep -q "$fn" scripts/launch.sh || echo "VIOLATION C12: $fn not called from launch.sh"
done

# 4d. Constraint C13 — generated CLI config + build layers + common-config are gitignored, not committed
git check-ignore -q scripts/.isaac-ros-cli/config.yaml \
    || echo "VIOLATION C13: scripts/.isaac-ros-cli/config.yaml is not gitignored"
git check-ignore -q scripts/.build_image_layers.yaml \
    || echo "VIOLATION C13: scripts/.build_image_layers.yaml is not gitignored"
git check-ignore -q scripts/.isaac_ros_common-config \
    || echo "VIOLATION C13: scripts/.isaac_ros_common-config is not gitignored"

# 4e. Constraint C14 — Dockerfile.deploy not wired into the CLI build
test -f scripts/.build_image_layers.yaml \
    && grep -rq 'Dockerfile.deploy' scripts/.build_image_layers.yaml \
    && echo "VIOLATION C14: Dockerfile.deploy referenced from build_image_layers.yaml"

# 4f. Constraint C16 — exactly one image_key_order entry (after generation)
test -f scripts/.build_image_layers.yaml \
    && [[ "$(yq '.image_key_order | length' scripts/.build_image_layers.yaml)" == "1" ]] \
    || echo "VIOLATION C16: image_key_order must have exactly one entry (run ./run_dev_<SUFFIX>.sh once first)"

# 4g. Constraint C5/C6/C17 — discovery function exists, used identically, and checks collisions
grep -q "isaac_infra::discover_image_keys" scripts/lib/common.sh \
    || echo "VIOLATION C5: isaac_infra::discover_image_keys not defined in common.sh"
for f in scripts/run_dev.sh scripts/launch.sh; do
    grep -q "isaac_infra::discover_image_keys" "$f" \
        || echo "VIOLATION C5: $f does not call isaac_infra::discover_image_keys"
done
grep -q "duplicate package image key" scripts/lib/common.sh \
    || echo "VIOLATION C17: no collision check found in isaac_infra::discover_image_keys"

# 4h. Constraint C18 — common-config search dirs are literal paths, not globs
grep -q "isaac_infra::render_common_config" scripts/lib/common.sh \
    || echo "VIOLATION C18: isaac_infra::render_common_config not defined in common.sh"
if [[ -f scripts/.isaac_ros_common-config ]] && grep -q '[*?]' scripts/.isaac_ros_common-config; then
    echo "VIOLATION C18: scripts/.isaac_ros_common-config contains a glob character"
fi

# 4i. Constraint C19 — TEMPLATE_VERSION exists and looks like a semver line
test -f scripts/TEMPLATE_VERSION || echo "VIOLATION C19: scripts/TEMPLATE_VERSION is missing"
grep -qE '^[0-9]+\.[0-9]+\.[0-9]+$' scripts/TEMPLATE_VERSION \
    || echo "VIOLATION C19: scripts/TEMPLATE_VERSION does not contain a single semver line"
test -f CHANGELOG.md && echo "VIOLATION C19: CHANGELOG.md should not exist — git history is the source of truth"

# 5. Constraint C5/C16 — key sync, generated at runtime
echo "Run ./run_dev_<SUFFIX>.sh once, then inspect:"
echo "  cat scripts/.isaac-ros-cli/config.yaml"
echo "  cat scripts/.build_image_layers.yaml"

# 6. No old filenames remain (note: .md files are NOT excluded — doc drift
# from an earlier incomplete deploy->launch rename is exactly what this check
# is meant to catch)
grep -rn 'project_orx\.env\|scripts/\.isaac_ros_dev-dockerargs\|scripts/docker/Dockerfile\.dependency\|deploy_orx\.sh\|deploy_<' \
    --include='*.sh' --include='*.py' --include='*.yaml' --include='*.md' .
```

All checks must produce no output (no missing files, no violations, no stale
references).
