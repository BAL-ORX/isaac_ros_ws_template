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
  (Ubuntu codename, architecture) pair we actually build for. Holds that
  platform's `.deb`s plus its own `Packages`/`Packages.gz`/`Release`. There
  are two:

  | Namespace | Build & consumer host | `dpkg --print-architecture` |
  |---|---|---|
  | `noble-amd64` | x86-64 workstation dev container | `amd64` |
  | `noble-arm64` | Jetson (the datahub) | `arm64` |

  Note that **both are `noble`**. The JetPack userspace for Isaac ROS 4.5 is
  Ubuntu 24.04, the same codename the desktop container runs, so the two
  platforms differ *only* in architecture. Earlier revisions of this document
  assumed a Jetson platform would bring its own codename; it does not, and
  that assumption is what the rest of this section corrects.

- **Platform-independent**, `generic/rosdep-index/main/bal-orx.yaml` — the
  rosdep index file mapping each package's rosdep key (its ROS package name)
  to the final `.deb` name. This is *not* split per platform: rosdep's own
  yaml format already nests the apt package name under `<os_name>/
  <os_version>`, so one file covers every platform.

All three namespaces are public for reads — no token needed to fetch anything.
Writing requires a `DEPLOY_TOKEN` with `write_package_registry` scope on the
`rosdep_registry` project.

### Both architectures collapse onto one rosdep entry

rosdep's yaml format has an `<os_name>/<os_version>` level and **no arch
level** at all. Since both our platforms are `noble`, both write the same
`ubuntu/noble` key:

```yaml
atracsys_msgs:
  ubuntu:
    noble:
      apt:
        packages:
        - ros-jazzy-orx-atracsys-msgs
```

This is correct rather than merely lucky, because the Debian *package name*
bloom produces is arch-independent — only the `.deb` *filename*
(`..._0.1.0-0noble_arm64.deb`) and the stanza's `Architecture:` field carry
the arch. A publish from the Jetson therefore rewrites that entry with a
byte-identical value, and apt picks the right binary out of the two pools on
its own. Two consequences follow, both real:

- **Publishing for one arch advertises the package on both.** If a key is
  only ever published to `noble-amd64`, rosdep on the Jetson still resolves it
  happily and then `apt-get install` fails with "has no installation
  candidate". Keeping the two pools in step is a manual discipline — nothing
  in the tooling enforces it. See §7 for how to check.
- **The two platforms' publishes race on this one file** — see §3's
  operational rule.

### The consumer side

`Dockerfile.orx` (`scripts/docker/Dockerfile.orx`) is the consumer: it adds
`bal-orx.yaml` to rosdep's sources, and mirrors the platform namespace matching
`dpkg --print-architecture` into `/opt/orx-repo`, which it then hands to apt as
`deb [trusted=yes] file:///opt/orx-repo ./`. Everything is fetched anonymously.

**apt cannot read this registry directly.** UZH's GitLab answers
package-registry downloads with a `303` to object storage, and that response
carries `Last-Modified: 0`. That is not a valid HTTP-date, so apt's header
parser aborts the fetch:

```
Err:3 https://gitlab.uzh.ch/api/v4/.../noble-amd64/main ./ Packages
  Unknown date format Bad header data
```

The error is only ever a warning to `apt-get update`, which still exits 0, so
an image build gets all the way to `rosdep install` before failing with
`Unable to locate package ros-jazzy-orx-*`. curl, `wget` and Python's `urllib`
all accept the header — only apt is strict — which is why `rosdep update` and
`scripts/lib/registry.sh` are unaffected, and why mirroring with curl first is
a sufficient workaround. This is a server-side bug; once it is fixed,
`Dockerfile.orx` can go back to a plain `deb https://...` source.

Because the mirror is per-platform, only the namespace being built is fetched.
A namespace that does not exist yet breaks that platform's build alone — with
a hard `curl -f` failure at the point of the mistake, rather than the previous
arrangement's failure on *every* platform. Still, do not reference a namespace
before its first successful publish, and never delete or rename one in use.

The mirror lives in the same layer as `rosdep install`, keyed on the set of
`src/**/package.xml` files. Adding a dependency refreshes it; packages
published upstream after an image is built are not picked up until something
busts that layer.

## 2. Adding a new package end-to-end

Adding a package from its own repo.

