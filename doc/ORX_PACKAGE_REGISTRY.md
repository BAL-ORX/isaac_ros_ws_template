# ORX rosdep registry

How custom ROS packages get built, versioned, and distributed as `.deb`s to
every project using this template, via the BAL-ORX rosdep registry
(`gitlab.uzh.ch/BAL-ORX/rosdep_registry`, project id `14021`).

## 1. Architecture

GitLab's Debian package registry is disabled for the UZH GitLab instance, so
this uses the **Generic Package Registry** instead, with the apt index files
(`Packages`, `Packages.gz`, `Release`) built by hand and uploaded alongside
the `.deb`s — a flat apt repository (no `dists/<suite>/...` layout).

The registry is laid out as two kinds of namespace:

- **Per-platform**, `generic/<os_version>-<arch>/main/` — one namespace per
  (Ubuntu codename, architecture) pair that we actually build for. Holds that
  platform's `.deb`s plus its `Packages`/`Packages.gz`/`Release`. Today
  there's exactly one: `noble-amd64` (the dev container's platform). Adding
  Jetson/Jetpack support later means adding a second one, e.g.
  `<jetpack-codename>-arm64` — see §3.
- **Platform-independent**, `generic/rosdep-index/main/bal-orx.yaml` — the
  rosdep index file mapping each package's rosdep key (its ROS package name)
  to the final `.deb` name. This is *not* split per platform: rosdep's own
  yaml format already nests the apt package name under `<os_name>/
  <os_version>`, so one file covers every platform.

Both namespaces are public for reads — no token needed to fetch anything.
Writing requires a `DEPLOY_TOKEN` with `write_package_registry` scope on the
`rosdep_registry` project.

