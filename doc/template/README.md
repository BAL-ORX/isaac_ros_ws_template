# Isaac ROS workspace template

A containerised ROS 2 Lyrical workspace built on NVIDIA's
[Isaac ROS](https://nvidia-isaac-ros.github.io/) 5.1 images. Put your ROS packages
in `src/` and describe your project in `config/`. Three scripts then give you a
GPU-enabled dev container, a one-command launch and a standalone deploy image.

`doc/template/` belongs to the template. Projects receive updates to it by
merging the template and never edit it themselves. Put your project's own
documentation in `doc/` or in the root `README.md`.

## Documentation

| File | Read it when |
| --- | --- |
| [`README.md`](README.md) | You use the workspace. Start here. |
| [`ORX_PACKAGE_REGISTRY.md`](ORX_PACKAGE_REGISTRY.md) | You release a ROS package as a `.deb` so that other projects can depend on it. |
| [`ISAAC_ROS_SETUP.doclang.md`](ISAAC_ROS_SETUP.doclang.md) | You change the template itself, or debug how it drives the `isaac-ros` CLI. Written for maintainers and AI agents. |

Shorter notes sit next to the files they describe:
[`config/README.md`](../../config/README.md) covers the files you edit,
[`scripts/NOEDIT.md`](../../scripts/NOEDIT.md) the ones you don't,
[`scripts/ci/README.md`](../../scripts/ci/README.md) covers the CI pipelines,
and the `README.md` in each `entrypoint_additions/` covers container startup
scripts.

## How it works

The Docker image holds every dependency. It is slow to build and rarely
changes. Your code stays on the host: the repository root is bind-mounted at
`/workspaces/isaac_ros-dev` in the container, so edits on either side are
visible on the other immediately.

| Term | Meaning here |
| --- | --- |
| `colcon` | The ROS 2 build tool. Builds `src/` into `build/` and `install/`. |
| `rosdep` | Maps the dependencies in each `package.xml` to apt packages. Runs during the image build, never during `colcon build`. |
| CycloneDDS | The ROS 2 middleware that carries messages between nodes and machines. |
| `isaac-ros` CLI | NVIDIA's tool for building the layered image and starting the container. The scripts here drive it; you never call it directly. |
| `config/` | Everything project-specific. Yours to edit. |
| `scripts/` | The mechanism, identical in every project. Never edited by hand. |

## Prerequisites

- An NVIDIA GPU host (x86-64 or Jetson) with Docker and the NVIDIA Container
  Toolkit.
- The `isaac-ros` CLI, version 2.7.0 (Isaac ROS 5.1) or newer, and a `docker login nvcr.io`.
  Both are covered in
  [NVIDIA's getting started guide](https://nvidia-isaac-ros.github.io/getting_started).

Check the host with:

```bash
./scripts/doctor.sh --env
```

## Starting a new project

1. Fork the template and add your ROS packages under `src/`, directly or as git
   submodules.
2. In `config/project.env`, set `PROJECT_NAME`, `REGISTRY`, `LAUNCH_PKG` and
   `LAUNCH_FILE`.
3. Add any apt packages that your `package.xml` files don't declare to
   `config/docker/Dockerfile.project` (see [Dependencies](#dependencies)).
4. Run `./run_dev_orx.sh`. The first run pulls `<REGISTRY>/<PROJECT_NAME>:dev`,
   or builds it if nothing has been pushed yet. A build takes a while.
5. Run `./scripts/doctor.sh` to confirm that the project is consistent.

## Daily workflow

```bash
./run_dev_orx.sh                        # host: start the dev container and open a shell
./build_package_orx.sh                  # container: colcon build of src/
source install/setup.bash               # container: only needed in the shell that built
ros2 launch <LAUNCH_PKG> <LAUNCH_FILE>  # container
```

Run `./run_dev_orx.sh` again in another terminal to open a second shell in the
same container. New shells source `install/setup.bash` automatically.

To build if needed and launch, all from the host:

```bash
./launch_orx.sh                            # default launch file from config/project.env
./launch_orx.sh other.launch.py [args...]  # another launch file in LAUNCH_PKG
```

### What needs a rebuild

| You changed | Run |
| --- | --- |
| Python code or a launch file | nothing: `colcon` uses `--symlink-install` |
| C++ code | `./build_package_orx.sh` |
| A dependency in a `package.xml`, a Dockerfile in `config/docker/`, or an entrypoint addition | `./run_dev_orx.sh --rebuild` |

After a rebuild, push the image so that teammates can pull it instead of
building it themselves:

```bash
docker push <REGISTRY>/<PROJECT_NAME>:dev
```

To make sure the image exists locally without starting a container, e.g. to
prepare a machine before a demo, add `--build-only`:

```bash
./run_dev_orx.sh --build-only             # pull or build if missing, then stop
./run_dev_orx.sh --rebuild --build-only   # force a rebuild, then stop
```

## Configuration

Every project-specific setting lives in `config/`. If a change seems to
require editing `scripts/`, it almost certainly belongs in `config/` instead.

| File | What it holds |
| --- | --- |
| `config/project.env` | Project identity: `PROJECT_NAME`, `REGISTRY`, `LAUNCH_PKG`, `LAUNCH_FILE` and `DEPLOY_TAG`. |
| `config/docker/Dockerfile.project` | apt or pip packages that no `package.xml` declares. |
| `config/docker/Dockerfile.<key>` | Optional extra image layers, e.g. a camera SDK. See [Extra image layers](#extra-image-layers). |
| `config/cyclone_profile.xml` | DDS network settings. See [Networking](#networking). |
| `config/rosdep.yaml` | rosdep rules for keys no other source maps. See [Dependencies](#dependencies). |
| `config/dockerargs` | Extra `docker run` flags for the dev container, one per line. |
| `config/config.yaml` | Defaults for your code: launch arguments, ROS parameters and non-ROS settings. Also baked into the deploy image. The comment at the top of the file describes its sections and their priority. |
| `config/entrypoint_additions/` | Scripts that run at container start. See [its README](../../config/entrypoint_additions/README.md). |
| `.gitlab-ci.yml` | CI variables, and which pipelines run. It sits at the repository root because that is where GitLab looks for it. See [Continuous integration](#continuous-integration). |

### Dependencies

Declare ROS dependencies in each package's `package.xml`. The image build
installs them with `rosdep`, including internal BAL-ORX packages from the
[ORX package registry](ORX_PACKAGE_REGISTRY.md). apt Recommends are not
installed.

If `rosdep` has no rule for a key but apt has the package, which happens with
packages rosdistro does not index for this distro, map it in
`config/rosdep.yaml`:

```yaml
zstd_image_transport:
  ubuntu:
    noble: [ros-lyrical-zstd-image-transport]
```

Add to `config/docker/Dockerfile.project` only what has no apt package for
`rosdep` to install:

```dockerfile
ARG BASE_IMAGE
FROM ${BASE_IMAGE}

RUN apt-get update && apt-get install -y --no-install-recommends \
    ros-lyrical-my-dep \
    && rm -rf /var/lib/apt/lists/*
```

Don't run `rosdep install` in this file; `./scripts/doctor.sh` flags it. Its
build context is `config/docker/`, so to run an install script, put the script
next to the Dockerfile and `COPY` it from there.

### Extra image layers

The image is built in layers, each on top of the previous one:

| Layer | Dockerfile | Contents |
| --- | --- | --- |
| `isaac_ros` | shipped with the `isaac-ros` CLI | CUDA, ROS 2 Lyrical, Isaac ROS |
| `orx` | `scripts/docker/Dockerfile.orx` | CycloneDDS, BAL-ORX package sources, `rosdep install` for every `src/**/package.xml`, entrypoint additions |
| *vendor* (optional) | `config/docker/Dockerfile.<key>` | heavy project-specific installs, e.g. a ZED SDK |
| `project` | `config/docker/Dockerfile.project` | your extra apt packages |

To add a vendor layer, create `config/docker/Dockerfile.<key>` and rebuild.
Vendor layers build in alphabetical order between `orx` and `project`. Like
`project`, their build context is `config/docker/`, so put any helper files
next to the Dockerfile.

A layer is rebuilt whenever one below it changes. Put slow installs, such as a
camera SDK, in a vendor layer: editing `Dockerfile.project` then leaves them
cached.

The scripts never pick up Dockerfiles inside `src/` on their own, because
submodules often ship unrelated ones. To use one from a package, symlink it in,
and copy (not symlink) any files it `COPY`s next to it:

```bash
ln -s ../../src/<pkg>/docker/Dockerfile.<key> config/docker/Dockerfile.<key>
```

## Networking

ROS 2 nodes find each other over CycloneDDS, configured in
`config/cyclone_profile.xml`. By default it picks a network interface
automatically. On a host with several interfaces, pin the one that faces the
robot or the other machines (`ip link` lists them):

```xml
<NetworkInterface name="eth0" multicast="true" />
```

Every container uses `ROS_DOMAIN_ID=1` unless told otherwise, so containers on
the same network see each other's topics. To isolate a project, set a different
ID in `config/dockerargs`.

To share one DDS profile across several projects, point `CYCLONEDDS_PROFILE` at
it on the host. The file is mounted read-only and replaces
`config/cyclone_profile.xml`:

```bash
CYCLONEDDS_PROFILE=/shared/robot_dds.xml ./run_dev_orx.sh
```

## Deploying

The deploy image contains a full build of `src/` and runs your launch file on
start. A robot only needs Docker and the image, not a checkout of the
repository.

```bash
./scripts/deploy.sh build   # host: needs the :dev image, so run ./run_dev_orx.sh once first
./scripts/deploy.sh push    # build, then push to <REGISTRY>
```

`push` adds this machine's platform to the tag and keeps the other one, so a
workstation and a Jetson can each push, and each pulls its own image back.

Run it on any machine:

```bash
docker run -it --rm --gpus all --network host --privileged --volume /run/udev:/run/udev:ro \
    <REGISTRY>/<PROJECT_NAME>:<DEPLOY_TAG>
```

These flags can't be baked into an image. `--gpus all` gives the GPU.
`--network host` lets DDS discovery reach the host's network, just as the dev
container does. `--privileged` and the udev mount give access to devices. Every other setting
has a baked-in default that `docker run` can override:

| To change | Add |
| --- | --- |
| Launch file | `-e LAUNCH_FILE=other.launch.py` |
| ROS domain | `-e ROS_DOMAIN_ID=5` |
| DDS profile | `-v /host/dds.xml:/workspaces/isaac_ros-dev/config/cyclone_profile.xml:ro` |

## Continuous integration

`scripts/ci/` holds GitLab pipeline templates, and the root `.gitlab-ci.yml`
chooses which of them run. Only `doctor` is switched on by default.

| Pipeline | What it does |
| --- | --- |
| `doctor` | Runs `./scripts/doctor.sh`. On by default. |
| `lint` | Runs `shellcheck` over the shell scripts and `yamllint` over the YAML. |
| `colcon` | Runs `colcon build`, then `colcon test`, which also runs `ament_lint`. |
| `image-dev` | Builds and pushes the `:dev` image when its inputs change, or on a schedule. Needs a shell runner with Docker and the `isaac-ros` CLI. |
| `image-deploy` | Builds the `:deploy` image once the tests pass, and pushes it on a tag. Needs a shell runner with Docker. |
| `package` | Builds `.deb`s on a git tag and publishes them to the [ORX package registry](ORX_PACKAGE_REGISTRY.md). |

To switch a pipeline on:

1. In `.gitlab-ci.yml`, set `ORX_DOCKER_TAG` and `ORX_SHELL_TAG` to tags that
   your GitLab runners advertise. A job tagged for a runner that doesn't exist
   stays queued instead of failing.
2. Set `ORX_DEV_IMAGE` to `<REGISTRY>/<PROJECT_NAME>:dev`, matching
   `config/project.env`. `./scripts/doctor.sh` fails if the two disagree.
3. Uncomment the pipeline's `include` line:

   ```yaml
   include:
     - local: scripts/ci/doctor.gitlab-ci.yml
     - local: scripts/ci/lint.gitlab-ci.yml      # switched on
     # - local: scripts/ci/colcon.gitlab-ci.yml
   ```

Everything builds and tests on amd64. To also cover arm64 (Jetson), set
`ORX_ARM64: "true"` in `.gitlab-ci.yml` once all of your dependencies exist for
arm64. arm64 then runs after amd64 has passed, and a badge shows whether it
still passes on the default branch.

[`scripts/ci/README.md`](../../scripts/ci/README.md) lists every variable,
runner requirement and badge. Your own jobs go in `.gitlab-ci.yml`, or in
files of your own, e.g. under `.gitlab/ci/`, that it includes.

## Troubleshooting

| Symptom | What to do |
| --- | --- |
| `ERROR: the image build for '<PROJECT_NAME>' failed` | Read the build log above the message. No container starts, so you never land in a stale image. |
| The build log shows `nvcr.io ... not found`, `NAME_INVALID`, or a buildx warning about `/etc/isaac-ros-cli` | Ignore it. This is harmless noise from the CLI, and the build continues. |
| `failed to increase socket receive buffer size` | Raise the host limit: `sudo sysctl -w net.core.rmem_max=10485760 net.core.rmem_default=10485760`. To make it permanent, add both settings to `/etc/sysctl.d/99-cyclonedds.conf`. |
| Nodes on another machine are invisible | Check the interface in `config/cyclone_profile.xml` and `ROS_DOMAIN_ID` on both sides. `./scripts/doctor.sh --env` checks the interface. |
| `WARNING: the workspace is on template X, but this image was built from Y` | Rebuild the image with `./run_dev_orx.sh --rebuild` on the host. This happens after merging a template update. |
| Unsure which project a container shell belongs to | Look at the login banner or prompt, or run `echo $PROJECT_NAME $TEMPLATE_VERSION`. |
| Unsure what an image was built from | On the host, run `docker inspect -f '{{json .Config.Labels}}' <image>`. It shows the project, the commit, the template version and the build time. |
| Anything else | `./scripts/doctor.sh` checks the whole setup and names what is wrong. |

## Keeping up with the template

`scripts/TEMPLATE_VERSION` records which template version a project is on. In
the container, `$TEMPLATE_VERSION` shows the same value. To merge in template
updates:

```bash
git remote add template <TEMPLATE_REPOSITORY_URL>   # once
git fetch template
git merge template/template/main
```

The ref is doubled because the remote is called `template` and its release
branch is `template/main`. A project that was copied rather than forked needs
`--allow-unrelated-histories` on its first merge.

`scripts/` and `doc/template/` merge cleanly because projects never edit them.
Expect conflicts only in `config/`, `.gitlab-ci.yml` and the root `README.md`.
Keep your project's version unless the merge deliberately changes a config
convention.

To see whether a project has fallen behind, or has drifted from the template,
without merging:

```bash
git show template/template/main:scripts/TEMPLATE_VERSION
git diff template/template/main -- scripts/
```

### For template maintainers

Bump `scripts/TEMPLATE_VERSION` in the same commit as the change it describes.
There is no changelog: the git history of `template/main` explains *why*.

- **MAJOR**: forks must take action after merging, e.g. a new required
  `config/project.env` variable.
- **MINOR**: a new optional capability that is backward compatible.
- **PATCH**: fixes and documentation changes.

Run `./scripts/doctor.sh` after every change to `scripts/`. The
[doclang spec](ISAAC_ROS_SETUP.doclang.md) explains each design decision.

## Command reference

| Task | Command | Where |
| --- | --- | --- |
| Start or attach to the dev container | `./run_dev_orx.sh` | host |
| Rebuild the image, then start | `./run_dev_orx.sh --rebuild` | host |
| Make sure the image exists, without starting | `./run_dev_orx.sh [--rebuild] --build-only` | host |
| Build the ROS packages | `./build_package_orx.sh` | container |
| Build if needed, then launch | `./launch_orx.sh [FILE [args...]]` | host |
| Use an external DDS profile | `CYCLONEDDS_PROFILE=/path/dds.xml ./run_dev_orx.sh` | host |
| Push the dev image | `docker push <REGISTRY>/<PROJECT_NAME>:dev` | host |
| Build or push the deploy image | `./scripts/deploy.sh build` or `push` | host |
| Check the setup | `./scripts/doctor.sh [--env]` | either |
| Release a package as a `.deb` | `./scripts/package_registry.sh` | see [registry doc](ORX_PACKAGE_REGISTRY.md) |
| Switch on a CI pipeline | uncomment its `include` in `.gitlab-ci.yml` | either |
