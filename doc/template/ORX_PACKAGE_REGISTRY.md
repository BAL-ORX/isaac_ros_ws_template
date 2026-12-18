# ORX package registry

> **Audience:** anyone releasing a ROS package for other BAL-ORX projects to
> depend on. To use a released package, you only need to add it to your
> `package.xml` and rebuild the image (see [README](README.md#dependencies)).

The BAL-ORX registry (`gitlab.uzh.ch/BAL-ORX/rosdep_registry`, project ID
`14021`) distributes internal ROS packages as `.deb`s.
`scripts/package_registry.sh` releases, builds and publishes them, and every
project's image build installs them through `rosdep`.

## Quick start

Run these commands on a machine with ROS 2 Lyrical, such as the dev container.
`<pkg_dir>` is the package's directory, and the `.deb` is written to its parent
directory:

```bash
./scripts/package_registry.sh --setup               # once per machine: bloom, dpkg-dev, ...
./scripts/package_registry.sh release src/<pkg>     # bump version, update CHANGELOG.rst, commit, tag
./scripts/package_registry.sh build src/<pkg>       # generate and build the .deb
DEPLOY_TOKEN=<name>:<token> ./scripts/package_registry.sh publish src/*.deb
```

The script sources `lib/registry.sh` from its own directory. Call it by its
path in a template checkout rather than copying it elsewhere.

## Layout

GitLab's Debian registry is disabled on the UZH instance. The registry is
therefore a flat apt repository inside GitLab's Generic Package Registry: the
`.deb`s plus hand-built `Packages`, `Packages.gz` and `Release` files. Anyone
can read it without a token. Writing requires a `DEPLOY_TOKEN` with the
`write_package_registry` scope on the `rosdep_registry` project.

| Namespace | Holds | Used by |
| --- | --- | --- |
| `generic/lyrical-noble-amd64/main/` | amd64 `.deb`s and their apt index | x86-64 workstations |
| `generic/lyrical-noble-arm64/main/` | arm64 `.deb`s and their apt index | Jetson (the datahub) |
| `generic/rosdep-index/main/bal-orx-lyrical.yaml` | rosdep key → `.deb` name, for all platforms | `rosdep` everywhere |

Each namespace is `<distro>-<os_version>-<arch>`, and each ROS distro has its
own `bal-orx-<distro>.yaml`. Both platforms run Ubuntu 24.04 `noble`, which is
also the JetPack 7.2 userspace for Isaac ROS 5.1, so the two Lyrical pools
differ only in architecture. Jazzy runs on `noble` too, which is why the distro
is part of every name: rosdep's format has no distro level, so one shared file
could map a key to either `ros-jazzy-orx-*` or `ros-lyrical-orx-*`, not both.

Projects on template 0.7 (Isaac ROS 4.5, Jazzy) still read the older
`noble-<arch>` namespaces and `bal-orx.yaml`. Nothing in 1.0 writes to them.

### One rosdep entry for both architectures

rosdep's format nests apt package names under `<os_name>/<os_version>` and has
no architecture level:

```yaml
atracsys_msgs:
  ubuntu:
    noble:
      apt:
        packages:
        - ros-lyrical-orx-atracsys-msgs
```

This works because the package *name* is the same on both architectures. Only
the `.deb` filename and the `Architecture:` field differ, and apt picks the
right binary from each platform's pool. Two consequences follow:

- **Publishing for one architecture advertises the package on both.** Suppose a
  package exists only in `lyrical-noble-amd64`. rosdep on the Jetson still
  resolves it, and `apt-get install` then fails with "has no installation
  candidate". The tooling does not keep the pools in step, so this is a manual
  job (see
  [Checking that both pools match](#checking-that-both-pools-match)).
- **Publishes from the two platforms race on `bal-orx-<distro>.yaml`.** Run only one
  publish at a time, including across platforms.

### How images consume it

`scripts/docker/Dockerfile.orx` adds `bal-orx-${ROS_DISTRO}.yaml` to rosdep's
sources. It then mirrors the namespace for the build platform (chosen by
`${ROS_DISTRO}` and `dpkg --print-architecture`) into `/opt/orx-repo`, which apt
reads as a local `file:` source. A namespace with no published `Packages` file
yet is mirrored as an empty repository, and `rosdep install` then names any
package it cannot find. Never delete or rename a namespace that is in use.

The mirror works around a GitLab bug. UZH's GitLab redirects registry downloads
to object storage with a `Last-Modified: 0` header. apt rejects that header
(`Unknown date format Bad header data`), yet `apt-get update` still exits 0, so
the build only fails later at `rosdep install` with
`Unable to locate package ros-lyrical-orx-*`. curl accepts the header. Once the
server is fixed, `Dockerfile.orx` can return to a plain `deb https://...`
source.

The mirror shares a Docker layer with `rosdep install`, keyed on the
`src/**/package.xml` files. A package published after an image was built
reaches that image only when the layer rebuilds, i.e. after a `package.xml`
changes.

## Commands

### `release`

```text
./scripts/package_registry.sh release <pkg_dir> [--bump major|minor|patch | --version X.Y.Z] [--push]
```

Runs `catkin_generate_changelog` and `catkin_prepare_release`, interactively.
It updates `CHANGELOG.rst` from the git log (with `--all` on the first
release), then pauses so you can clean up the `Forthcoming` section before it
commits the changelog. `catkin_prepare_release` then asks you to confirm, bumps
`<version>` in `package.xml` (by default `--bump patch`), commits and tags. It
pushes only with `--push`. Otherwise, push yourself with
`git push --follow-tags`. `<pkg_dir>` must be the root of the package's git
repository.

Run it once per version, on any host. Every platform then builds from the same
tag.

### `build`

```text
./scripts/package_registry.sh build <pkg_dir>
```

Runs `bloom-generate rosdebian`, renames the package (see
[Package naming](#package-naming)) and builds it with
`fakeroot debian/rules binary`. `package.xml` conditions are evaluated against
the environment, as in `rosdep`, so a dependency on
`$ISAAC_ROS_PLATFORM == amd64` lands only in the amd64 `.deb`; the dev image
sets that variable. Linked libraries that no package describes, such as CUDA's
or those JetPack mounts into the container, add no `Depends:`; declare them in
`package.xml`. The following environment variables have
defaults that are correct on both platforms. Set them only when
cross-building:

| Variable | Default |
| --- | --- |
| `ROS_DISTRO` | `lyrical` |
| `OS_NAME` | `ubuntu` |
| `OS_VERSION` | `noble` |
| `ARCH` | output of `dpkg --print-architecture` |
| `DEB_NAME_INSERT` | `orx` |

**Publish dependencies first, on every platform.** bloom resolves `<depend>`
tags through rosdep. An internal dependency, e.g. `data_annotation_msgs` for
`data_annotator`, must already be published before you build. It must also be
published for the platform you build on, because bloom only needs the name
from `bal-orx-<distro>.yaml` but the build installs the dependency's binary.

### `publish`

```text
DEPLOY_TOKEN=<name>:<token> ./scripts/package_registry.sh publish <deb_file>...
```

`ROS_DISTRO`, `OS_VERSION` and `ARCH` select the namespace, so the same command
publishes to `lyrical-noble-amd64` from a workstation and to
`lyrical-noble-arm64` from the Jetson.
Publishing is incremental:

1. Fetch the namespace's current `Packages` file.
2. Run `dpkg-scanpackages` over the new `.deb`s only.
3. Merge the two stanza lists, deduplicating by `(Package, Version)`, so that
   republishing a version replaces its entry.
4. Regenerate `Packages.gz` and `Release`, and upload them along with the new
   `.deb`s. Existing `.deb`s are never downloaded or re-uploaded.
5. Set each new package's key in `bal-orx-<distro>.yaml` and upload that file too. The
   key is the package name without `ros-<distro>-orx-`, with dashes turned
   back into underscores.

GitLab's Generic registry has no locking, so run only one publish at a time,
including across platforms.

## Package naming

bloom always names packages `ros-<distro>-<pkgname>`. To tell internal packages
apart from upstream ones, `build` renames the result to
`ros-<distro>-orx-<pkgname>`, e.g. `ros-lyrical-orx-data-annotator`. It does this
by substituting the name in `debian/control`, `debian/changelog` and
`debian/rules`. Those files are bloom's stable output, so this does not depend
on bloom's internals. `Depends:` lines on other ORX packages are already
correct, because bloom resolved them through `bal-orx-<distro>.yaml` before the
rename.

Never put the architecture into `DEB_NAME_INSERT` or into the package name. The
single `bal-orx-<distro>.yaml` entry for both platforms relies on the name being the
same.

## Versioning

- `<version>` in `package.xml` is the source of truth and becomes the Debian
  `Version`. `release` bumps it following semver.
- Treat every published `<version>-<debian_inc>` as immutable. Never republish a
  version with different contents: incremental publishing relies on old
  versions staying valid.
- The Debian revision (bloom's `debian_inc`, default `0`, rendered as `0noble`)
  is for re-spinning the same source with packaging-only changes. It is the
  same on both platforms.
- A version counts as released only once it is published for **every**
  platform. Until then, rosdep advertises it on both platforms but only one of
  them can install it.
- Pin a minimum version with `<depend version_gte="1.2.0">other_pkg</depend>`.
  apt enforces the pin separately on each platform, so it can be satisfiable on
  the workstation but not on the Jetson.
- When you bump a package that others depend on, publish it before rebuilding
  its dependents, on each platform.

## Platforms

### Publishing from the Jetson

Use the same commands with no overrides. `ROS_DISTRO` defaults to `lyrical`,
`OS_VERSION` to `noble`, and `ARCH` resolves to `arm64`, which targets
`lyrical-noble-arm64`. Run `--setup` on the Jetson once first.

### Checking that both pools match

Nothing checks that a package published for one architecture also exists for
the other. To list what each pool holds (no token needed):

```bash
for ns in lyrical-noble-amd64 lyrical-noble-arm64; do
    echo "== ${ns}"
    curl -sL "https://gitlab.uzh.ch/api/v4/projects/14021/packages/generic/${ns}/main/Packages" \
        | grep -E '^(Package|Version):' | paste - -
done
```

A package that appears in only one list still resolves in rosdep on the other
platform, then fails at `apt-get install`.

### Adding a platform

1. On the new build host, run `--setup`, then `build` and `publish`. `ARCH`
   defaults to the host's architecture, but `OS_VERSION` is fixed to `noble`,
   so set it for a host on another codename. The packages land in a new
   `generic/<distro>-<os_version>-<arch>/main/` namespace.
2. `bal-orx-<distro>.yaml` needs no new file. A new codename adds an
   `<os_name>/<codename>` entry under the existing keys, and `noble` reuses the
   shared entry.
3. `Dockerfile.orx` hardcodes `noble` and derives the architecture. A new
   architecture on `noble` therefore needs no change there, but a new codename
   does. Publish to the new namespace before the first image build on that
   platform.