`Dockerfile.orx` (`scripts/docker/Dockerfile.orx`) is the consumer: it adds
`bal-orx.yaml` to rosdep's sources and a `deb [trusted=yes] .../noble-amd64/
main/ ./` line to apt's sources, both fetched anonymously.

## 2. Adding a new package end-to-end

Adding a package from its own repo.

```bash
# In the repo:
./scripts/package_registry.sh release .            # bump version, changelog, tag
./scripts/package_registry.sh build .               # bloom-generate + rename + build .deb
DEPLOY_TOKEN=<name>:<token> \
    ./scripts/package_registry.sh publish ../*.deb  # publish + update bal-orx.yaml
```

(`package_registry.sh` lives in this template's `scripts/` — copy/symlink it
into the package repo, or invoke it with a full path; it doesn't depend on
anything else in this template.)

**Dependency order matters.** If a package depends on another internal ORX
package (e.g. `data_annotator` depends on `data_annotation_msgs`), the
dependency must be built *and published* first — bloom resolves
`<depend>` tags in `package.xml` via rosdep at `build` time, so the dependency
needs to already be in `bal-orx.yaml` with its final name, or bloom can't
resolve it.

### `release`

```
./scripts/package_registry.sh release <pkg_dir> [--bump major|minor|patch] [--version X.Y.Z] [--push]
```

Wraps `catkin_generate_changelog` + `catkin_prepare_release`: generates/updates
`CHANGELOG.rst` from the git log, bumps `package.xml`'s `<version>`, commits,
and tags. Defaults to `--bump patch` and does **not** push (so a commit/tag
land locally first) — pass `--push` to let it push too, or push manually with
`git push --follow-tags`.

### `build`

```
ROS_DISTRO=jazzy OS_NAME=ubuntu OS_VERSION=noble ./scripts/package_registry.sh build <pkg_dir>
```

Runs `bloom-generate rosdebian`, then renames the generated
package (see §4), then `fakeroot debian/rules binary`. Same env vars (`ROS_DISTRO`, `OS_NAME`, `OS_VERSION`), plus `ARCH`
(defaults to `dpkg --print-architecture`) and `DEB_NAME_INSERT` (defaults to
`orx`).

Run `./scripts/package_registry.sh --setup` once per machine/container to
install `bloom`, `dpkg-dev`, etc.

### `publish`

```
DEPLOY_TOKEN=<name>:<token> ./scripts/package_registry.sh publish <deb_file>...
```

See §3 for the incremental-publish mechanics and §5 for how `bal-orx.yaml`
gets updated.

## 3. Incremental publish — no re-download/rebuild of existing packages

The old `publish_rosdep_registry.sh` regenerated `Packages`/`Packages.gz`/
`Release` from scratch out of whatever `.deb`s were passed on the command
line — which silently drops every previously-published package not also
re-passed. It only worked because every publish happened to re-pass every
`.deb`.

`package_registry.sh publish` instead **merges**:

1. Fetches the platform namespace's current `Packages` file (public, no
   auth — a small text file, not the `.deb`s).
2. Runs `dpkg-scanpackages` only over the new `.deb`(s) being published.
3. Merges the two stanza lists, deduping by `(Package, Version)` — so
   republishing the exact same version replaces its old entry rather than
   duplicating it.
4. Regenerates `Packages.gz`/`Release` from the merged result.
5. Uploads the merged index plus only the new `.deb`(s) — old `.deb`s are
   never downloaded or re-uploaded.

`Release`'s checksums only ever cover `Packages`/`Packages.gz` (`apt-ftparchive
release .` hashes whatever's in the directory it's run in — never the
`.deb`s it doesn't see), so this never needs the old binaries either.

**Operational rule:** publish one job at a time. GitLab's Generic registry
has no locking, so two concurrent publishes can race and clobber each other's
merge.

## 4. Naming convention: `ros-<distro>-orx-<pkgname>`

Bloom's default naming (`ros-<distro>-<pkgname>`) gives no way to tell our
internal packages apart from upstream ones at a glance. There's no
`bloom-generate` flag for this — the convention is hardcoded in bloom's
Python source. Rather than monkeypatch bloom's internals (fragile across
bloom version bumps), `package_registry.sh build` renames the package
**after** generation, by string-substituting the literal name across
`debian/control`, `debian/changelog`, and `debian/rules` — these are bloom's
documented, stable *output*, not its implementation.

`ros-jazzy-data-annotator` → `ros-jazzy-orx-data-annotator`. Cross-package
`Depends:` lines aren't touched by this step — they're resolved by bloom via
rosdep *before* renaming runs, so as long as `bal-orx.yaml` already maps a
dependency to its final renamed name, the generated `Depends:` line is
already correct.

## 5. Versioning policy

- `package.xml`'s `<version>` is the source of truth, and becomes the Debian
  `Version`. `package_registry.sh release` bumps it (semver) — never
  republish the same version with different contents.
- The Debian revision (bloom's `debian_inc`, default `0`) is for re-spinning
  the *same* source version with only packaging changes.
- Treat every published `<version>-<debian_inc>` as immutable — never
  overwrite it on the registry. This is what makes §3's merge-not-regenerate
  approach safe: old versions stay resolvable for anyone pinned to them.
- Pin a dependency's minimum version in `package.xml` via
  `<depend version_gte="1.2.0">other_pkg</depend>` — bloom turns this into a
  versioned `Depends:` in `debian/control`, enforced by apt against whatever
  is in the registry.
- When bumping a package other packages depend on, rebuild and republish it
  *before* rebuilding the dependents.

## 6. `bal-orx.yaml` updates

`package_registry.sh publish` keeps `bal-orx.yaml` in sync automatically: for
each `.deb` being published, it derives the rosdep key by stripping the
`ros-<distro>-orx-` prefix off the package name (and converting dashes back
to underscores), fetches the current `bal-orx.yaml`, sets/overwrites that
key's `<os_name>/<os_version>/apt/packages` entry, and re-uploads it. No
manual YAML editing needed for the common case.

## 7. Adding a new platform (e.g. Jetson/Jetpack)

The per-platform namespace is keyed on `<os_version>-<arch>` specifically so
a second platform doesn't require redesigning anything:

1. On the Jetson build host, run `package_registry.sh build`/`publish` with
   `OS_VERSION=<jetpack-codename>` and `ARCH=arm64` (or whatever `dpkg
   --print-architecture` reports there) — this publishes into its own
   `generic/<jetpack-codename>-arm64/main/` namespace, untouched by the
   `noble-amd64` one.
2. `bal-orx.yaml` doesn't need a new file — `publish` just adds a new
   `<os_name>/<jetpack-codename>` nesting under the same package keys.
3. A Jetson-specific Dockerfile layer adds its own `deb [trusted=yes] .../
   generic/<jetpack-codename>-arm64/main/ ./` line, alongside (or instead of)
   `Dockerfile.orx`'s `noble-amd64` one, and points rosdep at the same shared
   `bal-orx.yaml`.
