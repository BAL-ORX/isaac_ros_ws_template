---
doclang: "1.0"
id: isaac-ros-dev-environment
title: Isaac ROS Development Environment — Specification
purpose: >
  Enable an AI agent or template maintainer to understand, operate, and modify
  this Isaac ROS containerised development environment for any ROS 2 package.
audience: AI agents and template maintainers
scope: >
  How the mechanism works and why, including every isaac-ros CLI workaround;
  what each script does step by step; how to wire up a new project; and the
  constraints that scripts/doctor.sh enforces.
---

> **Audience:** maintainers and AI agents. If you only use the workspace, the
> [README](README.md) has what you need. This document is the specification
> behind it, and `scripts/doctor.sh` enforces its @constraints table.


# @context

## What this environment is

A Docker-based ROS 2 Lyrical development environment built on the **Isaac ROS
CLI** (`isaac-ros activate`), with CUDA and project dependencies pre-installed
in the image. The **workspace root on the host is bind-mounted** at
`/workspaces/isaac_ros-dev`, so every edit on the host is instantly visible in
the container without rebuilding the image.

## Mental model

```text
config/         — VISIBLE. Everything that differs between projects.
.gitlab-ci.yml  — VISIBLE. The one project file outside config/; GitLab only looks at the root.
scripts/        — HIDDEN. Generic mechanism, identical in every project, never hand-edited.
                  Includes the opt-in CI pipeline templates in scripts/ci/.
doc/template/   — Template documentation, identical in every project.
```

`scripts/` sits at this exact path because the isaac-ros CLI hardcodes it (see
"`ISAAC_ROS_WS` overloading"); the template hosts its own mechanism there too.

```text
Host filesystem  ←→  bind-mount  ←→  Container (/workspaces/isaac_ros-dev)
      ↑
  Docker image (read-only at runtime)
      = Isaac ROS base image
      + scripts/docker/Dockerfile.orx       (generic infra, fixed)
      + optional vendor layers              (config/docker/Dockerfile.<key>)
      + config/docker/Dockerfile.project    (this project's extra packages)
```

The image (slow to build, rarely changes) is kept apart from the workspace
(fast to edit, changes constantly). Within the image, the generic `orx` layer
is kept apart from the project layers, which is what lets every CLI config
file be generated instead of maintained by hand per project.


# @vocabulary

| Term | Definition |
|------|-----------|
| `WORKSPACE` | Absolute path of the repository root on the host. |
| `IMAGE_KEY` | Short string naming a Docker layer; matches the suffix of `Dockerfile.<IMAGE_KEY>`. `orx` (`scripts/docker/Dockerfile.orx`) and `project` (`config/docker/Dockerfile.project`) are always present; further keys are auto-discovered (see "Layer discovery"). |
| `PROJECT_NAME` | Name of the project's registry image and container, e.g. `my_robot_driver`. Baked into the image (see "Baked identity"). |
| `TEMPLATE_VERSION` | Semver string in `scripts/TEMPLATE_VERSION`. Baked into the image like `PROJECT_NAME`. |
| `REGISTRY` | Container registry prefix, e.g. `registry.example.com/my-org`. |
| `LAUNCH_PKG` | ROS 2 package containing the default launch file. |
| `LAUNCH_FILE` | Default `.launch.py` file inside `LAUNCH_PKG`. |
| `DEPLOY_TAG` | Tag of the standalone deploy image: `${REGISTRY}/${PROJECT_NAME}:${DEPLOY_TAG}`. |
| `CONTAINER_NAME` | Dev container name, unique per project on a host. Always `${PROJECT_NAME}_dev_container`, never hand-set. |
| `NIC` | Host network interface name (e.g. `eth0`, `enp10s0`). Find with `ip link`. |
| `CACHED` | `cached_isaac_run_dev_image_local:latest`, the machine-global tag that `isaac-ros activate --use-cached-build-image` starts from. Written as late as possible, just before activate, to shrink the race window between projects. |
| `CACHED_LOCAL` | Project-specific tag `cached_isaac_run_dev_image_local_${PROJECT_NAME}:latest`. Used for all image resolution and consistency checks; copied to `CACHED` only at the last moment. |
| `DEV_IMAGE` | Registry image `${REGISTRY}/${PROJECT_NAME}:dev`. A multi-arch tag (see "Multi-arch tags"). |
| `DEPLOY_IMAGE` | Registry image `${REGISTRY}/${PROJECT_NAME}:${DEPLOY_TAG}`. Runnable with no repository present. A multi-arch tag, like `DEV_IMAGE`. |
| `IMAGE_KEY_ORDER` / `IMAGE_CONTEXT_OVERRIDES` | Bash globals set by `isaac_infra::discover_image_keys` in `scripts/lib/common.sh`: the ordered layer keys and their `context_overrides`. Computed from what is on disk on every invocation. |
| `CYCLONEDDS_PROFILE` | Optional host environment variable: absolute path to an external CycloneDDS XML file to mount into the container. |
| entrypoint addition | A `NN-name.sh` script in `scripts/entrypoint_additions/` (`00`-`49`) or `config/entrypoint_additions/` (`50`-`99`), run at container start. See "Entrypoint additions". |


# @architecture

## File layout

```text
WORKSPACE/
├── run_dev_orx.sh              — wrapper → scripts/run_dev.sh
├── launch_orx.sh               — wrapper → scripts/launch.sh
├── build_package_orx.sh        — wrapper → scripts/build_package.sh
├── .dockerignore               — excludes build/ install/ log/ .git/ (C7)
├── .gitlab-ci.yml              — VISIBLE, project-specific: CI variables and which
│                                 pipelines are switched on (see "CI/CD pipelines")
├── .shellcheckrc, .yamllint    — lint rules, shared by CI and local runs
│
├── config/                     — VISIBLE, project-specific
│   ├── project.env             — PROJECT_NAME, REGISTRY, LAUNCH_PKG, LAUNCH_FILE, DEPLOY_TAG
│   ├── cyclone_profile.xml     — CycloneDDS network config
│   ├── rosdep.yaml             — project rosdep rules for keys no other source maps
│   ├── config.yaml             — default launch args, ROS params, non-ROS settings
│   ├── dockerargs              — extra `docker run` flags for the dev container
│   ├── entrypoint_additions/   — project container-startup scripts (NN 50-99)
│   └── docker/
│       ├── Dockerfile.project  — project apt/pip packages only
│       └── Dockerfile.<key>    — OPTIONAL vendor layers, auto-discovered; may be a
│                                 symlink into src/<pkg>/ (see "Layer discovery")
│
├── src/                        — ROS packages; never searched for Dockerfiles
├── doc/template/               — template documentation, including this file
│
└── scripts/                    — HIDDEN, fixed mechanism (see scripts/NOEDIT.md)
    ├── run_dev.sh, launch.sh, build_package.sh
    │                           — real bodies of the three root wrappers
    ├── deploy.sh               — build/push the standalone deploy image
    ├── doctor.sh               — executable form of @validation
    ├── package_registry.sh     — release/build/publish .debs; standalone, see
    │                             ORX_PACKAGE_REGISTRY.md
    ├── lib/common.sh           — shared helpers, including every CLI workaround
    ├── lib/registry.sh         — helpers for package_registry.sh
    ├── TEMPLATE_VERSION        — semver, bumped only in the template repo (C19)
    ├── NOEDIT.md
    ├── entrypoint_additions/   — template container-startup scripts (NN 00-49)
    ├── docker/
    │   ├── Dockerfile.orx      — generic infra layer
    │   ├── Dockerfile.deploy   — standalone deploy image, plain `docker build`
    │   └── rosdep.yaml         — template rosdep rules, e.g. nvv4l2
    ├── ci/                     — opt-in GitLab pipeline templates
    │   ├── README.md           — variables, runners, the opt-in contract, badges
    │   ├── badge.sh            — writes the template-version and arm64 badges
    │   ├── doctor.gitlab-ci.yml       — scripts/doctor.sh (on by default)
    │   ├── lint.gitlab-ci.yml         — shellcheck + yamllint
    │   ├── colcon.gitlab-ci.yml       — colcon build + colcon test (incl. ament_lint)
    │   ├── image-dev.gitlab-ci.yml    — build/push :dev when its inputs change
    │   ├── image-deploy.gitlab-ci.yml — build/push :deploy after the tests
    │   └── package.gitlab-ci.yml      — build/publish .debs to the ORX registry
    │
    │   Created by lib/common.sh and gitignored:
    ├── .isaac_ros_common-config     — Dockerfile search dirs, a literal list (C13, C18)
    ├── .build_image_layers.yaml     — image_key_order, context_overrides (C13)
    ├── .isaac-home/                 — isolated $HOME for activate (C20)
    │   └── .config/isaac-ros-cli/config.yaml
    │                                — the CLI's USER-scope config: container name,
    │                                  additional_image_keys
    └── src -> ../src                — transient, exists only during the build pass (C10d)
```

