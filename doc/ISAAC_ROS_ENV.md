# Isaac ROS Development Environment

A reproducible Docker-based workflow for ROS 2 development on top of the [Isaac ROS CLI](https://nvidia-isaac-ros.github.io/getting_started/dev_env_setup.html). The same mechanism works for any project — only the files under [`config/`](#configuration-files) need to change.

---

## File layout

```
run_dev_orx.sh          — thin wrapper: start (or rebuild) the dev container
launch_orx.sh           — thin wrapper: build the ROS 2 package and run a launch file inside the container
build_package_orx.sh    — thin wrapper: colcon build (delegates to scripts/build_package.sh)

config/                  — VISIBLE: everything you edit when adapting this template
  README.md               — short reference for this directory
  project.env             — project identity (registry, package, launch file, deploy tag)
  cyclone_profile.xml     — CycloneDDS network config (network interface, multicast, buffers)
  config.yaml             — ROS node params (e.g. H264 decoder topic remaps)
  dockerargs              — extra docker run flags (privileges, env vars)
  docker/
    Dockerfile.project    — project-specific apt packages + rosdep install
    Dockerfile.<key>      — OPTIONAL vendor/extra layer(s), auto-discovered (e.g. Dockerfile.zed).
                             Can be a symlink into a package under src/ (e.g. a submodule's
                             own Dockerfile) — see "Docker image layer architecture" below.

scripts/                  — HIDDEN/IMMUTABLE: do not hand-edit, see scripts/NOEDIT.md
  run_dev.sh, launch.sh, build_package.sh, deploy.sh, lib/common.sh
                           — real mechanism behind the three root wrappers + the deploy image build
  doctor.sh                — self-check: every structural and constraint check the
                             template documents, as a runnable script (exit 1 on drift)
  package_registry.sh, lib/registry.sh
                           — release/build/publish internal ORX ROS packages as .debs
                             to the BAL-ORX rosdep registry. Standalone: not part of the
                             container workflow above — see doc/ORX_PACKAGE_REGISTRY.md
  .isaac_ros_common-config, .build_image_layers.yaml, .isaac-home/.config/isaac-ros-cli/config.yaml
                           — GENERATED on every run_dev.sh/launch.sh invocation, gitignored
                             (.isaac_ros_common-config's search dirs are a fixed literal list —
                             the installed CLI does not glob-expand search dirs, so a wildcard
                             entry would silently match nothing)
  TEMPLATE_VERSION         — hand-maintained version string (template maintainer only)
  docker/
    Dockerfile.orx         — generic infra packages every project needs
    Dockerfile.deploy      — standalone deploy image recipe (plain `docker build`, decoupled from isaac-ros CLI)
```

Why two Dockerfiles for the dependency layer? `Dockerfile.orx` (in `scripts/`) installs
packages every project on this template needs regardless of its own dependencies (e.g.
`rmw_cyclonedds_cpp`) and never changes per project. `Dockerfile.project` (in `config/`)
installs whatever *your* packages declare via `rosdep`. Splitting them this way is what
lets the image-key composition be *derived* (auto-discovered from what's on disk) rather
than hand-maintained per project — see
[Docker image layer architecture](#docker-image-layer-architecture).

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
5. Starts the container via `isaac-ros activate --start-only` and drops you into a shell at `/workspaces/isaac_ros-dev`.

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

This calls `isaac-ros activate --build-only --build-local`, builds all layers in the order defined in `scripts/.build_image_layers.yaml`, then:
- Tags the result as `cached_isaac_run_dev_image_local:latest` (used locally).
- Tags it as `<REGISTRY>/<PROJECT_NAME>:dev` so it can be pushed to the registry.

**If the build fails**, the script stops and says so:

```
[isaac-infra] ERROR: the image build for '<PROJECT_NAME>' failed — no image was produced.
```

No container is started. This matters because `cached_isaac_run_dev_image_local:latest` is machine-global: without the check, a failed build would leave it pointing at the last image *any* project built successfully on this host, and you would land in that project's environment instead of your own. If you are ever unsure which environment a shell is in, `echo $PROJECT_NAME` inside the container is the answer.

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
(for the generated CLI config and `scripts/.build_image_layers.yaml`)
regenerated fresh on every invocation from `config/project.env` and whatever
Dockerfiles are discovered under `config/docker/`. See `scripts/NOEDIT.md`. If
you think you need to edit something in `scripts/`, you almost certainly want
to edit or add a file under `config/` instead.

### `config/docker/Dockerfile.project` — project dependency layer

The Docker layer you maintain. It runs on top of `scripts/docker/Dockerfile.orx` and:

Installs any project-specific apt packages — and nothing else. `rosdep install`
does not belong here: `Dockerfile.orx` already copies every
`src/**/package.xml` and resolves its dependencies one layer down, so that
layer stays Docker-cached until a `package.xml` changes and `colcon build`
inside the container never needs a network call.

```dockerfile
ARG BASE_IMAGE
FROM ${BASE_IMAGE}

RUN apt-get update && apt-get install -y --no-install-recommends \
    ros-jazzy-my-dep \
    && rm -rf /var/lib/apt/lists/*
```

### `config/docker/Dockerfile.<key>` — optional extra (vendor) layer

Only needed for complex projects. Drop a Dockerfile at
`config/docker/Dockerfile.<key>` (e.g. `Dockerfile.zed`) and it's picked up
automatically on the next `run_dev_orx.sh`/`launch_orx.sh` — no changes under
`scripts/` required. It's a project-level opt-in extra, built between `orx`
and `project`. Its build context is `config/docker/` itself, so ship any
auxiliary assets (install scripts, arch-specific package lists) as siblings
there.

If the Dockerfile you want actually lives inside a package under `src/`
(e.g. a git submodule ships its own compression-node Dockerfile), symlink it
into `config/docker/` instead of pointing discovery at `src/` directly:
```bash
ln -s ../../src/<pkg>/docker/Dockerfile.<key> config/docker/Dockerfile.<key>
```
It's then discovered as an ordinary vendor layer. Since build context is
still `config/docker/` itself, any sibling assets that Dockerfile `COPY`s
must also be symlinked (or copied) into `config/docker/`.

**Why not auto-discover `src/*/docker/` directly?** Earlier template
versions did. It broke down in practice: third-party ROS packages vendored
under `src/` (commonly as git submodules) often ship their own unrelated
`docker/` directory for their own out-of-tree Docker workflows, and the
`src/*/docker/Dockerfile.*` glob could not tell that apart from an
intentional layer for this template — causing spurious or colliding image
layers with no way to opt out per-package. The symlink pattern above gives
the same capability without silently vacuuming up every submodule's
unrelated Dockerfiles.

See [Docker image layer architecture](#docker-image-layer-architecture) for
the full discovery rules.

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
| *(vendor, optional)* | `config/docker/Dockerfile.<key>` | Project-level opt-in extras, e.g. a ZED SDK layer |
| `project` | `config/docker/Dockerfile.project` | This project's ROS packages and rosdep deps |

`isaac_ros` and `orx` are always present; `project` is always present and
always last among the `config/docker/` keys. Everything else is **discovered
from what's on disk**, not hand-listed:

- Every `config/docker/Dockerfile.<key>` other than `Dockerfile.project` is a
  vendor layer, sorted alphabetically, inserted before `project`. Its build
  context defaults to `config/docker/` itself — so a vendor layer brings any
  auxiliary assets (install scripts, arch-specific package lists) as
  siblings under `config/docker/`, not via the whole repo. A vendor
  Dockerfile that actually lives inside a package under `src/` is brought in
  via a symlink placed at `config/docker/Dockerfile.<key>` — see
  [the section above](#configdockerdockerfilekey--optional-extra-vendor-layer).

This discovery (`scripts/lib/common.sh`'s `isaac_infra::discover_image_keys`)
runs on every `run_dev.sh`/`launch.sh` invocation and produces both
`scripts/.build_image_layers.yaml` and the generated CLI config —
**both are now generated, gitignored artifacts**, never hand-edited.
`image_key_order` is always written as a single dotted entry (the isaac-ros
CLI only reads the *first* list entry and splits it by `.`, silently
ignoring anything beyond it), e.g. for a project with one vendor layer
(`zed`):

```
isaac_ros.orx.zed.project
```

A project with no optional vendor layer gets exactly what earlier versions of
this template hand-maintained: `isaac_ros.orx.project`. Adding a layer is
just dropping the right Dockerfile (or symlink) in `config/docker/` and
re-running — no edits under `scripts/` are ever needed.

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
| `config/config.yaml` | ROS node params, if your packages use it |
| `config/docker/Dockerfile.<key>` (optional) | a vendor/extra layer, e.g. ZED SDK support (or a symlink to a Dockerfile shipped inside a submodule under `src/`) |

Nothing under `scripts/` needs to change — that's the point of the split, and it holds
even for the optional row above: it's auto-discovered, not wired in by hand.
The root wrappers (`run_dev_orx.sh`, `launch_orx.sh`, `build_package_orx.sh`) are fully
generic and require no changes either.

---

## Template versioning

Every project forked from this template carries a single version marker,
`scripts/TEMPLATE_VERSION` (plain text, one line, e.g. `0.1.0`) — the one
hand-edited file under `scripts/` (see `scripts/NOEDIT.md`). It answers "which
template version is this project on?" at a glance:

```bash
cat scripts/TEMPLATE_VERSION
```

### Syncing a project with the template

Add the template repo as a second remote and merge its history in:

```bash
git remote add template <TEMPLATE_REPOSITORY_URL>
git fetch template
git merge template/template/main --allow-unrelated-histories
```

Because everything under `scripts/` is identical across every project using
this template (nothing there is ever hand-edited downstream), this merge
should resolve `scripts/` cleanly and bring in whatever `TEMPLATE_VERSION`
the template was at — no separate manual bump needed on the project side.
Conflicts are expected only under `config/` and `src/`, where a project
legitimately diverges from the template's placeholder defaults; resolve
those by keeping the project's own version unless the merge is specifically
about picking up a template-side config convention change.

### Bumping `TEMPLATE_VERSION` (template maintainers only)

Bump it in the same commit as the mechanism change it describes, using
semver:

- **MAJOR** — a breaking change to the `scripts/`↔`config/` contract (e.g. a
  new required `config/project.env` variable, a renamed file `scripts/`
  expects to find) that requires an already-forked project to take action
  after merging.
- **MINOR** — a new optional capability, backward compatible (e.g. the
  vendor/package Docker layer auto-discovery added in `0.1.0` — projects
  that don't use it are unaffected).
- **PATCH** — bug fixes or doc-only changes with no behavioural change for
  projects already working correctly.

No changelog is kept — git history on the template repo's `main` branch is
the source of truth for *why* a version changed; `TEMPLATE_VERSION` only
records *that* it changed and by how much, so a project knows at a glance
whether it's behind and how disruptive catching up is likely to be.

### Future: automatic version checks

Not implemented yet, but the marker is designed for it: a downstream
project's CI can run `git fetch template && git show
template/main:scripts/TEMPLATE_VERSION` and compare the result against the
local file (e.g. with `sort -V`) to warn when the project has drifted behind
the template, without needing a full merge.

---

## Quick reference

| Task | Command |
|------|---------|
| Check the template is still consistent | `./scripts/doctor.sh` |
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