```bash
# In the repo:
./scripts/package_registry.sh release .            # bump version, changelog, tag
./scripts/package_registry.sh build .               # bloom-generate + rename + build .deb
DEPLOY_TOKEN=<name>:<token> \
    ./scripts/package_registry.sh publish ../*.deb  # publish + update bal-orx.yaml
```

The same three commands run unchanged on the Jetson — see §7.

(`package_registry.sh` lives in this template's `scripts/` — copy/symlink it
into the package repo, or invoke it with a full path; it doesn't depend on
anything else in this template.)

**Dependency order matters.** If a package depends on another internal ORX
package (e.g. `data_annotator` depends on `data_annotation_msgs`), the
dependency must be built *and published* first — bloom resolves
`<depend>` tags in `package.xml` via rosdep at `build` time, so the dependency
needs to already be in `bal-orx.yaml` with its final name, or bloom can't
resolve it.

That ordering applies **per build host, per platform**. `bal-orx.yaml` being
shared covers only name resolution; the actual build still installs the
dependency's binary, so building `data_annotator` on the Jetson needs
`ros-jazzy-orx-data-annotation-msgs` published to `noble-arm64` and installed
there. A dependency published only to `noble-amd64` will fail the Jetson build
at dependency-install time, not at bloom time.

### `release`

```
./scripts/package_registry.sh release <pkg_dir> [--bump major|minor|patch] [--version X.Y.Z] [--push]
```

Wraps `catkin_generate_changelog` + `catkin_prepare_release`: generates/updates
`CHANGELOG.rst` from the git log, bumps `package.xml`'s `<version>`, commits,
and tags. Defaults to `--bump patch` and does **not** push (so a commit/tag
land locally first) — pass `--push` to let it push too, or push manually with
`git push --follow-tags`.

Run it **once** for a given version, on whichever host is convenient — it is a
source-level operation with no per-platform component. The other platform
builds from that same tag.

### `build`

```
ROS_DISTRO=jazzy OS_NAME=ubuntu OS_VERSION=noble ./scripts/package_registry.sh build <pkg_dir>
```

Runs `bloom-generate rosdebian`, then renames the generated
package (see §4), then `fakeroot debian/rules binary`. Same env vars (`ROS_DISTRO`, `OS_NAME`, `OS_VERSION`), plus `ARCH`
(defaults to `dpkg --print-architecture`) and `DEB_NAME_INSERT` (defaults to
`orx`).

Every one of those defaults is already correct on **both** platforms:
`ROS_DISTRO=jazzy`, `OS_NAME=ubuntu`, `OS_VERSION=noble` (shared codename, see
§1), and `ARCH` resolved from the host — `amd64` on the workstation, `arm64`
on the Jetson. Set them explicitly only when cross-building, which this
workflow does not otherwise do.

Run `./scripts/package_registry.sh --setup` once per machine/container to
install `bloom`, `dpkg-dev`, etc. — that includes the Jetson.

### `publish`

```
DEPLOY_TOKEN=<name>:<token> ./scripts/package_registry.sh publish <deb_file>...
```

`ARCH` (and `OS_VERSION`) select the target namespace, so the same command
publishes to `noble-amd64` from the workstation and `noble-arm64` from the
Jetson with no flag changes. See §3 for the incremental-publish mechanics and
§6 for how `bal-orx.yaml` gets updated.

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

Note that step 3's dedupe key is `(Package, Version)` and *not* the
architecture: it doesn't need to be, because each arch has its own namespace
and therefore its own `Packages` file. `noble-amd64` and `noble-arm64` never
see each other's stanzas.

**Operational rule:** publish one job at a time — *including across
platforms*. GitLab's Generic registry has no locking. The per-platform
`Packages` files are independent, so a workstation and a Jetson publish can
never clobber each other there — but both fetch, modify, and re-upload the
single shared `bal-orx.yaml` (§6), so two simultaneous publishes can still
drop one side's rosdep entries. Let one platform's publish finish before
starting the other's.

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

The renamed package name carries no architecture, on purpose — that is what
lets one `bal-orx.yaml` entry serve both platforms (§1). Never encode an arch
into `DEB_NAME_INSERT` or the package name; the `.deb` filename and the
`Architecture:` field already distinguish the builds.

## 5. Versioning policy

- `package.xml`'s `<version>` is the source of truth, and becomes the Debian
  `Version`. `package_registry.sh release` bumps it (semver) — never
  republish the same version with different contents.