## Baked identity

`scripts/docker/Dockerfile.orx` bakes `PROJECT_NAME` (from
`config/project.env`) and `TEMPLATE_VERSION` (from `scripts/TEMPLATE_VERSION`)
into the image, exported from `/etc/bash.bashrc`.
`scripts/entrypoint_additions/02-orx.user.sh` prints both in a login banner and
puts `PROJECT_NAME` in the prompt, so a shell shows which project's container
it belongs to. The banner also compares the baked `TEMPLATE_VERSION` with the
bind-mounted `scripts/TEMPLATE_VERSION` and warns if they differ: a template
merge updates the workspace but not an image that is already built. The deploy
image has no `scripts/` and skips the comparison.

Both images also carry [OCI annotations](https://github.com/opencontainers/image-spec/blob/main/annotations.md)
as labels, which the registry and `docker inspect` show without starting a
container:

| Label | Value |
|-------|-------|
| `org.opencontainers.image.title` | `PROJECT_NAME` |
| `org.opencontainers.image.ref.name` | `PROJECT_NAME`, replacing the base image's `ubuntu` |
| `org.opencontainers.image.version` | `git describe --tags` over the project's semver tags (`1.2.0`, `v1.2.0`; not `template/*`): `1.2.0` on the tagged commit, `1.2.0-4-gabc1234` after it, empty without one. Always set, replacing the base image's `24.04`. A shallow CI clone may not reach the tag. |
| `org.opencontainers.image.created` | Build time, RFC 3339, UTC |
| `org.opencontainers.image.source` | `$CI_PROJECT_URL`, or the `origin` remote as an https URL |
| `org.opencontainers.image.revision` | The workspace's `HEAD` commit |
| `ch.uzh.bal-orx.template.version` | `scripts/TEMPLATE_VERSION`; OCI defines no key for it |

`isaac_infra::oci_label_args` produces them. `deploy.sh` passes them to its
`docker build`. The dev image cannot get them from `Dockerfile.orx`, because
`isaac-ros activate` passes no custom build args, so `run_dev.sh` stamps them
on after the build with `isaac_infra::label_image`: a `FROM`-only build that
changes the image config and adds no layer.

## The ORX package registry

`Dockerfile.orx` wires the image to the BAL-ORX registry, so that a
`package.xml` can `<depend>` on an internal ORX package and the
`rosdep install` in the same layer resolves it. It adds
`rosdep-index/main/bal-orx-${ROS_DISTRO}.yaml` as a rosdep source, and
`config/rosdep.yaml` and `scripts/docker/rosdep.yaml` (as
`05-orx-project.list` and `06-orx-template.list`, after the base image's
`00-nvidia-isaac.list`) for keys no other source maps. apt Recommends are off
for this and every later layer. It also curls
the build platform's `${ROS_DISTRO}-noble-<arch>/main` flat apt repository into `/opt/orx-repo`,
because apt cannot parse the registry's `Last-Modified: 0` redirect header.
The mirror shares the `rosdep install` layer, keyed on `src/**/package.xml`.

Publishing is a separate, standalone concern handled by
`scripts/package_registry.sh`, which the image build never invokes. Both sides
are documented in [ORX_PACKAGE_REGISTRY.md](ORX_PACKAGE_REGISTRY.md).

## Entrypoint additions

At container start, the base image's
`/usr/local/bin/scripts/workspace-entrypoint.sh` (not part of this repository)
loops over `/usr/local/bin/scripts/entrypoint_additions/*.sh`. Files whose name
contains `.user.` run via `gosu ${USERNAME}` as the non-root user; everything
else is `source`d as root. `Dockerfile.orx` `COPY`s two directories into that
location, mirroring the `scripts/`/`config/` split:

| Directory | Owner | Prefixes | Ships with |
|---|---|---|---|
| `scripts/entrypoint_additions/` | template | `00`-`49` | `01-orx.sh` (re-asserts `ROS_DOMAIN_ID`, raises the DDS socket buffer, fixes home ownership), `02-orx.user.sh` (banner with template-version check, prompt, ROS sourcing in `~/.bashrc`) |
| `config/entrypoint_additions/` | project | `50`-`99` | `50-example.sh`, a placeholder |

The merged directory does not record which source a file came from, so
determinism comes from naming alone:

- every file matches `NN-name.sh` (C21);
- the prefix ranges put every template script before every project script
  (C22);
- no basename appears in both directories, because the second `COPY` would
  silently overwrite the first (C23).

`isaac_infra::check_entrypoint_additions` enforces all three before every
build. It is called identically from `scripts/run_dev.sh` and
`scripts/launch.sh`, next to `isaac_infra::discover_image_keys`.

**Scope:** additions run in both the dev container and the deploy image. The
dev container reaches them through the
`--entrypoint /usr/local/bin/scripts/workspace-entrypoint.sh` that
`isaac-ros activate` passes (see `/usr/lib/isaac-ros-cli/run_dev.py`). The
deploy image is built `FROM` `:dev` and names the same script as its
`ENTRYPOINT`. An addition must therefore be safe to run headless and
unprivileged.

## Two separate CLI config systems

The Isaac ROS CLI has two loaders that read different files for different
purposes. Both files are generated here (see "Generated config files").

| File | Loader | Purpose | Key field |
|------|--------|---------|-----------|
| `scripts/.isaac-home/.config/isaac-ros-cli/config.yaml` | `config/loader.py` (USER scope, resolved from `$HOME`) | Runtime: container name, and which keys to include in the image name | `additional_image_keys` |
| `scripts/.build_image_layers.yaml` | `build_image_layers.py` | Build time: layer build sequence | `image_key_order` (a single dotted entry) |

The CLI config lives in the USER scope rather than the WORKSPACE scope
(`$ISAAC_ROS_WS/.isaac-ros-cli/config.yaml`), so that it resolves identically
in both activate passes (see "`ISAAC_ROS_WS` overloading"). From CLI 2.4.0 the
file is validated by pydantic with `extra=forbid`
(`isaac_ros_cli/config/validator.py`), so an unknown or misspelled key is a
hard error.

**Verified CLI behaviour** (`/usr/lib/isaac-ros-cli/build_image_layers.py`):
`Config.load()` parses `image_key_order` as
`[str(key).split('.') for key in x][0]`. It takes **only the first list entry**
and splits it on `.`, silently ignoring any further entries. N layers must
therefore be one dotted entry, e.g. `isaac_ros.orx.zed.project`.
`resolve_dockerfiles()` then matches progressively shorter dotted suffixes
against `Dockerfile.<suffix>` in the search dirs, so each key still resolves
to its own Dockerfile. For each suffix, the first search dir that has the file
wins.

**Invariant:** every key in `additional_image_keys` appears, in the same
relative order, in the single `image_key_order` entry, and vice versa. Both are
computed by the same discovery pass, never listed by hand (C5).

## Layer discovery

Simple projects need only the two fixed layers, `orx` and `project`. Complex
projects can add **vendor layers**, e.g. a ZED SDK that installs
architecture-dependent packages through helper scripts. Editing the generated
config per project would break the "`scripts/` is immutable" rule, so
`isaac_infra::discover_image_keys` discovers vendor layers from what is on
disk. It runs once per `run_dev.sh`/`launch.sh` invocation, before the render
functions.

| Layer kind | Discovered from | Sort order | `context_overrides` |
|---|---|---|---|
| `isaac_ros` | always present | first, fixed | `..`, i.e. `/etc/isaac-ros-cli`, the context the CLI's own `Dockerfile.isaac_ros` expects |
| `orx` | always present | second, fixed | `../..`, i.e. the workspace root |
| vendor | `config/docker/Dockerfile.<key>`, any key except `project` | alphabetical, before `project` | none, so the context is `config/docker/` and helper files live next to the Dockerfile |
| `project` | always present | last | none, so the context is `config/docker/` |

Example with one vendor layer: `isaac_ros.orx.zed.project`.

Of these layers, only `orx` sees the workspace root. The project and vendor
layers can `COPY` helper files from `config/docker/` but never reach `src/`,
which keeps the source out of the dev image, where it is bind-mounted instead
(C8). A layer is rebuilt whenever one below it changes, so slow installs such
as a camera SDK belong in a vendor layer rather than in `Dockerfile.project`.

A Dockerfile shipped inside a package under `src/`, e.g. a submodule's own
Dockerfile, is brought in as an ordinary vendor layer through a symlink:

```bash
ln -s ../../src/<pkg>/docker/Dockerfile.<key> config/docker/Dockerfile.<key>
```

It sorts and builds like any other vendor layer, with `config/docker/` as its
context, so any files it `COPY`s must be copied there too: BuildKit does not
follow a symlink that leads out of the build context. Because `config/docker/`
is one flat directory, the filesystem itself prevents two layers from claiming
the same key.

The search dirs are ordered `scripts/docker/`, `config/docker/`,
`/etc/isaac-ros-cli/docker/` (C18). The CLI ships Dockerfiles of its own in the
last one, e.g. `Dockerfile.zed` and `Dockerfile.realsense`; a project's vendor
layer of the same key shadows them.

There is deliberately no `src/*/docker/` discovery. Vendored ROS packages often
ship unrelated `docker/` directories for their own workflows, and a glob cannot
tell those apart from intentional layers (see also C18).

## Generated config files

`scripts/.isaac-home/.config/isaac-ros-cli/config.yaml`,
`scripts/.build_image_layers.yaml` and `scripts/.isaac_ros_common-config` are
derived entirely from `PROJECT_NAME` and the discovered layer keys.
`isaac_infra::render_cli_config`, `isaac_infra::render_build_image_layers` and
`isaac_infra::render_common_config` regenerate them at the start of every
`run_dev.sh`/`launch.sh` invocation, from `config/project.env` and the
`IMAGE_KEY_ORDER`/`IMAGE_CONTEXT_OVERRIDES` globals. All three are gitignored.
Never treat them as a source of truth: read `PROJECT_NAME` from
`config/project.env`, and the layer composition from `config/docker/`.

## Docker args loading

`/usr/lib/isaac-ros-cli/run_dev.py` collects `docker run` flags from these
sources, in this order. Docker uses the **last** occurrence of any `-e KEY`.

```text
Position 1 — $DOCKER_ARGS_FILE                                (always read)
Position 2 — ~/.isaac_ros_dev-dockerargs                       (user-level, optional)
Position 3 — $ISAAC_ROS_WS/scripts/.isaac_ros_dev-dockerargs  OR
             /etc/isaac-ros-cli/.isaac_ros_dev-dockerargs      (fallback)
```

Position 3 is unreliable because the CLI's modules disagree about what
`ISAAC_ROS_WS` means (see "`ISAAC_ROS_WS` overloading"):

| Module | Expects `ISAAC_ROS_WS` to be | Constructs path |
|--------|------------------------------|-----------------|
| `run_dev.py` (dockerargs) | workspace root | `$ISAAC_ROS_WS/scripts/.isaac_ros_dev-dockerargs` |
| `isaac_ros_common_config_utils.py` (build config) | `scripts/` | `$ISAAC_ROS_WS/../scripts/.build_image_layers.yaml` |

In the build pass this yields a doubled `scripts/scripts/` path. In the launch
pass it yields `scripts/.isaac_ros_dev-dockerargs`, which this template does
not maintain (C11). Either way the CLI falls back to the `/etc` file, which
only mounts user home directories.

**Workaround:** `isaac_infra::build_docker_args_file` reads
`config/dockerargs` directly, strips comments and blank lines, and writes it
into the `$DOCKER_ARGS_FILE` temp file, which is always read:

```text
DOCKER_ARGS_FILE (position 1) contains:
  1. config/dockerargs, without comments and blank lines
  2. CycloneDDS lines, resolved from CYCLONEDDS_PROFILE or config/cyclone_profile.xml
  [launch.sh only: --detach first]
```

## `ISAAC_ROS_WS` overloading — the two-pass activate split

**Verified CLI behaviour** (read from isaac-ros-cli 2.4.0's sources and
re-executed offline against them; the files involved are unchanged in 2.7.0). `ISAAC_ROS_WS` is the only lever the CLI
offers, and it drives both the config lookups and the container's bind-mount
source. `ISAAC_DIR` is **not** a second lever: `commands/activate/docker.py`'s
`_get_isaac_ros_ws_from_environment()` prefers `$ISAAC_ROS_WS` and passes it to
`run_dev.py` as `--isaac-dir`, which in turn outranks `$ISAAC_DIR` in
`get_isaac_dir()`. Exporting `ISAAC_DIR` has no effect from 2.4.0 on.

| Consumer | Path or use it derives | Needs `ISAAC_ROS_WS` to be |
|----------|------------------------|----------------------------|
| `config/loader.py` | `$ISAAC_ROS_WS/.isaac-ros-cli/config.yaml` (WORKSPACE scope) | *n/a, sidestepped below* |
| `isaac_ros_common_config_utils.py` | `$ISAAC_ROS_WS/../scripts/.build_image_layers.yaml`, its **only** candidate | `scripts/` |
| `build_image_layers.py` | `$ISAAC_ROS_WS/../scripts/.isaac_ros_common-config` **or** `$ISAAC_ROS_WS/scripts/.isaac_ros_common-config` | either |
| `run_dev.py` (mount) | `-v $ISAAC_ROS_WS:/workspaces/isaac_ros-dev` | **workspace root** |

Getting the last row wrong is not subtle. With `scripts/` mounted, the
container sees neither `src/` nor `config/`: `colcon build --base-paths src/`
builds nothing, the baked-in
`CYCLONEDDS_URI=/workspaces/isaac_ros-dev/config/cyclone_profile.xml` dangles,
and `launch.sh`'s `${WS}/scripts/build_package.sh` resolves to a doubled
`scripts/scripts/`. Every other miss in the table is **silent**: a missed
`config.yaml` falls back to the stock `/usr/share/isaac-ros-cli/config.yaml`
(generic container name, no `orx`/`project` layers), and a missed
`.build_image_layers.yaml` falls back to
`/etc/isaac-ros-cli/.build_image_layers.yaml`.

Rows 2 and 4 are mutually exclusive, so the work is split into **two
`isaac-ros activate` invocations** with different `ISAAC_ROS_WS` values. Both
use only the CLI's public flags (C10a):

| Pass | Helper (`scripts/lib/common.sh`) | Entry point | `ISAAC_ROS_WS` |
|------|----------------------------------|-------------|----------------|
| build | `isaac_infra::activate_build` | `isaac-ros activate --build-only` | `WORKSPACE/scripts` |
| launch | `isaac_infra::activate_start` | `isaac-ros activate --start-only` | `WORKSPACE` |

`--build-only` and `--start-only` need CLI 2.4.0 or newer, and the Lyrical base
image needs 2.7.0, which `isaac_infra::require_cli_version` checks (C10c). They keep `activate` from
doubling as the launch, so every path through `scripts/run_dev.sh` ends in a
single `activate_start`.

Three facts make the launch pass safe even though `ISAAC_ROS_WS` no longer
points at `scripts/`:

- **`config.yaml` lives in the USER scope.** `isaac_infra::render_cli_config`
  writes it into this project's isolated `$HOME`
  (`scripts/.isaac-home/.config/isaac-ros-cli/config.yaml`), which
  `config/loader.py` resolves from `$HOME`. Container name and image keys
  therefore resolve identically in both passes. Precedence is
  `READ_ONLY < SYSTEM < USER < WORKSPACE`, and nothing writes the WORKSPACE
  scope, so USER always beats the stock defaults.
- **Missing `.build_image_layers.yaml` is harmless.** `run_dev.py` reads two
  things from it. `image_key_order` feeds `get_build_order()`, whose output is
  discarded because `--use-cached-build-image` replaces the computed image name
  with `CACHED`. `cache_from_registry_names` is `nvcr.io/nvidia/isaac/ros` in
  the stock file, identical to `CACHE_FROM_REGISTRY_NAMES`.
- **`.isaac_ros_common-config` is still found**, through the second candidate
  (`$ISAAC_ROS_WS/scripts/…`). This one matters: `resolve_target_image()` calls
  `get_image_name(..., include_hash=True)` **before** honouring
  `--use-cached-build-image`, and exits 1 if the layer Dockerfiles cannot be
  resolved. They resolve because `build_image_layers.py` anchors relative
  `docker_search_dirs` to that file's own directory, not to the process cwd
  and not to `--isaac-dir`. (`build_image_layers` runs in-process inside
  `run_dev.py`, so no particular cwd is needed.)

Both passes were executed offline against the extracted 2.4.0 modules. They
produce identical `env_list`, `docker_search_dirs`, Dockerfile resolution and
image hash.

**Two `--start-only`/`--build-only` hazards:**

- `--build-only` MUST NOT be combined with `--use-cached-build-image`:
  `ensure_image_available()` returns immediately, so the build silently
  no-ops and leaves `CACHED` stale (C10b).
- `--start-only` resolves the target image *before* attaching to a running
  container, so attaching also runs `check_docker_logins(..., fail_on_anon=True)`.
  A host without a working `nvcr.io` login cannot attach.
  `scripts/launch.sh` is unaffected because it runs its own `docker ps` check
  first.

## git-LFS false positive in the build pass — the `scripts/` mirror

**Verified** by reading `/usr/lib/isaac-ros-cli/run_dev.py`, by bisecting
git-lfs releases against a real repository, and by reproducing the failure end
to end. Symptom: `./run_dev_orx.sh` aborts during the build pass with

```text
LFS file src/atracsys/lib/aarch64/libSmartLogger64.a is missing.
Please run `git lfs pull` after installing git-lfs.
```

on a checkout whose LFS objects are fully present (`file` reports real ELF
binaries, and `git lfs ls-files` at the workspace root marks every entry `*`).
`git lfs pull` changes nothing, because nothing is missing.

**Two independent bugs must line up**, which is why it reproduces only on some
machines:

| # | Bug | Where |
|---|-----|-------|
| 1 | `git lfs ls-files` prints root-relative paths but computes each `*`/`-` marker with a bare `stat()` against the **process cwd**. Run from a subdirectory, every stat misses and every file is reported `-`. | git-lfs **≤ 3.4.x**; fixed in 3.5.0 |
| 2 | `check_lfs_files(isaac_dir)` runs `git lfs ls-files` with `cwd=isaac_dir`, then checks `os.path.exists(os.path.join(isaac_dir, path))`. The build pass sets `ISAAC_ROS_WS=WORKSPACE/scripts`, so the join yields `WORKSPACE/scripts/src/…`. | isaac-ros-cli 2.4.0 to 2.7.0 `run_dev.py` |

Bug 2's join sits behind an `if "-" in line.split()[1]` gate that only bug 1
opens. Together, the CLI exits 1 on an intact tree. A `git lfs status` entry
for the file also suppresses the check, so a repository with unpushed LFS
objects escapes it too, which adds to the machine-specific look.

| git-lfs | Marker from `scripts/` | Ships with |
|---------|------------------------|------------|
| 3.4.1 | `-` (wrong) | **Ubuntu 24.04 noble `universe`**, so stock Jetson/JetPack hosts |
| 3.5.1, 3.6.0, 3.6.1, 3.7.1 | `*` (correct) | packagecloud and upstream releases |

Upgrading git-lfs fixes it too, but the template must not depend on that: the
broken version is the distro default on the exact platform it targets.

**Workaround:** before the build pass, `isaac_infra::mirror_workspace_for_lfs_check`
symlinks each top-level workspace directory that holds LFS files into
`scripts/` (`scripts/src -> ../src`), so bug 2's join lands on the real file.
`isaac_infra::activate_build` calls `isaac_infra::unmirror_workspace_for_lfs_check`
as soon as the CLI returns, after capturing its exit status, so cleanup runs on
failure too. Deliberate properties of the helper:

- **Scoped to directories that hold LFS files**, derived from `git lfs ls-files`
  run at the workspace **root**, where the paths are correct on every git-lfs
  version. A blanket `WORKSPACE/*/` glob would also mirror `build/`, `install/`
  and `log/`, and those symlinks would show up as untracked: a `.gitignore`
  rule ending in `/` matches only real directories.
- **Never clobbers a real path.** It refreshes existing symlinks, creates
  missing ones, and skips anything that is a real file or directory in
  `scripts/`.
- **Returns 0 explicitly**, and no-ops when git-lfs is absent or the workspace
  is not a git repository. `scripts/run_dev.sh` runs under `set -euo pipefail`,
  where a loop ending in a false test would otherwise abort the caller.

The mirror does not affect the Docker build context: the `orx` and `project`
contexts are anchored at `WORKSPACE` through `context_overrides`, and
`Dockerfile.orx`'s `COPY --parents src/**/package.xml` globs from the context
root. The launch pass needs no mirror because it already sets
`ISAAC_ROS_WS=WORKSPACE`.

## Host `$HOME` isolation

**Verified CLI behaviour** (`/usr/lib/isaac-ros-cli/run_dev.py`):
`get_docker_args()` computes `home_path = os.path.expanduser('~')` and
bind-mounts `$home_path/.Xauthority` to `/home/admin/.Xauthority`. Through
`get_existing_bash_configs()`, it also mounts each of `.bashrc`,
`.bash_profile`, `.profile` and `.dircolors` that exists under `$home_path`,
read-only, at the same path in the container. There is no opt-out. The host
user's own `~/.bashrc` (aliases, prompt, tool hooks) would therefore be sourced
by every interactive shell in the container, and the base image's
`workspace-entrypoint.sh` could not append to the read-only file.

Approaches that do **not** work:

- A competing `-v .../.bashrc:/home/admin/.bashrc` in `config/dockerargs`:
  Docker rejects a second mount on the same target with `Duplicate mount
  point`.
- Removing `/home/admin/.bashrc` from inside the container: it is an active
  bind mount, so `rm` fails with `Resource busy`.

**Workaround:** `os.path.expanduser('~')` follows `$HOME`, so `run_dev.sh` and
`launch.sh` export `HOME` to an empty directory (`scripts/.isaac-home/`,
created by `isaac_infra::isolated_home`) before calling `isaac-ros activate`.
With no dotfiles there, nothing is mounted, and the container keeps the image's
own `~/.bashrc`. `isolated_home` also touches a placeholder `.Xauthority` so the
unconditional mount has a target. X11 forwarding does not rely on it:
`isaac_infra::setup_xauth` maintains its own `/tmp/.docker.xauth`, mounted
through `config/dockerargs`. `setup_xauth` reads the real `~/.Xauthority`, which
is why the `HOME` override must come **after** it (C20).

The override covers every later command in the script, not just
`isaac-ros activate`. The Docker CLI keeps registry logins and buildx builders
in `$DOCKER_CONFIG`, which defaults to `$HOME/.docker`. Left unset, it follows
`HOME` into the empty directory: `docker pull` of a private `DEV_IMAGE` then
fails as anonymous, and `run_dev.sh` falls back to a full local build. Both scripts therefore export `DOCKER_CONFIG` to the real
`~/.docker` (unless already set) just before moving `HOME` (C20).

## Known CLI noise during image builds

A `--rebuild` prints several errors and warnings that do not fail the build.
Verified by reading `/usr/lib/isaac-ros-cli/build_image_layers.py`,
`/usr/lib/isaac-ros-cli/run_dev.py` and
`/usr/lib/python3/dist-packages/isaac_ros_cli/commands/activate/docker.py`.

| # | Symptom | Root cause | Fixable here? |
|---|---|---|---|
| 1 | `Error response from daemon: failed to resolve reference "nvcr.io/nvidia/isaac/ros:<keys>_<hash>-amd64": not found` | `run_dev.py`'s `make_docker_image_available()` always tries to `docker pull` the fully composed image from nvcr.io before building locally. Per-project images are never published there. | No |
| 2 | `Get "https://nvcr.io/v2/nvidia/isaac/ros/<keys>_<hash>-amd64/manifests/latest": unknown: NAME_INVALID` (once per layer, including plain `isaac_ros`) | `generate_bake_dict()` builds each layer's cache tag as `{cache_from_registry}/{target_name}-{arch}:latest`. `nvcr.io/nvidia/isaac/ros` is already at NGC's maximum depth of three path segments, so appending a layer name is always invalid. | Not with nvcr.io as the cache registry (see below) |
| 3 | buildx warns about `Read access to path /etc/isaac-ros-cli` and suggests `--allow=fs.read=/etc/isaac-ros-cli` | `build_image_layers.py` runs `docker buildx bake` with no `--allow` option. `/etc/isaac-ros-cli/docker` is the CLI's own vendor-layer directory. | No |

**Adding our own cache registry** would remove noise #2, since a non-NGC
registry has no depth limit. Before prepending one to
`CACHE_FROM_REGISTRY_NAMES` in `scripts/lib/common.sh`, note the following.
`check_docker_logins()` uses the **first** registry that logs in, for every
layer. It runs with `fail_on_anon=True`, so if no listed registry logs in, the
whole build aborts. A `docker login` to the new registry would therefore have
to work on every machine and in CI. The setting affects only the opportunistic
per-layer cache lookup, not where `DEV_IMAGE`/`CACHED_LOCAL` are pulled from.

## Build failures are invisible to the caller — the `CACHED` probe

`commands/activate/docker.py`'s `activate_docker()` calls `run_dev.py` with
`subprocess.run(cmd, check=False)` and returns `None`, so **`isaac-ros activate`
always exits 0**, even though `run_dev.py` exits 1 on a failed build. There is
no flag to change this, and reading the status any other way would mean
calling `run_dev.py` directly, which C10a forbids.

This is worse than a missing error message. On failure, `run_dev.py` exits
*before* touching the machine-global `CACHED` tag. `CACHED` still names the
image of the last **successful** build on the host, possibly another project's.
`scripts/run_dev.sh` would tag that image as this project's `CACHED_LOCAL` and
`DEV_IMAGE` and start it. The only visible symptom would be a banner naming
someone else's project.

**The probe.** Every success path in `run_dev.py`'s `ensure_image_available()`
goes through `make_docker_image_available()`, which runs `docker rmi $CACHED`
then `docker tag <image> $CACHED`. The failure path does neither. So
`isaac_infra::activate_build` removes `CACHED` before the CLI call and treats
its absence afterwards as a failed build (C10e).

Two things it deliberately does not do:

- **Compare image IDs.** A fully cached rebuild legitimately reproduces the
  previous ID.
- **Assume the removal succeeded.** `docker rmi` fails on a tag that is the
  image's last reference while a container still uses it. If `CACHED`
  survives, `activate_build` warns that detection is degraded and skips the
  check, rather than reporting a false failure.

Removing `CACHED` is safe. It is a transient stamp, rewritten before every
launch (`isaac_infra::stamp_global_cache`) and after every successful build.
The image it names stays referenced by its project's own tags. Docker's layer
cache is keyed by content, so the next build is no slower.

The launch pass swallows its status the same way but is left alone:
`activate_start --exec` replaces the shell, so there is no "afterwards" to
probe in, and the failure is benign (no container starts, and `run_dev.py`
prints its own error). `scripts/launch.sh` does not use `--exec`, and its next
`docker exec` fails on the missing container.

## The CLI reuses stale images — the pre-build untag

Before building, `run_dev.py`'s `make_docker_image_available()` tries
`docker pull` on the composed image name, then `docker image inspect`. If
either succeeds, it tags that image as `CACHED` and builds nothing. The name
has the form `nvcr.io/nvidia/isaac/ros:<keys>_<md5>-<platform>`, for example
`…:isaac_ros-orx-project_<md5>-amd64`, and `<md5>` hashes only the text of the
layer Dockerfiles (`ImageBuildPlan.md5hash()` in `build_image_layers.py`).
Nothing else that `Dockerfile.orx` copies into the image is hashed: not
`src/**/package.xml`, the entrypoint additions, `config/project.env` or
`scripts/TEMPLATE_VERSION`.

The pull always fails, since per-project images are never published to nvcr.io
(see "Known CLI noise during image builds"). A local image under that name is
therefore all the CLI checks, and it says nothing about those inputs:

- **Same project.** After a `package.xml` dependency or an entrypoint addition
  changes, a leftover image would make `--rebuild` return the old image.
- **Another project.** `Dockerfile.orx` is identical in every fork, and many
  forks leave `Dockerfile.project` as shipped, so two projects on one host can
  compute the same name. The second would receive the first's image, its
  `PROJECT_NAME` and rosdep dependencies included.

**The untag.** `isaac_infra::activate_build` calls
`isaac_infra::drop_composed_images` before the CLI call (C10f). It untags every
local `<registry>:isaac_ros-orx…_<md5>-<platform>` image for the registries in
`CACHE_FROM_REGISTRY_NAMES`, so the lookup misses and the CLI builds. Only names
that contain the `orx` layer match, so NVIDIA's own images are never touched.
The name is matched by shape rather than computed: computing it would mean
reimplementing the CLI's hash or importing `isaac_ros_cli`, which C10a forbids.

Untagging is safe, other projects' images included. Each project's image stays
referenced by its own `CACHED_LOCAL` and `DEV_IMAGE` tags, which hold the
labelled copy (see "Baked identity"). Docker's build cache is keyed by content
and is not touched, so a build whose inputs did not change still completes from
cache. If a tag cannot be removed, `drop_composed_images` warns that the CLI may
reuse it.

## Multi-project cache

`CACHED` is machine-global: any `isaac-ros activate --build-local` on the host
overwrites it. Each script therefore resolves images through the
project-specific `CACHED_LOCAL` tag and writes `CACHED` only immediately
before `isaac-ros activate`, shrinking the race window to a single
`docker tag`. The logic lives once in `scripts/lib/common.sh`
(`isaac_infra::stamp_global_cache`, `isaac_infra::consistency_guard`) and is
called identically from `run_dev.sh` and `launch.sh` (C12).

All containers share `ROS_DOMAIN_ID=1` by design, so that they can talk to
each other over ROS.

## CycloneDDS configuration

`Dockerfile.orx` sets `RMW_IMPLEMENTATION=rmw_cyclonedds_cpp`, a default
`CYCLONEDDS_URI`, and `ROS_DOMAIN_ID=1`. `scripts/entrypoint_additions/01-orx.sh`
re-asserts the domain ID at container start, because the CLI's bare
`-e ROS_DOMAIN_ID` passthrough blanks it when the host shell has none set.

`isaac_infra::build_docker_args_file` resolves `CYCLONEDDS_URI` at container
start:

```text
if $CYCLONEDDS_PROFILE is set on the host:
    mount it read-only at /cyclone_profile.xml
    CYCLONEDDS_URI=/cyclone_profile.xml
else:
    CYCLONEDDS_URI=/workspaces/isaac_ros-dev/config/cyclone_profile.xml
```

A CI job runs in the image without that bind mount, so the baked-in path
dangles. `colcon:test:*` therefore sets `CYCLONEDDS_URI` to empty, and
CycloneDDS falls back to its built-in defaults.

## Standalone deploy image

Built with plain `docker build`, never referenced from
`scripts/.build_image_layers.yaml` or `isaac-ros activate` (C14).

| Aspect | Design |
|--------|--------|
| Base image | `DEV_IMAGE`, passed as `--build-arg BASE_IMAGE`. Must exist locally; `scripts/deploy.sh` does not pull it. |
| Source | First `src/**/package.xml` only, for the `rosdep install` layer, so source edits keep its cache. Then the full `src/` and `config/`, plus `scripts/build_package.sh`. |
| Build | `rosdep install`, then `scripts/build_package.sh` with `ORX_SYMLINK_INSTALL=false`: the dev container's flags and job cap, but `install/` holds copies rather than symlinks into `src/`. `Dockerfile.deploy` is the only Dockerfile allowed to build the workspace (C4). |
| Overridable at runtime | `LAUNCH_PKG`, `LAUNCH_FILE`: both `ARG` (defaults from `config/project.env`) and `ENV` (C15). `RMW_IMPLEMENTATION`, `ROS_DOMAIN_ID` and `CYCLONEDDS_URI` are inherited `ENV`s. All can be overridden with `docker run -e`. |
| Entrypoint | The base image's `workspace-entrypoint.sh`. `CMD` sources `install/setup.bash` and runs `ros2 launch ${LAUNCH_PKG} ${LAUNCH_FILE}`. |
| Not baked in | `--gpus all`, `--network host` (which `isaac-ros activate` passes to the dev container, and which DDS discovery beyond the host needs), `--privileged` and the udev mount. These are `docker run` flags that the consumer must pass. |

## CI/CD pipelines — opt-in templates

The `scripts/`/`config/` split applies to CI too. The pipeline templates,
`scripts/ci/*.gitlab-ci.yml`, are part of `scripts/` and never hand-edited per
project. The workspace root's `.gitlab-ci.yml` is the project-specific file
that switches them on, one `include: local:` line each. They ship switched off
because forks differ in what they automate: a fork with no packages has nothing
for `colcon test` to run, and one that never publishes `.deb`s has no use for
the registry jobs.

A project's own jobs live outside `scripts/`, either in `.gitlab-ci.yml`
itself or in files it includes from there, e.g. `.gitlab/ci/`. The template
ships nothing under `.gitlab/ci/`, so a merge never touches them.

| Pipeline | Stage(s) | Runner | What it does |
|----------|----------|--------|--------------|
| `doctor` | test, `needs: []` | docker | `scripts/doctor.sh`. **On by default.** |
| `lint` | test, `needs: []` | docker | `shellcheck` over the bash, `yamllint` over the YAML. |
| `colcon` | build, test, .post | docker, in `$ORX_DEV_IMAGE` | `scripts/build_package.sh`, then `colcon test`; `badge:arm64` on the default branch. |
| `image-dev` | .pre (amd64), test (arm64) | **shell**, with docker and isaac-ros-cli | `./run_dev_orx.sh --rebuild --build-only`, then push `:dev`, or `:dev-<branch>` off the default branch. |
| `image-deploy` | deploy | **shell**, with docker | `docker pull $ORX_DEV_IMAGE`, then `scripts/deploy.sh`. |
| `package` | build, deploy | docker, in `$ORX_DEV_IMAGE` | `scripts/package_registry.sh build`/`publish` on a tag. |

Every pipeline but `doctor` and `lint` defines its jobs per architecture, as
`<job>:amd64` and `<job>:arm64` (see "Architectures").

`doctor` is the one exception to opt-in. The other pipelines automate things a
project may not do at all, but `doctor` verifies the contract that makes the
project a fork of this template, and a fork that has drifted is the one least
likely to switch it on.

Three properties of GitLab shape these templates:

- **`image:` is resolved before any script runs**, so a job cannot source
  `config/project.env` to learn the dev image's name. `.gitlab-ci.yml` restates
  it as `ORX_DEV_IMAGE`, and C24 keeps the two in agreement.
- **`needs:` does not pin a job to the runner that produced its images.** Jobs
  therefore exchange images through the registry, never through a runner's
  local tags, which may be stale or absent on another host. `image:dev:amd64`
  pushes in `.pre`, before any job pulls `$ORX_DEV_IMAGE`, `image:dev:arm64`
  pushes before any arm64 job pulls it, and `image:deploy:*` pulls it again
  rather than trusting a local copy. A branch that changes the image
  pushes `:dev-<branch>` and hands that name to later jobs through a dotenv
  report, so its tests run in its own image without replacing `:dev`.
- **A cancelled job is not retried.** `.gitlab-ci.yml` sets
  `workflow:auto_cancel:on_new_commit: interruptible`, so a new push cancels
  only the older pipelines' `interruptible: true` jobs. `image:dev:*` is
  interruptible only off the default branch. There, its `changes:` compares
  against the default branch, so the next push rebuilds anything a cancelled
  run would have. On the default branch, `changes:` compares against the
  previous push, so a cancelled build would leave `:dev` stale until an input
  changes again.

The dev image is expensive to build, so `image:dev:*` runs only when one of its
inputs changes, or on a scheduled pipeline, which picks up base-image and ORX
apt-repo updates that no commit records. `doctor` and `lint` need nothing from
it, so they declare `needs: []` and start without waiting for `.pre`. The
deploy image is only worth building once the tests have passed, so
`image:deploy:*` runs in the last stage.

Only the image pipelines need a provisioned host, because the `isaac-ros` CLI
that builds the dev image is installed on the host. `scripts/ci/README.md`
holds the full variable and runner contract.

### Architectures

Images and `.deb`s are architecture-specific, and the arm64 runners (Jetsons)
are far slower than the amd64 ones. Each job that builds, tests or packages
therefore exists twice. The `:amd64` job always runs; the `:arm64` job runs
only when `.gitlab-ci.yml` sets `ORX_ARM64: "true"`, because a project can
depend on vendor binaries that exist for amd64 alone. Every job asks for a
runner tagged with its architecture, and `doctor`, `lint` and `badge:arm64` stay
on amd64.

The arm64 chain starts only after amd64 has passed, so a slow runner never
starts a build that amd64 already fails: `image:dev:arm64` and
`colcon:build:arm64` need `colcon:test:amd64`, and `package:build:arm64` needs
`package:build:amd64`. A job may need only jobs of its own or an earlier stage,
so the arm64 chain shares the `test` stage and is ordered by `needs:` alone,
which leaves the root file's stage list unchanged. `.gitlab-ci.yml` is an input
of the dev image, so the commit that switches arm64 on builds the arm64 `:dev`
that the arm64 tests pull.

GitLab has no per-job status badge, and serves job artifacts only from a
ref's latest successful pipeline. On the default branch the arm64 jobs are
therefore `allow_failure`: a pipeline whose only failures are arm64 still
succeeds, and `badge:arm64` writes a red badge into it. The amd64 badge is
GitLab's pipeline badge, which on the default branch reports everything but
arm64. Branch and tag pipelines keep arm64 strict, so a broken arm64 still
blocks a merge or a release. Jobs that need an allowed-to-fail job still run,
so `badge:arm64` reads `image:dev:arm64`'s outcome from an artifact rather than
inferring it from the tests.

### Multi-arch tags

An amd64 workstation and an arm64 Jetson both pull `DEV_IMAGE` by the same
name, so every pushed image tag is a manifest list rather than a single image.
`isaac_infra::push_multiarch` pushes the local image as `<tag>-<arch>`, with
`<arch>` read from the image itself, then recreates `<tag>` with
`docker buildx imagetools create` from every `<tag>-amd64`/`<tag>-arm64` the
registry holds. A push therefore replaces only its own platform, and Docker
resolves `<tag>` to the puller's platform. The per-arch tags are the source of
truth, so a registry cleanup policy must keep them. The update is
read-modify-write, so the CI image jobs share one project-wide
`resource_group`, which also serialises the two architectures.


# @operations

## Operation: start the dev container

```bash
./run_dev_orx.sh [--rebuild] [--build-only] [activate flags...]
```

`--rebuild` and `--build-only` belong to `scripts/run_dev.sh` and may appear in
either order. Parsing stops at the first other argument, and everything from
there on is forwarded to `isaac-ros activate`.

1. Source `config/project.env`, then run `isaac_infra::require_cli_version`
   and `isaac_infra::set_image_vars`.
2. Run `isaac_infra::discover_image_keys` and
   `isaac_infra::check_entrypoint_additions`, then regenerate the three
   generated config files. `render_cli_config` also deletes any pre-0.3.0
   `scripts/.isaac-ros-cli/config.yaml`, which would outrank the USER scope in
   the build pass.
3. Build `$DOCKER_ARGS_FILE` with `isaac_infra::build_docker_args_file` (see
   "Docker args loading"), run `isaac_infra::setup_xauth`, then export
   `HOME=$(isaac_infra::isolated_home)` (see "Host `$HOME` isolation").
4. Resolve the image:
   - `--rebuild` → step 5.
   - `CACHED_LOCAL` exists → step 6.
   - Otherwise `docker pull DEV_IMAGE`; on success tag it `CACHED_LOCAL` and go
     to step 6, on failure go to step 5.
5. Build with `isaac_infra::activate_build --build-local`
   (`isaac-ros activate --build-only --build-local` with
   `ISAAC_ROS_WS=WORKSPACE/scripts`), which first untags any composed image the
   CLI would reuse instead of building (C10f). On success,
   `isaac_infra::label_image` tags a labelled copy of the result as both
   `CACHED_LOCAL` and `DEV_IMAGE` (see "Baked identity"). With `--rebuild`,
   also untag every `nvcr.io/nvidia/isaac/ros[:/]*` tag whose ID matches the
   unlabelled build, since it only duplicates `CACHED_LOCAL`. On failure, abort
   (C10e).
6. `isaac_infra::consistency_guard`: if `CACHED_LOCAL` and `DEV_IMAGE` differ
   by image ID (e.g. CI pushed a newer image), repoint `CACHED_LOCAL` to
   `DEV_IMAGE`. Instant, no network. With `--build-only`, exit 0 here.
7. `isaac_infra::stamp_global_cache`: the only moment `CACHED` is written.
8. `isaac_infra::activate_start --exec --use-cached-build-image`
   (`isaac-ros activate --start-only` with `ISAAC_ROS_WS=WORKSPACE`) drops the
   user into a shell at `/workspaces/isaac_ros-dev`, the bind-mounted
   workspace root.

`--build-only` exists for CI, which has no terminal to attach (see
`scripts/ci/image-dev.gitlab-ci.yml`), and for preparing an image without
occupying a shell. It deliberately stops before `stamp_global_cache`: `CACHED`
exists to hand an image to the launch pass, and writing it when no launch
follows would repoint another project's concurrent `run_dev`/`launch` at this
project's image. This flag is unrelated to the CLI's own `--build-only`, which
only `isaac_infra::activate_build` passes (C10b).

## Operation: build the ROS 2 packages

```bash
./build_package_orx.sh   # inside the container
```

Runs:

```bash
colcon build --symlink-install --base-paths src/ \
    --cmake-args=-DCMAKE_BUILD_TYPE=Release \
    --parallel-workers "${jobs}"
```

`ORX_SYMLINK_INSTALL=false` drops `--symlink-install` (the deploy image uses
it). `jobs` is `nproc` capped at one per 2 GB of available memory, and also sets
`MAKEFLAGS=-j${jobs} -l${jobs}` unless `MAKEFLAGS` is already set. colcon
otherwise runs `nproc` packages with `make -j$(nproc)` each, which can exhaust
a Jetson's RAM.

`--symlink-install` means Python and launch-file edits need no rebuild; C++
edits do. `rosdep install` is never called here: every dependency is already
in the image.

## Operation: run a launch file

```bash
./launch_orx.sh [LAUNCH_FILE [LAUNCH_ARGS...]]   # from the host
ros2 launch <LAUNCH_PKG> <LAUNCH_FILE>           # inside the container
```

`scripts/launch.sh`:

1. Runs the same consistency guard on `CACHED_LOCAL`, since launch can run
   without `run_dev`. If `CACHED_LOCAL` is missing, pulls `DEV_IMAGE` first.
2. Stamps `CACHED` (`isaac_infra::stamp_global_cache`).
3. If the container is not running, builds a `$DOCKER_ARGS_FILE` with
   `--detach` prepended, starts the container, and registers a `trap` to stop
   it on exit.
4. If `install/$LAUNCH_PKG/share/$LAUNCH_PKG/package.xml` is missing in the
   container, builds first, as the non-root `${USERNAME}` (C25).
5. `docker exec`s the launch command as root, since camera drivers may need
   device nodes and sysfs that only the host's vendor udev rules open to the
   non-root user. Python bytecode caching is off for it (C25).

## Operation: rebuild the Docker image

```bash
./run_dev_orx.sh --rebuild
```

Needed after changing a `package.xml` dependency, any Dockerfile, or an
entrypoint addition. To let teammates pull instead of build, push it with
`isaac_infra::push_multiarch` (as `image-dev` does), never a plain
`docker push`, which would replace the other platform's image:

```bash
( . config/project.env && . scripts/lib/common.sh \
    && isaac_infra::push_multiarch "${REGISTRY}/${PROJECT_NAME}:dev" )
```

## Operation: build and push the standalone deploy image

```bash
./scripts/deploy.sh build   # requires DEV_IMAGE locally
./scripts/deploy.sh push    # build, then push
```

Builds `scripts/docker/Dockerfile.deploy` with the workspace root as context
(`.dockerignore` excludes `build/ install/ log/ .git/`), passing
`BASE_IMAGE=DEV_IMAGE` and `LAUNCH_PKG`/`LAUNCH_FILE` as build args, and tags
the result `DEPLOY_IMAGE`. `push` publishes it with
`isaac_infra::push_multiarch` (see "Multi-arch tags"). The README covers
[running it](README.md#deploying).

## Operation: switch on a CI pipeline

1. In `.gitlab-ci.yml`, set `ORX_DOCKER_TAG` and `ORX_SHELL_TAG` to tags from
   *Settings → CI/CD → Runners*; the jobs also expect `amd64` and `arm64`. A
   job tagged for a runner that does not exist stays **queued** rather than
   failing, which looks like a hung pipeline. Set `ORX_ARM64: "true"` once the
   project builds for arm64.
2. Set `ORX_DEV_IMAGE` to `${REGISTRY}/${PROJECT_NAME}:dev`, matching
   `config/project.env`.
3. Uncomment the pipeline's `include: local:` line.
4. Add whatever that pipeline needs: `ORX_PKG_DIR` and a masked, protected
   `DEPLOY_TOKEN` for `package`; nothing for `lint`. Every pipeline that
   builds `src/` also needs job-token access to each git submodule's project.
5. Run `./scripts/doctor.sh`; C24 catches an `ORX_DEV_IMAGE` that disagrees.

Commenting the `include` back out reverses it. Nothing else in the workspace
changes when a pipeline goes on or off.


# @setup — wiring a new project

The project starts as a fork of the template, so `.dockerignore`, the three
root wrappers and everything in `scripts/` already exist. Follow these steps
in order.

## Step 1 — Collect required information

Resolve these values before editing anything. Ask the user for any that cannot
be inferred.

| Symbol | How to resolve |
|--------|---------------|
| `PROJECT_NAME` | Repository name. Infer from the directory name, or ask. |
| `REGISTRY` | Ask the user. |
| `LAUNCH_PKG` | Infer from `src/*/package.xml`; prefer the package that has a `launch/` directory. |
| `LAUNCH_FILE` | Infer from `src/*/launch/*.launch.py`, or ask. |
| `DEPLOY_TAG` | `deploy` unless asked otherwise. |

## Step 2 — Validate prerequisites

```bash
which isaac-ros               # the CLI is installed
ls src/*/package.xml          # at least one package; the image build COPYs these
./scripts/doctor.sh --env     # host checks: docker, CLI version, rmem, NIC
```

If any of these fail, report and stop.

## Step 3 — Edit `config/project.env`

```bash
PROJECT_NAME="<PROJECT_NAME>"
REGISTRY="<REGISTRY>"
LAUNCH_PKG="<LAUNCH_PKG>"
LAUNCH_FILE="<LAUNCH_FILE>"
DEPLOY_TAG="<DEPLOY_TAG>"
```

## Step 4 — Edit `config/docker/Dockerfile.project`

Add only packages that no `src/*/package.xml` declares, mapped to `ros-${ROS_DISTRO}-*`
apt packages where available.

- Do NOT install `ros-${ROS_DISTRO}-rmw-cyclonedds-cpp`; `Dockerfile.orx` has it (C2).
- Do NOT run `rosdep install`; `Dockerfile.orx` already resolves every
  `src/**/package.xml` (C3).
- The build context is `config/docker/` (C8). Put helper files, e.g. an
  install script, next to the Dockerfile and `COPY` them by that relative
  path. Move slow installs to a vendor layer (Step 6).

```dockerfile
ARG BASE_IMAGE
FROM ${BASE_IMAGE}

# RUN apt-get update && apt-get install -y --no-install-recommends \
#     ros-lyrical-my-dep \
#     && rm -rf /var/lib/apt/lists/*
```

## Step 5 — Review `config/dockerargs`

The shipped file gives the dev container device access (`--privileged`,
`/run/udev`), host PID/IPC namespaces, X11 forwarding and `ROS_DOMAIN_ID=1`.
Add project-specific flags one per line. Lines starting with `#` and blank
lines are stripped.

- MUST NOT contain `CYCLONEDDS_URI`; it is injected dynamically (C1).

## Step 6 (optional) — Add a vendor layer

Add `config/docker/Dockerfile.<key>` plus any helper files next to it, or
symlink a Dockerfile shipped inside a package (see "Layer discovery"). No
change to `scripts/` is needed.

## Step 7 (optional) — Switch on CI pipelines

Follow "Operation: switch on a CI pipeline" for each pipeline the project
wants. At minimum, set `ORX_DEV_IMAGE` in `.gitlab-ci.yml` to match Step 3
(C24).

## Step 8 — Build and verify

```bash
./run_dev_orx.sh --rebuild
./scripts/doctor.sh
```

Confirm that any vendor key appears in both `image_key_order` in
`scripts/.build_image_layers.yaml` and `additional_image_keys` in
`scripts/.isaac-home/.config/isaac-ros-cli/config.yaml`.

Nothing under `scripts/` should have changed. If a step seems to require
editing it, the change almost certainly belongs in `config/`: stop and
reconsider.


# @constraints

These MUST hold at all times. Verify each one after any change to the
environment.

| ID | Constraint |
|----|-----------|
| C1 | `CYCLONEDDS_URI` MUST NOT appear in `config/dockerargs`. |
| C2 | `ros-${ROS_DISTRO}-rmw-cyclonedds-cpp` MUST be installed in `scripts/docker/Dockerfile.orx`, not in `config/docker/Dockerfile.project`. |
| C3 | `rosdep install` MUST NOT be called outside `scripts/docker/Dockerfile.orx` and `scripts/docker/Dockerfile.deploy`. |
| C4 | `colcon build` MUST NOT be called in any Dockerfile **except** `scripts/docker/Dockerfile.deploy`, which deliberately bakes a full build into the image. |
| C5 | `additional_image_keys` (generated `scripts/.isaac-home/.config/isaac-ros-cli/config.yaml`) MUST equal, in order, the dot-sequence of the single `image_key_order` entry in `scripts/.build_image_layers.yaml`, minus the leading `isaac_ros` base key. Both MUST come from one call to `isaac_infra::discover_image_keys`, never be listed by hand. |
| C6 | The `context_overrides` entries for `isaac_ros` and `orx` MUST resolve to the workspace root. |
| C7 | `.dockerignore` MUST exclude `build/`, `install/`, `log/` and `.git/`. |
| C8 | `project` and the discovered vendor keys (`config/docker/Dockerfile.<key>`, including symlinks into `src/<pkg>/docker/`) MUST NOT get a `context_overrides` entry, so they build with `config/docker/` as context and can `COPY` only helper files placed there. Only `scripts/docker/Dockerfile.orx` (from `config/`, `scripts/` and `src/**/package.xml`) and `scripts/docker/Dockerfile.deploy` (from `src/`, `config/` and `scripts/build_package.sh`) may `COPY` from the workspace root, which keeps `src/` out of the dev image. |
| C9 | Nothing under `scripts/` is hand-edited per project, with one exception: `scripts/TEMPLATE_VERSION`, bumped only by the template repo's maintainer and never by a downstream project. See `scripts/NOEDIT.md` and "Keeping up with the template" in `doc/template/README.md`. |
| C10 | The build pass MUST set `ISAAC_ROS_WS=WORKSPACE/scripts` (the only candidate `isaac_ros_common_config_utils.py` checks is `$ISAAC_ROS_WS/../scripts/.build_image_layers.yaml`), and the launch pass MUST set `ISAAC_ROS_WS=WORKSPACE` (the CLI derives the `/workspaces/isaac_ros-dev` bind-mount source from it). Both MUST go through `isaac_infra::activate_build`/`isaac_infra::activate_start` rather than calling `isaac-ros activate` inline, and `ISAAC_DIR` MUST NOT be relied on, since CLI 2.4.0+ ignores it. See "`ISAAC_ROS_WS` overloading". |
| C10a | Build and launch MUST stay separate `isaac-ros activate` invocations, building with `--build-only`. Both MUST use only public `isaac-ros activate` flags: no importing `isaac_ros_cli` Python modules and no calling `/usr/lib/isaac-ros-cli/run_dev.py` directly, both private surfaces that change between CLI versions. |
| C10b | `--build-only` MUST NOT be combined with `--use-cached-build-image`: `run_dev.py`'s `ensure_image_available()` returns immediately, so the build silently no-ops and leaves `CACHED` stale. |
| C10c | `scripts/run_dev.sh` and `scripts/launch.sh` MUST call `isaac_infra::require_cli_version` before any activate call: `--build-only`/`--start-only` need isaac-ros-cli >= 2.4.0, and an older CLI fails with an opaque click usage error. The minimum is 2.7.0, the first CLI tested with the Lyrical base image. |
| C10d | `isaac_infra::activate_build` MUST call `isaac_infra::mirror_workspace_for_lfs_check` before `isaac-ros activate` and `isaac_infra::unmirror_workspace_for_lfs_check` after it, preserving the CLI's exit status across the cleanup. The mirrored directories MUST be derived from `git lfs ls-files` run at the workspace **root**, never from a blanket `WORKSPACE/*/` glob, which would mirror `build/`/`install/`/`log/` as symlinks that no `.gitignore` rule ending in `/` can match. Every mirrored directory MUST have a matching `scripts/<dir>` line in `.gitignore`, for interrupted builds. See "git-LFS false positive in the build pass". |
| C10e | `isaac_infra::activate_build` MUST NOT treat `isaac-ros activate`'s exit status as the build's result, because the CLI always exits 0 (see "Build failures are invisible to the caller"). It MUST remove the global `CACHED` tag before the CLI call, check that the tag exists afterwards, and return non-zero if it does not, so that callers under `set -e` abort. A failed build MUST NOT reach any `docker tag "${CACHED}" ...` in `scripts/run_dev.sh`, which would stamp another project's image as this project's `CACHED_LOCAL`/`DEV_IMAGE`. |
| C10f | `isaac_infra::activate_build` MUST call `isaac_infra::drop_composed_images` before `isaac-ros activate`. The CLI skips the build whenever an image under the composed name exists locally, and that name hashes only the layer Dockerfiles, so a leftover image can lack new `package.xml` dependencies or belong to another project. See "The CLI reuses stale images". |
| C11 | `config/dockerargs` MUST be read by `scripts/run_dev.sh`/`scripts/launch.sh` (via `isaac_infra::build_docker_args_file`) and injected through `$DOCKER_ARGS_FILE`. Never rely on the CLI finding a `scripts/.isaac_ros_dev-dockerargs`, which this template does not maintain. |
| C12 | The `CACHED_LOCAL`/global-tag logic MUST be implemented once in `scripts/lib/common.sh` (`isaac_infra::set_image_vars`, `isaac_infra::consistency_guard`, `isaac_infra::stamp_global_cache`) and used identically by `scripts/run_dev.sh` and `scripts/launch.sh`, not duplicated inline. |
| C13 | `scripts/.isaac-home/.config/isaac-ros-cli/config.yaml`, `scripts/.build_image_layers.yaml` and `scripts/.isaac_ros_common-config` MUST be generated (by `isaac_infra::render_cli_config`, `isaac_infra::render_build_image_layers` and `isaac_infra::render_common_config` respectively), gitignored, and never committed with project-specific content. |
| C14 | `scripts/docker/Dockerfile.deploy` MUST NOT be referenced by `scripts/.build_image_layers.yaml` or any `isaac-ros activate` invocation. It is built only with plain `docker build`/buildx in `scripts/deploy.sh`. |
| C15 | `LAUNCH_PKG` and `LAUNCH_FILE` MUST be both `ARG` and `ENV` in `scripts/docker/Dockerfile.deploy`, so they default to `config/project.env` at build time and stay overridable with `docker run -e`. |
| C16 | `image_key_order` in `scripts/.build_image_layers.yaml` MUST contain exactly one list entry (a dot-joined string); the isaac-ros CLI silently ignores any further entries. |
| C18 | The `CONFIG_DOCKER_SEARCH_DIRS` entries that `isaac_infra::render_common_config` writes MUST be a fixed, literal list of directories, never a glob such as `src/*/docker`: the CLI's `resolve_dockerfiles()` tests each entry literally and does not expand globs. They MUST be ordered `docker`, `../config/docker`, `/etc/isaac-ros-cli/docker`, because the first match wins: otherwise a CLI-shipped Dockerfile such as `Dockerfile.zed` silently replaces a project's vendor layer of the same key. See "Layer discovery". |
| C19 | `scripts/TEMPLATE_VERSION` MUST exist, contain a single semver-shaped line, and be bumped only by the template repo's maintainer in the same commit as the change it describes. Never bumped downstream, and never accompanied by a changelog file: the git history of the template's `template/main` records *why*, the file only *that* and *how much*. |
| C20 | `scripts/run_dev.sh` and `scripts/launch.sh` MUST export `HOME` to `isaac_infra::isolated_home`'s directory before every `isaac-ros activate` call, and only after any `isaac_infra::setup_xauth` call in the same script, which needs the real host `$HOME`. Before that override, each MUST export `DOCKER_CONFIG` (defaulting to the real `$HOME/.docker`), or every `docker` call after it loses the user's registry logins. See "Host `$HOME` isolation". `scripts/.isaac-home/` MUST be gitignored. |
| C21 | Every `*.sh` file in `scripts/entrypoint_additions/` or `config/entrypoint_additions/` MUST match `NN-name.sh` (a two-digit numeric prefix). |
| C22 | Files in `scripts/entrypoint_additions/` MUST use prefixes `00`-`49`, and files in `config/entrypoint_additions/` prefixes `50`-`99`, so that template scripts always run before project scripts. |
| C23 | No basename may appear in both `scripts/entrypoint_additions/` and `config/entrypoint_additions/`, since a `COPY` from the second directory would silently overwrite the first. C21-C23 are enforced by `isaac_infra::check_entrypoint_additions`, called identically from `scripts/run_dev.sh` and `scripts/launch.sh` (C12-style centralisation). |
| C24 | `.gitlab-ci.yml`'s `ORX_DEV_IMAGE` MUST name the same image as `config/project.env`'s `${REGISTRY}/${PROJECT_NAME}:dev`. GitLab resolves a job's `image:` before any script runs, so the CI templates cannot source `project.env`; this is the one place the name is restated, and drift would make CI build and test inside another project's image. A project without a `.gitlab-ci.yml`, or without `ORX_DEV_IMAGE` in it, is exempt. |
| C25 | `scripts/launch.sh` MUST NOT leave root-owned files in the bind-mounted workspace. Its `docker exec` runs as root, so it MUST run `scripts/build_package.sh` as the container's non-root user (`gosu "${USERNAME}"`), and it MUST export `PYTHONDONTWRITEBYTECODE=1` before the root `ros2 launch`, which would otherwise write `__pycache__` next to the launch files in `install/`. Root-owned entries in `build/`, `install/` or `log/` stop the host user from rebuilding or deleting them. `USERNAME` is an `ENV` of the base image, whose `workspace-entrypoint.sh` maps it to the host uid. |


# @validation

Run after setup, and after any change to the template:

```bash
./scripts/doctor.sh          # every structural and constraint check
./scripts/doctor.sh --env    # plus advisory checks on this machine
./scripts/doctor.sh --list   # list the checks without running them
./scripts/doctor.sh --quiet  # print failures only
```

Exit status is 1 if any check failed and 0 otherwise. `skip` and `warn` never
affect it, so `doctor.sh` is safe to run in CI or from a git hook.

**The coverage rule.** `scripts/doctor.sh` is the executable form of
@constraints. Every `C<n>` row MUST have a matching `check_C<n>` function in
`doctor.sh`, and every `check_C<n>` MUST have a row. `doctor.sh`'s own
`coverage` check fails if either side is missing, so the specification and its
enforcement cannot drift apart.

Some checks cannot be fully mechanical, and say so when they run:

| Check | Why it reports `skip` |
|-------|----------------------|
| C9 | A downstream property. After a template sync, verify by hand with `git diff template/template/main -- scripts/`. |
| C5, C8, C14, C16 | These compare generated artifacts, so they are skipped until `./run_dev_orx.sh` has run once. |
| C24 | Applies only after opting in: with no `.gitlab-ci.yml`, or no `ORX_DEV_IMAGE` in it, no pipeline depends on the name. |
