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
the generated CLI config project-independent (the latter is fully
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
| `PROJECT` | In-container env var baked from `PROJECT_NAME` by `config/docker/Dockerfile.project` (exported in `/etc/bash.bashrc`) — lets a shell/terminal identify which project's dev container it's in, e.g. when several are running in parallel. Not stored in `config/project.env` itself; derived at image build time. |
| `REGISTRY` | Container registry prefix. Example: `registry.example.com/my-org`. |
| `LAUNCH_PKG` | ROS 2 package name that contains the default launch file. |
| `LAUNCH_FILE` | Default `.launch.py` file inside `LAUNCH_PKG`. |
| `DEPLOY_TAG` | Tag suffix for the standalone deploy image: `${REGISTRY}/${PROJECT_NAME}:${DEPLOY_TAG}`. |
| `CONTAINER_NAME` | Docker container name for the dev container; must be unique per project on the same host. Generated as `${PROJECT_NAME}_dev_container` — never hand-set. |
| `NIC` | Host network interface name (e.g. `eth0`, `enp10s0`). Find with `ip link`. |
| `cached_isaac_run_dev_image_local:latest` | The machine-global Docker image tag that `isaac-ros activate --use-cached-build-image` looks for. Written as late as possible (just before `exec`/`activate`) to minimise the race window when multiple projects start simultaneously. |
| `IMAGE_KEY_ORDER` / `IMAGE_CONTEXT_OVERRIDES` | Bash globals set by `scripts/lib/common.sh`'s `isaac_infra::discover_image_keys` — the discovered, ordered list of Docker layer keys and their `context_overrides` paths. Not project-specific config; computed fresh from what's on disk every invocation. See @architecture. |
| `CACHED_LOCAL` | Project-specific tag: `cached_isaac_run_dev_image_local_${PROJECT_NAME}:latest`. Used for all image resolution and consistency checks; stamped to the global tag only at the last moment. |
| `DEV_IMAGE` | Registry image: `${REGISTRY}/${PROJECT_NAME}:dev`. |
| `DEPLOY_IMAGE` | Registry image: `${REGISTRY}/${PROJECT_NAME}:${DEPLOY_TAG}`. Standalone, runnable with no repo present. |
| `CYCLONEDDS_PROFILE` | Optional host environment variable. If set, its value must be an absolute path to an external CycloneDDS XML config that will be mounted into the container. |
| entrypoint addition | A `NN-name.sh` script in `scripts/entrypoint_additions/` (prefixes `00`-`49`) or `config/entrypoint_additions/` (prefixes `50`-`99`), merged by `scripts/docker/Dockerfile.orx` into `/usr/local/bin/scripts/entrypoint_additions/` for the base image's `workspace-entrypoint.sh` to run at container start. See @architecture's "Entrypoint additions". |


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
│   ├── entrypoint_additions/   — project-level container-startup scripts, hand-edited
│   │                              (NN-name.sh, prefixes 50-99 — see "Entrypoint additions")
│   └── docker/
│       ├── Dockerfile.project  — project apt packages + rosdep install
│       └── Dockerfile.<vendor> — OPTIONAL vendor/extra layer(s), auto-discovered;
│                                  any sibling assets they need live alongside them here
│                                  (may be a symlink to a Dockerfile shipped inside a
│                                  package under src/ — see "Layer discovery" below)
│
├── src/
│   └── <some_pkg>/              — no docker/ auto-discovery here; see "Layer discovery"
│
└── scripts/                    — HIDDEN, fixed mechanism (see scripts/NOEDIT.md)
    ├── lib/common.sh           ← GENERIC, shared helpers, never edit
    ├── lib/registry.sh         ← GENERIC, rosdep/apt-registry helpers, never edit
    ├── run_dev.sh              ← GENERIC, real body of run_dev_orx.sh
    ├── launch.sh               ← GENERIC, real body of launch_orx.sh
    ├── build_package.sh        ← GENERIC, real body of build_package_orx.sh
    ├── deploy.sh                — build/push the standalone deploy image (invoked directly)
    ├── doctor.sh                — executable form of @validation (invoked directly)
    ├── package_registry.sh      — release/build/publish ORX .debs to the BAL-ORX
    │                              rosdep registry (invoked directly; standalone —
    │                              depends on nothing else in this template except
    │                              lib/registry.sh. See doc/ORX_PACKAGE_REGISTRY.md)
    ├── NOEDIT.md                — why nothing in this directory is hand-edited
    ├── .isaac_ros_common-config        — GENERATED on every invocation, gitignored
    │                                     (Dockerfile search dirs — a fixed literal list;
    │                                     the installed CLI does not glob-expand this array)
    ├── .isaac_ros_dev-dockerargs       — DOES NOT EXIST in this template (see Docker args section)
    ├── .isaac-home/                    — GENERATED on every invocation, gitignored
    │   │                                 (isolated $HOME for `isaac-ros activate` —
    │   │                                 see "Host $HOME isolation" section)
    │   └── .config/isaac-ros-cli/
    │       └── config.yaml            — GENERATED on every invocation, gitignored
    │                                     (the CLI's USER-scope config: container
    │                                     name + additional_image_keys. Lives here,
    │                                     not in scripts/.isaac-ros-cli/, so it is
    │                                     found in both activate passes — see
    │                                     "ISAAC_ROS_WS overloading")
    ├── .build_image_layers.yaml       — GENERATED on every invocation, gitignored
    │                                     (image_key_order, build contexts — see
    │                                     @architecture's "Layer discovery" section)
    ├── TEMPLATE_VERSION                — hand-maintained version string (template
    │                                     maintainer only — see "Template versioning"
    │                                     in doc/ISAAC_ROS_ENV.md)
    ├── entrypoint_additions/           — template-level container-startup scripts, fixed
    │                                     (NN-name.sh, prefixes 00-49 — see "Entrypoint additions")
    └── docker/
        ├── Dockerfile.orx             — generic infra packages, fixed
        └── Dockerfile.deploy          — standalone deploy image recipe
```

## Baked project identity

`scripts/docker/Dockerfile.orx` bakes `config/project.env`'s `PROJECT_NAME`
into the image as `$PROJECT_NAME` (exported from `/etc/bash.bashrc`, so it appears
in every interactive shell).


## The ORX package registry — apt/rosdep sources baked into the image

`scripts/docker/Dockerfile.orx` also wires the image up to the BAL-ORX rosdep
registry (`gitlab.uzh.ch/BAL-ORX/rosdep_registry`, project id `14021`), so
that a project's own `package.xml` can `<depend>` on an internal ORX package
and have the `rosdep install` further down that same layer resolve it. Two
kinds of source are added, both fetched anonymously (the registry is public
for reads):

- one rosdep yaml source — `rosdep-index/main/bal-orx.yaml`, mapping each
  rosdep key to its final `.deb` name; platform-independent.
- one apt source **per platform** — flat repositories at
  `<os_version>-<arch>/main/`. There are two: `noble-amd64` (this dev
  container) and `noble-arm64` (the Jetson/datahub). Both codenames are
  `noble` because JetPack's userspace for Isaac ROS 4.5 is Ubuntu 24.04 too,
  so the platforms are separated by architecture alone.

Both `deb` lines are added unconditionally on every platform. A flat repo has
no `binary-<arch>/` split, so each namespace serves a single `Packages` file
whose stanzas carry their own `Architecture:` field, and apt discards the ones
outside `APT::Architectures` — which keeps this layer arch-agnostic with no
`arch=` option and no Jetson-specific Dockerfile layer. The cost is that
`apt-get update`, and therefore the image build, fails on **every** platform if
**either** namespace's `Packages` 404s.

Publishing into the registry is a separate concern, handled by
`scripts/package_registry.sh` and documented in full in
`doc/ORX_PACKAGE_REGISTRY.md`; that script is standalone and is never invoked
by the image build.


## Entrypoint additions

The base Isaac ROS image ships `/usr/local/bin/scripts/workspace-entrypoint.sh`
(not part of this repo), which at container start loops over
`/usr/local/bin/scripts/entrypoint_additions/*.sh`: files whose name contains
`.user.` are run via `gosu ${USERNAME}` (as the container's non-root user),
everything else is `source`d as root. This template ships nothing into that
directory by default, but provides a mechanism to populate it from two
places, mirroring the `scripts/`-vs-`config/` split used everywhere else:

- `scripts/entrypoint_additions/` — template-level, fixed/generic (part of
  the never-hand-edited-per-project tree, like `Dockerfile.orx`). Reserves
  numeric filename prefixes `00`-`49`.
- `config/entrypoint_additions/` — project-level, hand-edited per project
  (like `Dockerfile.project`). Reserves numeric filename prefixes `50`-`99`.

`scripts/docker/Dockerfile.orx` `COPY`s both directories into
`/usr/local/bin/scripts/entrypoint_additions/` in the image — the same layer
that already reads `config/project.env` for the `PROJECT_NAME` bake above,
and one of only two Dockerfiles allowed to `COPY` repo files at all (C8).
Since the base image's loop scans that merged directory alphabetically with
no notion of "which source directory a file came from," determinism is
enforced entirely by naming convention and a pre-build check, not by the
merge itself:

- every file must match `NN-name.sh` (two-digit numeric prefix).
- `scripts/entrypoint_additions/` files must use `00`-`49`,
  `config/entrypoint_additions/` files must use `50`-`99` — so template
  scripts always run before project scripts, and order is otherwise fully
  explicit via the prefix.
- a basename must not appear in both directories (a Docker `COPY` from a
  second source directory silently overwrites a same-named file from the
  first, which would otherwise make the outcome depend on `COPY` order).

`scripts/lib/common.sh`'s `isaac_infra::check_entrypoint_additions` enforces
all three rules, aborting loudly on any violation, and is called identically
from `scripts/run_dev.sh` and `scripts/launch.sh` alongside the existing
`isaac_infra::discover_image_keys` call — see constraints C21-C23.

**Scope:** additions run in **both** the interactive dev container and the
standalone deploy image. The dev container reaches them via `isaac-ros
activate`'s `--entrypoint /usr/local/bin/scripts/workspace-entrypoint.sh`
(verified by reading `/usr/lib/isaac-ros-cli/run_dev.py`). The deploy image
reaches them because it is built `FROM` the `:dev` image — which already has
them baked in by `scripts/docker/Dockerfile.orx` — and names that same
`workspace-entrypoint.sh` as its own `ENTRYPOINT`. An addition must therefore
be safe to run headless and unprivileged, not just in an interactive shell.

## Two separate CLI config systems

The Isaac ROS CLI has two loaders that read different files for different
purposes. An agent MUST keep them in sync — though in this template, both are
now project-independent or generated, so "keeping in sync" mostly means "don't
touch them."

| File | Loader | Purpose | Key field |
|------|--------|---------|-----------|
| `scripts/.isaac-home/.config/isaac-ros-cli/config.yaml` | `config/loader.py` (USER scope, resolved from `$HOME`) | Runtime: container name + which keys to include in image name | `additional_image_keys` (generated — see "Layer discovery" below) |
| `scripts/.build_image_layers.yaml` | `build_image_layers.py` | Build-time: layer build sequence | `image_key_order` (generated, single dotted entry) |

The CLI config lives in the USER scope rather than the WORKSPACE scope
(`$ISAAC_ROS_WS/.isaac-ros-cli/config.yaml`) so that it resolves identically in
both activate passes — see "`ISAAC_ROS_WS` overloading". As of CLI 2.4.0 that
file is schema-validated by pydantic with `extra=forbid`
(`isaac_ros_cli/config/validator.py`), so an unknown or misspelled key is now a
hard error rather than being silently ignored.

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
`config/docker/Dockerfile.project`). Complex projects sometimes need one
more: a **vendor layer** — e.g. a ZED SDK Dockerfile that installs
arch-dependent packages via auxiliary scripts. This is a project-level
opt-in.

Hand-editing `.build_image_layers.yaml`/`.isaac_ros_common-config` per
project to support this would break the "scripts/ is immutable mechanism"
rule. Instead, vendor layers are **auto-discovered from what's on disk**, by
`scripts/lib/common.sh`'s `isaac_infra::discover_image_keys` (called once
per `run_dev.sh`/`launch.sh` invocation, before
`render_common_config`/`render_cli_config`/`render_build_image_layers`):

| Layer kind | Discovered from | Sort order | `context_overrides` |
|---|---|---|---|
| `isaac_ros`, `orx` | always present | first, fixed | `..`, `../..` (workspace root) |
| vendor | `config/docker/Dockerfile.<key>` (any key other than `project`) | alphabetical, before `project` | none set — defaults to `config/docker/` itself, so vendor Dockerfiles bring auxiliary assets (scripts, package lists) as siblings under `config/docker/`, not via the whole repo |
| `project` | always present | always last among `config/docker/` keys | `../..` (workspace root, needed for `COPY --parents src/**/package.xml`) |

Composed example for a project with one vendor layer: `isaac_ros.orx.zed.project`.

**A Dockerfile that lives inside a package under `src/` (e.g. a git
submodule's own compression-node Dockerfile) is brought in as a vendor
layer via a plain symlink**, not via separate discovery:
```bash
ln -s ../../src/<pkg>/docker/Dockerfile.<key> config/docker/Dockerfile.<key>
```
It is then indistinguishable from any other vendor layer above — same sort
order, same `config/docker/` build context (so any sibling assets that
Dockerfile `COPY`s must also be symlinked, or copied, into `config/docker/`).
Because `config/docker/` is one flat directory, two packages can't collide
on a key without the filesystem itself refusing the second symlink — no
separate collision check is needed.

**Removed in `TEMPLATE_VERSION` 0.2.0 — direct `src/*/docker/` discovery.**
Earlier template versions additionally auto-discovered
`src/*/docker/Dockerfile.<key>` directly (no symlink required), built after
`project` with the package's own directory as build context. This was
removed: third-party ROS packages vendored under `src/` (commonly as git
submodules) routinely ship their own unrelated `docker/` directory for their
own out-of-tree Docker workflows, and the `src/*/docker/Dockerfile.*` glob
could not distinguish that from an intentional layer for this template,
causing spurious or colliding image layers with no per-package opt-out. Any
project still relying on this must migrate affected package Dockerfiles to
the symlink pattern above after picking up this change.

To add a vendor layer: just drop the Dockerfile (or symlink) and its
auxiliary assets in `config/docker/` and re-run — nothing under `scripts/`
needs hand-editing.

## Why all three CLI config files are generated, not committed

`scripts/.isaac-home/.config/isaac-ros-cli/config.yaml`,
`scripts/.build_image_layers.yaml`, and
`scripts/.isaac_ros_common-config` are all fully derivable from what's on
disk (project name plus discovered layer keys). Rather than hand-edit
near-static files, `scripts/lib/common.sh`'s `isaac_infra::render_cli_config`,
`isaac_infra::render_build_image_layers`, and
`isaac_infra::render_common_config` regenerate them from
`config/project.env`'s `PROJECT_NAME` and the `IMAGE_KEY_ORDER`/
`IMAGE_CONTEXT_OVERRIDES` globals set by `isaac_infra::discover_image_keys`,
at the start of every `run_dev.sh`/`launch.sh` invocation. All three are
gitignored. An agent must never treat any of them as source of truth — read
`config/project.env`'s `PROJECT_NAME` for `container_name`
(`${PROJECT_NAME}_dev_container`), and read what's actually on disk under
`config/docker/` for the layer composition.

## Docker args loading — CLI limitation and workaround

`/usr/lib/isaac-ros-cli/run_dev.py` collects docker run flags from these
sources (read in order, Docker uses the **last** occurrence of any `-e KEY`):

```
Position 1 — $DOCKER_ARGS_FILE                   (always read — reliable)
Position 2 — ~/.isaac_ros_dev-dockerargs          (user-level, optional)
Position 3 — $ISAAC_ROS_WS/scripts/.isaac_ros_dev-dockerargs  OR
             /etc/isaac-ros-cli/.isaac_ros_dev-dockerargs     (fallback)
```

**Known CLI bug:** the CLI's modules interpret `ISAAC_ROS_WS` inconsistently —
see "`ISAAC_ROS_WS` overloading" below for the full picture, including the
bind-mount consequence, which is the serious one. For dockerargs specifically:

| Module | Expects `ISAAC_ROS_WS` to be | Constructs path |
|--------|------------------------------|-----------------|
| `run_dev.py` (dockerargs) | workspace root | `$ISAAC_ROS_WS/scripts/.isaac_ros_dev-dockerargs` |
| `isaac_ros_common_config_utils.py` (build config) | scripts dir | `$ISAAC_ROS_WS/../scripts/.build_image_layers.yaml` |

In the build pass `ISAAC_ROS_WS="${WORKSPACE}/scripts"`, so `run_dev.py`
constructs `${WORKSPACE}/scripts/scripts/.isaac_ros_dev-dockerargs` (double
`scripts/`), which does not exist. In the launch pass `ISAAC_ROS_WS="${WORKSPACE}"`,
so it constructs `${WORKSPACE}/scripts/.isaac_ros_dev-dockerargs` — a path this
template deliberately does not maintain (C11). Either way it falls back to
`/etc/isaac-ros-cli/.isaac_ros_dev-dockerargs` (which only mounts user home
directories — not our env vars), so the `$DOCKER_ARGS_FILE` workaround below is
what actually carries our flags in both passes.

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

## `ISAAC_ROS_WS` overloading — the two-pass activate split

**Verified CLI behaviour (read from isaac-ros-cli 2.4.0's own sources, and
re-executed offline against them — not speculation).** `ISAAC_ROS_WS` is the
only lever the CLI gives us, and it drives both the config lookups and the
container's bind-mount source. `ISAAC_DIR` is **not** a second lever:
`commands/activate/docker.py`'s `_get_isaac_ros_ws_from_environment()` returns
`$ISAAC_ROS_WS` in preference to `$ISAAC_DIR` and passes it to `run_dev.py` as
`--isaac-dir`, which in turn outranks `$ISAAC_DIR` in `run_dev.py`'s
`get_isaac_dir()`. Exporting `ISAAC_DIR` has no effect at all on 2.4.0+.

| Consumer | Path/use it derives | Needs `ISAAC_ROS_WS` to be |
|----------|--------------------|----------------------------|
| `config/loader.py` | `$ISAAC_ROS_WS/.isaac-ros-cli/config.yaml` (WORKSPACE scope) | *n/a — sidestepped, see below* |
| `isaac_ros_common_config_utils.py` | `$ISAAC_ROS_WS/../scripts/.build_image_layers.yaml` — its **only** candidate | `scripts/` |
| `build_image_layers.py` | `$ISAAC_ROS_WS/../scripts/.isaac_ros_common-config` **or** `$ISAAC_ROS_WS/scripts/.isaac_ros_common-config` | either |
| `run_dev.py` (mount) | `-v $ISAAC_ROS_WS:/workspaces/isaac_ros-dev` | **workspace root** |

CLI 2.3.0 preferred `$ISAAC_DIR` for the mount, so a single
`ISAAC_ROS_WS=WORKSPACE/scripts` satisfied everything. 2.4.0 inverted that
preference. Getting the last row wrong is not subtle: with `scripts/` mounted,
the container sees no `src/` and no `config/`, so `colcon build --base-paths src/`
builds nothing, the image's baked-in
`CYCLONEDDS_URI=/workspaces/isaac_ros-dev/config/cyclone_profile.xml` dangles,
and `launch.sh`'s `${WS}/scripts/build_package.sh` resolves to a doubled
`scripts/scripts/`. Every miss in the table is otherwise **silent**: a missed
`config.yaml` falls back to the stock `/usr/share/isaac-ros-cli/config.yaml`
(generic `isaac_ros_dev_container` name, no `orx`/`project` layers), a missed
`.build_image_layers.yaml` to `/etc/isaac-ros-cli/.build_image_layers.yaml`.

Rows 2 and 4 are mutually exclusive, so the work is split into **two separate
`isaac-ros activate` invocations** with different `ISAAC_ROS_WS` values. Both
stay entirely on the CLI's public flag surface — no importing `isaac_ros_cli`
Python modules, no invoking `/usr/lib/isaac-ros-cli/run_dev.py` directly:

| Pass | Helper (`scripts/lib/common.sh`) | Entry point | `ISAAC_ROS_WS` |
|------|----------------------------------|-------------|----------------|
| build | `isaac_infra::activate_build` | `isaac-ros activate --build-only` | `WORKSPACE/scripts` |
| launch | `isaac_infra::activate_start` | `isaac-ros activate --start-only` | `WORKSPACE` |

`--build-only`/`--start-only` (CLI 2.4.0+, hence
`isaac_infra::require_cli_version`) are what keep `activate` from doubling as
the launch, so every path through `scripts/run_dev.sh` falls through to a single
`activate_start` at the end.

Three things make the launch pass safe despite `ISAAC_ROS_WS` no longer pointing
at `scripts/`:

- **`config.yaml` is moved off the WORKSPACE scope entirely.**
  `isaac_infra::render_cli_config` writes it to the CLI's **USER** scope inside
  this project's isolated `$HOME`
  (`scripts/.isaac-home/.config/isaac-ros-cli/config.yaml`), which
  `config/loader.py` resolves from `$HOME` — a path this template already
  controls per project. Container name and image keys therefore resolve
  identically in both passes, independent of `ISAAC_ROS_WS`. Precedence is
  `READ_ONLY < SYSTEM < USER < WORKSPACE`, and nothing writes the WORKSPACE
  scope any more, so USER always wins over the stock defaults.
- **The `.build_image_layers.yaml` miss is harmless, verifiably.** `run_dev.py`
  reads exactly two things from it, and neither can differ for us:
  `image_key_order` feeds `get_build_order()`, whose output is discarded because
  `--use-cached-build-image` replaces the computed image name with `CACHED`
  outright; and `cache_from_registry_names` is `nvcr.io/nvidia/isaac/ros` in the
  stock file, identical to `CACHE_FROM_REGISTRY_NAMES`.
- **`.isaac_ros_common-config` is still found**, via the second candidate
  (`$ISAAC_ROS_WS/scripts/…`). This one genuinely matters: `resolve_target_image()`
  calls `get_image_name(..., include_hash=True)` **before** it honours
  `--use-cached-build-image`, and that `exit(1)`s if the layer Dockerfiles can't
  be resolved. They resolve because `build_image_layers.py` anchors relative
  `docker_search_dirs` to that file's own directory —
  `os.path.dirname(os.path.abspath(common_config_file))` — **not** to the process
  cwd and **not** to `--isaac-dir`. (`build_image_layers` is imported and called
  in-process by `run_dev.py`; it is not a subprocess and no `cwd=` is ever passed.
  Any claim that the build pass needs a particular cwd is incorrect.)

Both passes were executed offline against the extracted 2.4.0 modules and
produce identical `env_list`, identical `docker_search_dirs`, identical
Dockerfile resolution, and the identical image hash.

**Two `--build-only` hazards**, encoded as C10b/C10c:
- `--build-only` MUST NOT be combined with `--use-cached-build-image` —
  `ensure_image_available()` returns immediately in that case, so the build
  silently no-ops and leaves `CACHED` pointing at a stale image.
- `--mode start` resolves the target image *before* attaching, whereas the old
  `--mode run` attached first. Attaching to an already-running container
  therefore now also runs `check_docker_logins(..., fail_on_anon=True)`, so a
  machine with no working `nvcr.io` login fails where it previously attached.
  `scripts/launch.sh` is unaffected (it does its own `docker ps` check first).

## git-LFS false positive in the build pass — the `scripts/` mirror

**Verified by reading `/usr/lib/isaac-ros-cli/run_dev.py`, by bisecting git-lfs
releases against this repository, and by reproducing the failure end-to-end on
an affected host.** Symptom: `./run_dev_<SUFFIX>.sh` aborts during the build
pass with

```
LFS file src/atracsys/lib/aarch64/libSmartLogger64.a is missing.
Please run `git lfs pull` after installing git-lfs.
```

on a checkout where the LFS objects are fully present and correctly smudged
(`file` reports real ELF binaries, and `git lfs ls-files` run from the
workspace root marks every entry `*`). `git lfs pull` changes nothing, because
nothing is actually missing.

**Two independent bugs must line up.** Neither is sufficient alone, which is
why this reproduces on some machines and not others:

| # | Bug | Where |
|---|-----|-------|
| 1 | `git lfs ls-files` prints repo-root-relative paths but computes each entry's `*`/`-` presence marker with a bare `stat()` resolved against the **process cwd**. Run from a subdirectory every stat misses, so every file is reported `-` ("pointer only") even when the object is checked out. | git-lfs **≤ 3.4.x**; fixed in 3.5.0 |
| 2 | `check_lfs_files(isaac_dir)` runs `git lfs ls-files` with `cwd=isaac_dir`, then does `os.path.exists(os.path.join(isaac_dir, path))` on the root-relative paths it printed. The build pass pins `ISAAC_ROS_WS=WORKSPACE/scripts` (see "`ISAAC_ROS_WS` overloading" above), so the join yields `WORKSPACE/scripts/src/…` instead of `WORKSPACE/src/…`. | isaac-ros-cli 2.4.0 `run_dev.py` |

Bug 2's join sits behind an `if "-" in line.split()[1]` gate that only bug 1
opens; bug 1's bogus marker is otherwise only used to build a path that would
have resolved anyway. Together the CLI `exit(1)`s on an intact tree. A
`git lfs status` entry for the file suppresses the check independently, so a
repo with unpushed LFS objects also silently escapes it — another reason the
failure looks machine-specific.

**Version split (bisected on this repository, from `scripts/`, real content on
disk):**

| git-lfs | marker from `scripts/` | Ships with |
|---------|------------------------|------------|
| 3.4.1 | `-` (wrong) | **Ubuntu 24.04 noble `universe`** — so stock Jetson/JetPack hosts |
| 3.5.1, 3.6.0, 3.6.1, 3.7.1 | `*` (correct) | packagecloud / upstream releases |

Upgrading git-lfs to ≥ 3.5.0 also resolves it, but the template must not
*depend* on that: the affected version is the distro default on the exact
platform this environment targets.

**Workaround — `isaac_infra::mirror_workspace_for_lfs_check`.** Before the
build pass, symlink each LFS-bearing top-level workspace directory into
`scripts/` (`scripts/src -> ../src`), so bug 2's join lands on the real file
whatever marker bug 1 produced. `isaac_infra::activate_build` calls
`isaac_infra::unmirror_workspace_for_lfs_check` as soon as the CLI returns —
capturing its exit status first, so the cleanup runs on failure too — leaving
the symlinks out of the tree's steady state.

Three properties of that helper are deliberate, not incidental:

- **Scoped to LFS-bearing directories**, derived from `git lfs ls-files` run
  from the workspace **root** (where the marker is irrelevant and the paths are
  correct on every git-lfs version), not from a blanket glob of `WORKSPACE/*/`.
  A blanket glob would also mirror `build/`, `install/` and `log/`, and those
  would show up as untracked: a `.gitignore` rule ending in `/` matches only a
  real directory, never a symlink to one. On this repository the scoped form
  produces exactly one link, `scripts/src`.
- **Never clobbers a real path.** It refreshes an existing symlink (repointing
  a stale or dangling one), creates a missing one, and skips anything that is a
  real file or directory in `scripts/`.
- **Returns 0 explicitly**, and no-ops cleanly when git-lfs is absent or the
  workspace is not a git repository. `scripts/run_dev.sh` runs under
  `set -euo pipefail`, where a loop whose final body command is a false test
  would otherwise abort the caller.

The mirror is irrelevant to the Docker build context — layer contexts are
anchored at `WORKSPACE` via `context_overrides`, and `Dockerfile.orx`'s
`COPY --parents src/**/package.xml` globs from the context root, not through
`scripts/src`. Only the build pass needs it: the launch pass already sets
`ISAAC_ROS_WS=WORKSPACE`, so its `check_lfs_files` join is correct.

## Host `$HOME` isolation — CLI bashrc/dotfile leak workaround

**Verified CLI behaviour (read from `/usr/lib/isaac-ros-cli/run_dev.py`):**
`get_docker_args()` unconditionally computes `home_path =
os.path.expanduser('~')` and bind-mounts `$home_path/.Xauthority` into
`/home/admin/.Xauthority` inside the container, plus — via
`get_existing_bash_configs()` — every one of `.bashrc`, `.bash_profile`,
`.profile`, `.dircolors` that exists under `$home_path`, each mounted
**read-only at the identical container path** (e.g. `~/.bashrc` →
`/home/admin/.bashrc`). This is hardcoded with no opt-out flag. Combined with
the base image's `workspace-entrypoint.sh` (which appends
`source /opt/ros/${ROS_DISTRO}/setup.bash` to `~/.bashrc` on every container
start), the net effect is that the *host* user's real `~/.bashrc` — aliases,
prompt customizations, tool hooks, all of it — gets sourced by every
interactive shell inside the container.

**Two workarounds that do NOT work, and why:**
- Adding a competing `-v .../.bashrc:/home/admin/.bashrc` to
  `config/dockerargs` — Docker rejects a second `-v` for the same target with
  `Error response from daemon: Duplicate mount point`, so `file_args` (loaded
  after the hardcoded ones in `run_dev.py`'s `docker_args` list, see "Docker
  args loading" above) can't override it.
- Removing/replacing `/home/admin/.bashrc` from inside the container (e.g.
  via an `scripts/entrypoint_additions/` script) — it's an active bind mount,
  so `rm` on it fails with `Resource busy` even with write access to the
  containing directory.

**Actual workaround — isolate `$HOME` for the subprocess only.** Since
`os.path.expanduser('~')` resolves via the `$HOME` env var, `run_dev.sh` and
`launch.sh` export `HOME` to a dedicated, empty directory
(`scripts/.isaac-home/`, created by `scripts/lib/common.sh`'s
`isaac_infra::isolated_home`) for the remainder of the script, scoped around
the `isaac-ros activate` call(s). With no `.bashrc`/`.bash_profile`/`.profile`/
`.dircolors` present there, `get_existing_bash_configs()` finds nothing to
mount, and the container's `/home/admin/.bashrc` stays the image's own
default — `workspace-entrypoint.sh`'s append then actually succeeds too,
since the file is no longer read-only.

`isaac_infra::isolated_home` also `touch`es a placeholder
`.isaac-home/.Xauthority` so the unconditional `$HOME/.Xauthority` mount has
something to bind to; this template's X11 forwarding does not actually depend
on it — `isaac_infra::setup_xauth` maintains its own `/tmp/.docker.xauth`
(mounted via `config/dockerargs`, `-e XAUTHORITY=/tmp/.docker.xauth`), fully
independent of `$HOME`. This is also why the `HOME` override in both scripts
is placed **after** the `isaac_infra::setup_xauth` call — that function reads
the real `~/.Xauthority` via `xauth nlist` and must run before `$HOME`
changes.

## Known CLI bugs/noise during image builds

The build log for `--rebuild`/`activate --build-local` prints several
errors/warnings that look alarming but do not fail the build. Verified by
reading `/usr/lib/isaac-ros-cli/build_image_layers.py`,
`/usr/lib/isaac-ros-cli/run_dev.py`, and
`/usr/lib/python3/dist-packages/isaac_ros_cli/commands/activate/docker.py`
directly (this template's installed CLI version) — not speculation.

| # | Symptom | Root cause | Template-fixable? |
|---|---|---|---|
| 1 | `Error response from daemon: failed to resolve reference "nvcr.io/nvidia/isaac/ros:<keys>_<hash>-amd64": not found` | `run_dev.py`'s `make_docker_image_available()` unconditionally `docker pull`s the **fully composed** project image tag from nvcr.io before falling back to a local build. Custom per-project hashed image names are never published to NVIDIA's registry, so this always misses. Hardcoded, no opt-out flag. | No |
| 2 | `Get "https://nvcr.io/v2/nvidia/isaac/ros/<keys>_<hash>-amd64/manifests/latest": unknown: NAME_INVALID: Incorrect Repository Format` (one per layer, **including the plain official `isaac_ros` layer alone**) | `build_image_layers.py`'s `generate_bake_dict()` always builds each layer's cache-check tag as `{cache_from_registry}/{target_name}-{arch}:latest`. Our `cache_from_registry_names` entry `nvcr.io/nvidia/isaac/ros` is already at NGC's max 3-segment repo-path depth (`org/team/repo`); appending any further layer-name segment makes an invalid 4-segment path, which NGC rejects. This reproduces for every layer regardless of project, so it is a structural mismatch in the CLI's own default, not something specific to this template's custom keys. | No — see "If we add our own registry" below |
| 3 | `Your build is requesting privileges for following possibly insecure capabilities: - Read access to path /etc/isaac-ros-cli` (buildx warning, suggests `--allow=fs.read=/etc/isaac-ros-cli`) | `build_image_layers.py` invokes `docker buildx bake` as a hardcoded string with no `--allow` parameterization. `/etc/isaac-ros-cli/docker` is the CLI's own real, system-installed vendor-layer directory (`Dockerfile.zed`, `Dockerfile.noble`, …) needed by `CONFIG_DOCKER_SEARCH_DIRS` — not a misconfiguration on our side, just unavoidable noise whenever a vendor layer search dir resolves outside the build context. | No |

**If we ever add our own registry to `cache_from_registry_names`:** this is
the natural next step for bug #2 above, since a non-`nvcr.io` registry isn't
bound by NGC's 3-segment path-depth limit. Two things to verify before doing
so, both in `CACHE_FROM_REGISTRY_NAMES` (`scripts/lib/common.sh`):
- `check_docker_logins()` (`build_image_layers.py`) tries each registry in
  list order and **returns the first one that logs in successfully** — so if
  our own registry is prepended before `nvcr.io/nvidia/isaac/ros`, it becomes
  the sole registry used for *all* layers' cache-check tags, including the
  official `isaac_ros` base layer (which our registry will never have cached
  — that's fine, just another harmless miss, now with a clean "not found"
  instead of `NAME_INVALID`).
- That same function is called with `fail_on_anon=True`: if **no** registry
  in the list logs in successfully, it raises and aborts the whole build.
  `docker login <our-registry>` must therefore already succeed on every
  machine this template runs on (CI and every dev's workstation) before
  switching — there's no fallback path if it doesn't.
- Whichever registry is used this way is purely an opportunistic per-layer
  build-cache lookup (`docker manifest inspect`) — it does **not** change
  where `DEV_IMAGE`/`CACHED_LOCAL` are pulled from; that's a separate,
  unrelated mechanism in `scripts/run_dev.sh`/`scripts/lib/common.sh`.

## Build failures are invisible to the caller — the `$CACHED` probe

The bugs tabulated above are noise that does not fail the build. This one is
the opposite: a build that genuinely failed is reported to the caller as a
success.

`commands/activate/docker.py`'s `activate_docker()` delegates to `run_dev.py`
with `subprocess.run(cmd, check=False)` and returns `None`, so **`isaac-ros
activate` always exits 0** — even though `run_dev.py` itself exits 1 on a
failed build (`Error: Failed to build or pull image ...`). `set -euo pipefail`
in `scripts/run_dev.sh` cannot see it. There is no flag to turn this off, and
reading the status any other way would mean invoking `run_dev.py` directly,
which C10a forbids.

Left unhandled this is not merely a missing error message. On the failure path
`run_dev.py` exits *before* touching the machine-global `$CACHED` tag, so
`$CACHED` still names whatever image the last **successful** build on this host
produced — quite possibly a different project's. `scripts/run_dev.sh` would
then tag that foreign image as this project's `CACHED_LOCAL` and `DEV_IMAGE`
and start a container from it, and the only symptom the user gets is the baked
`$PROJECT_NAME` (see "Baked project identity") naming someone else's project.

**The probe.** `$CACHED` is also the signal that recovers the real status.
Every success path in `run_dev.py`'s `ensure_image_available()` runs through
`make_docker_image_available()`, which does `docker rmi $CACHED` and then
`docker tag <resolved image> $CACHED`; the failure path does neither. So
`isaac_infra::activate_build` clears `$CACHED` itself before the CLI call, and
treats its absence afterwards as the build having failed.

Two things this deliberately does *not* do:

- **It does not compare `$CACHED`'s image ID across the build.** A fully
  cache-hit rebuild legitimately reproduces the previous image ID, so an
  unchanged ID cannot be read as failure.
- **It does not assume the clear succeeded.** `docker rmi` on a tag fails if it
  is the image's last reference and a container still holds it. If `$CACHED`
  survives the clear, the probe would report a false success on the next
  failed build, so `activate_build` re-inspects, warns that detection is
  degraded for this run, and skips the check rather than reporting a build
  failure that did not happen.

Clearing `$CACHED` is safe: it is a transient stamp, never an authoritative
reference (`isaac_infra::stamp_global_cache` rewrites it before every launch,
`run_dev.py` rewrites it on every successful build), the image it names is
owned by some project's `CACHED_LOCAL`/`DEV_IMAGE` tags which removing one tag
does not touch, and Docker's layer cache is keyed by content rather than by
this tag, so the following rebuild is no slower.

**The launch pass has the same hole, and is left alone.** `isaac-ros activate
--start-only` swallows its status identically, but `isaac_infra::activate_start
--exec` replaces the shell, so there is no "afterwards" in which to probe, and
the failure mode is benign by comparison — no container starts and `run_dev.py`
prints its own error. `scripts/launch.sh`, which does not use `--exec`, catches
it anyway: the `docker exec` that follows fails on the missing container.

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
| Entrypoint | The base image's `/usr/local/bin/scripts/workspace-entrypoint.sh`, inherited from `:dev`. The `CMD` sources `install/setup.bash` and execs `ros2 launch ${LAUNCH_PKG} ${LAUNCH_FILE}`. |
| Runtime flags NOT baked in | `--privileged`, the udev volume mount — these are `docker run` flags, can't be image properties. Documented as required flags for the consumer. |


# @operations

## Operation: start the dev container

```bash
./run_dev_orx.sh
```

### What happens (in order)

1. Sources `config/project.env` to get `REGISTRY` and `PROJECT_NAME`.
2. Calls `isaac_infra::render_cli_config` to regenerate the CLI's USER-scope
   `scripts/.isaac-home/.config/isaac-ros-cli/config.yaml` (and delete any
   pre-0.3.0 `scripts/.isaac-ros-cli/config.yaml`, which would otherwise outrank
   it during the build pass).
3. Builds a temp `$DOCKER_ARGS_FILE` via `isaac_infra::build_docker_args_file`:
   - Reads `config/dockerargs` (strips comments/blanks) and appends all lines.
   - Appends `-e CYCLONEDDS_URI=...` (resolved from `CYCLONEDDS_PROFILE` or `config/cyclone_profile.xml`).
4. Checks for `CACHED_LOCAL` (`cached_isaac_run_dev_image_local_${PROJECT_NAME}:latest`) locally.
   - If found → skip to step 6.
   - If not found → attempt `docker pull ${REGISTRY}/${PROJECT_NAME}:dev`.
     - If pull succeeds → `docker tag` it as `CACHED_LOCAL` → skip to step 6.
     - If pull fails → build locally (step 5 `--rebuild` path).
5. `--rebuild` flag or pull failure: runs `isaac_infra::activate_build
   --build-local` (i.e. `isaac-ros activate --build-only --build-local` with
   `ISAAC_ROS_WS=WORKSPACE/scripts`) — builds *without* starting a container,
   then falls through to step 6. Tags result as both `CACHED_LOCAL` and
   `DEV_IMAGE`. Then runs GC: removes all
   `nvcr.io/nvidia/isaac/ros[:/]*-amd64*` images whose ID no longer
   matches the freshly built cache (stale rebuilds).
6. Consistency guard (`isaac_infra::consistency_guard`): compares `CACHED_LOCAL`
   to `DEV_IMAGE` by image ID. If they differ (e.g. CI pushed a newer image),
   repoints `CACHED_LOCAL` to `DEV_IMAGE` — instant, no network.
7. Stamps the global tag (`isaac_infra::stamp_global_cache`) — the only moment
   the global tag is written, minimising the race window.
8. Runs `isaac_infra::activate_start --exec --use-cached-build-image` (i.e.
   `isaac-ros activate --start-only` with `ISAAC_ROS_WS=WORKSPACE`) with
   `DOCKER_ARGS_FILE` set → drops user into container shell at
   `/workspaces/isaac_ros-dev`, which is the **workspace root** bind-mounted.
   See "`ISAAC_ROS_WS` overloading" for why this pass needs a different
   `ISAAC_ROS_WS` than step 5.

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
4. Do NOT add a `COPY`/`rosdep install` pair here — `scripts/docker/Dockerfile.orx`
   already resolves every `src/**/package.xml` dependency one layer down, and
   C3/C8 reserve both to that layer.

```dockerfile
ARG BASE_IMAGE
FROM ${BASE_IMAGE}

# Add any project-specific apt packages here, e.g.:
# RUN apt-get update && apt-get install -y --no-install-recommends \
#     ros-jazzy-my-dep \
#     && rm -rf /var/lib/apt/lists/*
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
`deploy.sh`, `doctor.sh`, `package_registry.sh`, `lib/common.sh`,
`lib/registry.sh`, `docker/Dockerfile.orx`,
`docker/Dockerfile.deploy`, `TEMPLATE_VERSION`) ships with the template
unmodified — note `.isaac_ros_common-config`,
`.build_image_layers.yaml`, and `.isaac-ros-cli/config.yaml` are all
generated artifacts (see @architecture's "Layer discovery"), so they aren't
part of this check. If any of these need to change to support a new
project, that is a sign the change belongs in `config/` instead — stop and
reconsider before editing `scripts/`.

## Step 10 (optional) — Add a vendor layer

Only needed for complex projects. No edits to `scripts/` required — vendor
layers are picked up automatically by `isaac_infra::discover_image_keys` on
the next `run_dev_<SUFFIX>.sh`/`launch_<SUFFIX>.sh` invocation.

- Add `config/docker/Dockerfile.<key>` (e.g. ZED SDK), plus any auxiliary
  assets it needs as siblings under `config/docker/` (its build context
  defaults to `config/docker/` itself, not the workspace root).
- If the Dockerfile actually lives inside a package under `src/` (e.g. a git
  submodule ships its own compression-node Dockerfile), do NOT rely on any
  `src/*/docker/` auto-discovery — there is none. Instead symlink it in:
  `ln -s ../../src/<pkg>/docker/Dockerfile.<key> config/docker/Dockerfile.<key>`.
  Any sibling assets that Dockerfile `COPY`s must also be symlinked (or
  copied) into `config/docker/`, since build context stays `config/docker/`
  itself.

After adding either, run `./run_dev_<SUFFIX>.sh --rebuild` and confirm the new
key appears in `scripts/.build_image_layers.yaml`'s `image_key_order` and
the generated CLI config's `additional_image_keys`.


# @constraints

These MUST hold at all times. Any agent modifying this environment MUST verify
each constraint after making changes.

| ID | Constraint |
|----|-----------|
| C1 | `CYCLONEDDS_URI` MUST NOT appear in `config/dockerargs`. |
| C2 | `ros-jazzy-rmw-cyclonedds-cpp` MUST be installed in `scripts/docker/Dockerfile.orx`, not in `config/docker/Dockerfile.project`. |
| C3 | `rosdep install` MUST NOT be called outside of `scripts/docker/Dockerfile.orx` and `scripts/docker/Dockerfile.deploy`. |
| C4 | `colcon build` MUST NOT be called inside any Dockerfile **except** `scripts/docker/Dockerfile.deploy` (the standalone deploy image is the one deliberate exception — it bakes a full build into the image). |
| C5 | `additional_image_keys` (generated `scripts/.isaac-home/.config/isaac-ros-cli/config.yaml`) MUST equal, in the same order, the dot-sequence in `scripts/.build_image_layers.yaml`'s single `image_key_order` entry (minus the leading `isaac_ros` key, which is implicit/base and never listed in `additional_image_keys`). Both MUST be produced by a single call to `isaac_infra::discover_image_keys` — never hand-listed separately. |
| C6 | The `context_overrides` entries for `isaac_ros`, `orx`, and `project` MUST resolve to the workspace root. Auto-discovered vendor keys (`config/docker/Dockerfile.<key>`, including symlinks into `src/<pkg>/docker/`) MUST NOT get an explicit override (so they default to `config/docker/` as context). |
| C7 | `.dockerignore` MUST exclude `build/`, `install/`, `log/`, `.git/`. |
| C8 | No repo files should be `COPY`-ed in `config/docker/Dockerfile.project`. (`scripts/docker/Dockerfile.orx` and `scripts/docker/Dockerfile.deploy` are the deliberate exceptions — they `COPY` from `config/` and `src/` respecitvely.) |
| C9 | Nothing under `scripts/` is hand-edited per project, with exactly one exception: `scripts/TEMPLATE_VERSION`, bumped only by the template repo's own maintainer, never by a project that forked/merged from it — see `scripts/NOEDIT.md` and "Template versioning" in `doc/ISAAC_ROS_ENV.md`. |
| C10 | The build pass MUST set `ISAAC_ROS_WS=WORKSPACE/scripts` (required by `isaac_ros_common_config_utils.py`, whose only candidate is `$ISAAC_ROS_WS/../scripts/.build_image_layers.yaml`) and the launch pass MUST set `ISAAC_ROS_WS=WORKSPACE` (the CLI derives the `/workspaces/isaac_ros-dev` bind-mount source from it). Both MUST go through `isaac_infra::activate_build`/`isaac_infra::activate_start` rather than calling `isaac-ros activate` inline, and `ISAAC_DIR` MUST NOT be relied on — CLI 2.4.0+ ignores it. See "`ISAAC_ROS_WS` overloading". |
| C10a | Build and launch MUST stay separate `isaac-ros activate` invocations: build with `--build-only`, never letting `activate` double as the launch. Both MUST use only public `isaac-ros activate` flags — no importing `isaac_ros_cli` Python modules and no invoking `/usr/lib/isaac-ros-cli/run_dev.py` directly, both of which are private surfaces that changed shape between CLI 2.3.0 and 2.4.0. |
| C10b | `--build-only` MUST NOT be combined with `--use-cached-build-image` — `run_dev.py`'s `ensure_image_available()` returns immediately in that case, so the build silently no-ops and leaves `CACHED` stale. |
| C10c | `scripts/run_dev.sh` and `scripts/launch.sh` MUST call `isaac_infra::require_cli_version` before any activate call: `--build-only`/`--start-only` need isaac-ros-cli >= 2.4.0, and without the guard an older CLI fails with an opaque click usage error. |
| C10d | `isaac_infra::activate_build` MUST call `isaac_infra::mirror_workspace_for_lfs_check` before `isaac-ros activate` and `isaac_infra::unmirror_workspace_for_lfs_check` after it, preserving the CLI's exit status across the cleanup. The set of mirrored directories MUST be derived from `git lfs ls-files` run from the workspace **root** — never from a blanket `WORKSPACE/*/` glob, which would also mirror `build/`/`install/`/`log/` as symlinks that no `.gitignore` rule ending in `/` can match. Every mirrored directory MUST have a matching `scripts/<dir>` line in `.gitignore` (cleanup makes them transient, but an interrupted build leaves them behind). See "git-LFS false positive in the build pass". |
| C10e | `isaac_infra::activate_build` MUST NOT treat `isaac-ros activate`'s exit status as the build's verdict — the CLI swallows it and always exits 0 (see "Build failures are invisible to the caller"). It MUST instead clear the global `CACHED` tag before the CLI call and verify the tag exists afterwards, returning non-zero when it does not, so that callers under `set -e` abort. A failed build MUST NOT reach any `docker tag "${CACHED}" ...` in `scripts/run_dev.sh`, which would stamp another project's image as this project's `CACHED_LOCAL`/`DEV_IMAGE`. |
| C11 | `config/dockerargs` MUST be read by `scripts/run_dev.sh`/`scripts/launch.sh` (via `scripts/lib/common.sh`'s `isaac_infra::build_docker_args_file`) and injected into `$DOCKER_ARGS_FILE` — never rely on the CLI to find a `scripts/.isaac_ros_dev-dockerargs` file, which this template does not maintain. |
| C12 | The `CACHED_LOCAL`/global-tag-stamping logic MUST be implemented once in `scripts/lib/common.sh` (`isaac_infra::set_image_vars`, `isaac_infra::consistency_guard`, `isaac_infra::stamp_global_cache`) and used identically by both `scripts/run_dev.sh` and `scripts/launch.sh` — not duplicated inline. |
| C13 | `scripts/.isaac-home/.config/isaac-ros-cli/config.yaml`, `scripts/.build_image_layers.yaml`, and `scripts/.isaac_ros_common-config` MUST all be generated artifacts (via `isaac_infra::render_cli_config`, `isaac_infra::render_build_image_layers`, and `isaac_infra::render_common_config` respectively), gitignored, never committed with project-specific content. |
| C14 | `scripts/docker/Dockerfile.deploy` MUST NOT be referenced by `scripts/.build_image_layers.yaml` or any `isaac-ros activate` invocation — it is built exclusively via plain `docker build`/buildx in `scripts/deploy.sh`, fully decoupled from the isaac-ros CLI. |
| C15 | `LAUNCH_PKG` and `LAUNCH_FILE` MUST be passed as both `ARG` and `ENV` in `scripts/docker/Dockerfile.deploy` so they have build-time defaults from `config/project.env` and remain overridable via `docker run -e`. |
| C16 | `image_key_order` in `scripts/.build_image_layers.yaml` MUST contain exactly one list entry (a dot-joined compound string) — the isaac-ros CLI silently ignores any entry beyond the first. |
| C18 | `scripts/CONFIG_DOCKER_SEARCH_DIRS` entries written by `isaac_infra::render_common_config` MUST be a fixed, literal list of directory paths, never a wildcard/glob pattern (e.g. never `src/*/docker`) — the installed isaac-ros-cli's `resolve_dockerfiles()` checks each entry with a literal file existence test and does not glob-expand. There is deliberately no `src/*/docker/` auto-discovery to search — see @architecture's "Layer discovery" section. |
| C19 | `scripts/TEMPLATE_VERSION` MUST exist, contain a single semver-shaped line, and be bumped only by the template repo's own maintainer in the same commit as the mechanism change it describes — never by a downstream project, and never accompanied by a changelog file (git history on the template's `main` is the source of truth for *why*; the file only records *that* and *how much*). |
| C20 | `scripts/run_dev.sh` and `scripts/launch.sh` MUST export `HOME` to `isaac_infra::isolated_home`'s directory before every `isaac-ros activate` call, and MUST do so only after any `isaac_infra::setup_xauth` call in the same script (which needs the real host `$HOME`) — see "Host `$HOME` isolation" in @architecture. `scripts/.isaac-home/` MUST be gitignored. |
| C21 | Every `*.sh` file in `scripts/entrypoint_additions/` or `config/entrypoint_additions/` MUST match `NN-name.sh` (a two-digit numeric prefix). |
| C22 | `scripts/entrypoint_additions/` files MUST use prefix `00`-`49`; `config/entrypoint_additions/` files MUST use prefix `50`-`99` — so template scripts always run before project scripts once merged into one directory. |
| C23 | No basename may appear in both `scripts/entrypoint_additions/` and `config/entrypoint_additions/` (a `COPY` from the second source directory would silently overwrite a same-named file from the first). C21-C23 are all enforced by `scripts/lib/common.sh`'s `isaac_infra::check_entrypoint_additions`, called identically from `scripts/run_dev.sh` and `scripts/launch.sh` (same C12-style centralization requirement). |


# @validation

Run after completing setup, and after any modification to the template:

```bash
./scripts/doctor.sh          # every structural and constraint check
./scripts/doctor.sh --env    # plus advisory checks on this machine
./scripts/doctor.sh --list   # what it checks, without running anything
./scripts/doctor.sh --quiet  # failures only
```

Exit status is 0 when every check passed and 1 when any failed. `skip` and
`warn` never affect it, so this is safe to run in CI or from a git hook.

`scripts/doctor.sh` is the executable form of this section. These checks used
to live here as a shell block that had to be copied into a terminal by hand —
so nobody ran it, and it drifted from the code it was meant to police (it
checked for a file deleted three versions earlier, and never checked C2, C3,
C4, C6, C7, C8, C15, C22 or C23 at all). The @constraints table above remains
the specification; `doctor.sh` is its enforcement.

**The coverage rule.** Every `C<n>` row in @constraints MUST have a matching
`check_C<n>` function in `scripts/doctor.sh`, and every `check_C<n>` MUST have
a row. `doctor.sh`'s own `coverage` check fails if either side is missing, so
a constraint cannot be documented without a test, and a test cannot outlive
the constraint it enforces. This is what keeps @constraints and the checks
from drifting apart again.

Two groups of checks cannot be purely mechanical, and say so when they run:

| Check | Why it reports `skip` |
|-------|----------------------|
| C9 | A downstream property. After a template sync, verify by hand with `git diff template/main -- scripts/`. |
| C5, C6, C14, C16 | These compare generated artifacts, so they stay skipped until `./run_dev_<SUFFIX>.sh` has been run once. |