- The Debian revision (bloom's `debian_inc`, default `0`) is for re-spinning
  the *same* source version with only packaging changes. It is derived from
  the OS codename (`0noble`) and so is identical on both platforms — the
  arm64 and amd64 artefacts of one release differ only in `Architecture:` and
  the `.deb` filename.
- Treat every published `<version>-<debian_inc>` as immutable — never
  overwrite it on the registry. This is what makes §3's merge-not-regenerate
  approach safe: old versions stay resolvable for anyone pinned to them.
- A version is only fully released once it has been built and published for
  **every** platform that consumes the registry. Until then it is advertised to
  both platforms by the shared `bal-orx.yaml` but installable on only one (§1).
- Pin a dependency's minimum version in `package.xml` via
  `<depend version_gte="1.2.0">other_pkg</depend>` — bloom turns this into a
  versioned `Depends:` in `debian/control`, enforced by apt against whatever
  is in the registry. apt enforces it per platform, against that platform's
  pool — so a version pin can be satisfiable on the workstation and not on the
  Jetson.
- When bumping a package other packages depend on, rebuild and republish it
  *before* rebuilding the dependents — on each platform.

## 6. `bal-orx.yaml` updates

`package_registry.sh publish` keeps `bal-orx.yaml` in sync automatically: for
each `.deb` being published, it derives the rosdep key by stripping the
`ros-<distro>-orx-` prefix off the package name (and converting dashes back
to underscores), fetches the current `bal-orx.yaml`, sets/overwrites that
key's `<os_name>/<os_version>/apt/packages` entry, and re-uploads it. No
manual YAML editing needed for the common case.

That write is **arch-blind** — the key it sets is `<os_name>/<os_version>`
with no arch level, so a publish from either platform targets the same entry
and (because the package name is arch-independent) writes the same value. This
is why one index file serves both platforms, and also why §3's
one-job-at-a-time rule has to extend across them.

## 7. Platforms — the two we build for, and adding a third

The per-platform namespace is keyed on `<os_version>-<arch>` specifically so a
second platform wouldn't require redesigning anything. That held up: the
Jetson was added with no schema change, no second yaml file, and no
Jetson-specific Dockerfile layer — just a second `deb` line in
`Dockerfile.orx` and the ordinary workflow run on the Jetson.

### Publishing from the Jetson

Exactly the desktop workflow, with no environment overrides — `OS_VERSION`
defaults to `noble` and `ARCH` resolves to `arm64` from `dpkg
--print-architecture`, which together route to `generic/noble-arm64/main/`:

```bash
# On the Jetson, in the package's repo:
./scripts/package_registry.sh build .
DEPLOY_TOKEN=<name>:<token> ./scripts/package_registry.sh publish ../*.deb
```

Run `--setup` there once first.

### Checking the two pools are in step

Nothing enforces that a package published for one arch exists for the other,
and the shared `bal-orx.yaml` will advertise it on both regardless (§1). To
see what each pool actually holds — public, no auth:

```bash
for ns in noble-amd64 noble-arm64; do
    echo "== ${ns}"
    curl -sL "https://gitlab.uzh.ch/api/v4/projects/14021/packages/generic/${ns}/main/Packages" \
        | grep -E '^(Package|Version):' | paste - -
done
```

Anything appearing in one listing and not the other is a gap: it will resolve
in rosdep on the platform that's missing it, then fail at `apt-get install`.

### Adding a third platform

1. On the new build host, run `package_registry.sh --setup`, then
   `build`/`publish`. `OS_VERSION` and `ARCH` default to that host's own
   values, so override them only when cross-building. This publishes into its
   own `generic/<os_version>-<arch>/main/` namespace, untouched by the
   existing two.
2. `bal-orx.yaml` needs no new file. If the new platform's codename differs
   from `noble`, `publish` adds a genuinely new `<os_name>/<codename>` nesting
   under the same package keys; if it matches `noble`, it rewrites the shared
   entry exactly as the Jetson does.
3. Nothing to add in `scripts/docker/Dockerfile.orx`: it derives the namespace
   from `dpkg --print-architecture`, so a new `<os_version>-<arch>` pair is
   picked up automatically once the codename matches. Publish to the namespace
   **before** building on that platform, or the mirror's `curl -f` fails on the
   missing `Packages` file (§1).
