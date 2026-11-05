# `scripts/ci/` — CI pipeline templates

These are the template's GitLab CI/CD pipelines. Like the rest of `scripts/`,
they are fixed mechanism and need no editing in a project. Unlike the rest,
they do nothing until a project switches them on in the workspace root's
`.gitlab-ci.yml`, which holds the variables and the `include:` list. To enable
a pipeline, uncomment its line there; to disable it, comment the line out.

A project's own jobs go in `.gitlab-ci.yml` itself, or in files it includes
from there, e.g. `.gitlab/ci/my-job.gitlab-ci.yml`. The template ships nothing
under `.gitlab/ci/`, so merging a template update never touches them.

`doctor` is the exception and is on by default, because it catches a fork whose
`scripts/`/`config/` contract has drifted. The
[template README](../../doc/template/README.md#continuous-integration) gives a
short overview, and the [spec](../../doc/template/ISAAC_ROS_SETUP.doclang.md)
explains the design.

## Pipelines

| File | Runs | Executor | Needs |
|---|---|---|---|
| `doctor.gitlab-ci.yml` | `scripts/doctor.sh`. On by default. | docker | Nothing beyond `ubuntu:24.04`, `git` and `git-lfs`. |
| `lint.gitlab-ci.yml` | `shellcheck` and `yamllint` | docker | Nothing; both come from apt. |
| `colcon.gitlab-ci.yml` | `colcon build`, then `colcon test` | docker | Pull access to `$ORX_DEV_IMAGE`, and to any [submodules](#submodules). |
| `image-dev.gitlab-ci.yml` | Build and push the `:dev` image when its inputs change, or on a schedule | **shell** | Docker, isaac-ros-cli >= 2.4.0, push access to the registry, access to any [submodules](#submodules). |
| `image-deploy.gitlab-ci.yml` | Build the `:deploy` image on `:dev` once the tests pass, and push it | **shell** | Docker, pull access to `$ORX_DEV_IMAGE`, push access to the registry, access to any [submodules](#submodules). |
| `package.gitlab-ci.yml` | Build `.deb`s on a tag and publish them | docker | Pull access to `$ORX_DEV_IMAGE`, `$DEPLOY_TOKEN`, access to any [submodules](#submodules). |

Only the image pipelines need a provisioned host. The `isaac-ros` CLI that
builds the dev image is installed on the host, which a docker-executor job
cannot provide, and the deploy image is a plain `docker build`. The images are
architecture-specific, so `$ORX_ARCH_TAG` decides which platform a pipeline
produces. To publish both, run the pipeline on a runner of each architecture.

Both runs share one tag. Each pushes `<tag>-amd64` or `<tag>-arm64`, then
rebuilds `<tag>` as a multi-arch manifest list of whichever of the two exist
(`isaac_infra::push_multiarch` in `scripts/lib/common.sh`). A pull of `:dev` or
`:deploy` therefore gets the puller's platform, on a runner and on a
developer's machine alike, and fails with "no matching manifest" rather than
fetching the wrong one if that platform was never pushed. The per-arch tags are
what each run rebuilds the shared tag from, so never delete them by hand.

Building the images is expensive, so neither runs on every push:

| Job | Default branch | Other branches | Tag | Schedule (default branch) |
|---|---|---|---|---|
| `image:dev` | Build and push `:dev`, if an input changed | Build and push `:dev-<branch>`, if an input differs from the default branch | — | Build and push `:dev` |
| `image:deploy` | Manual: build and push | — | Build and push | Build only |

The inputs are listed at the top of `image-dev.gitlab-ci.yml`. A schedule picks
up changes that no commit records, such as a new base image or a new package in
the ORX apt repo. Create one under *Build → Pipeline schedules*, e.g. nightly on
the default branch. *Run pipeline* on the default branch also rebuilds `:dev`.

A branch that changes the image runs its tests in its own `:dev-<branch>`
image. `image:dev` passes the name on to later jobs as `$ORX_DEV_IMAGE`. Those
tags accumulate, so add a cleanup policy under *Settings → Packages and
registries → Container registry cleanup policies*: remove tags matching
`dev-.+` older than 14 days, and keep tags matching
`(dev|deploy)(-amd64|-arm64)?`, with `deploy` replaced by your `DEPLOY_TAG`.
The keep rule must cover the per-arch tags, or the next run of one platform
drops the other from `:dev`. The tags are
cheap until then, because the registry stores each layer once and a branch
image shares all but its top layers with `:dev`.

## Stages

The root `.gitlab-ci.yml` declares the stages `build`, `test` and `deploy`, and
every template uses only those, plus GitLab's built-in `.pre`. A project that
replaces the root file must keep these stage names, or GitLab rejects the
config with "job ... has stage ... that does not exist".

`image:dev` runs in `.pre`, so the `:dev` image that every later job pulls is
already up to date when they start. `doctor` and the `lint` jobs need nothing
from that image. They declare `needs: []` and start at once, without waiting
for the image build. `image:deploy` runs in `deploy`, so it runs only after
`colcon:test` has passed.

## Superseded pipelines

The root `.gitlab-ci.yml` sets `workflow:auto_cancel:on_new_commit:
interruptible`. A new push to a branch cancels the jobs of that branch's older
pipelines that are marked `interruptible: true`, whether or not they have
started. Every other job runs to completion. This relies on *Settings → CI/CD
→ General pipelines → Auto-cancel redundant pipelines*, which is on by default.

| Job | Interruptible | Why |
|---|---|---|
| `doctor`, `lint:*`, `colcon:*` | yes | The newer pipeline repeats them. |
| `image:dev`, off the default branch | yes | Its `changes:` compares against the default branch, so the newer pipeline rebuilds whatever the cancelled job would have. |
| `image:dev`, on the default branch | no | Its `changes:` compares against the previous push. A newer push that touches no image input would not rebuild, and `:dev` would stay stale. |
| `image:deploy`, `package:*` | no | They publish, and run on tags or by hand, which a new commit does not supersede. |

## Submodules

Every job that builds from `src/` checks out git submodules recursively, so
the images and `.deb`s contain the submodule revisions the repo pins, not
whatever the ORX registry holds. The runner clones them with the job's
`CI_JOB_TOKEN`, which works only if:

- `.gitmodules` gives each URL relative to the project, e.g.
  `url = ../my_msgs.git`, so that it resolves on the same GitLab instance.
- Each submodule's project lets this one in, under *Settings → CI/CD → Job
  token permissions*.

## Badges

Badges are a GitLab setting, under *Settings → General → Badges*. Add them to
each project built on the template, not to the group: a group badge appears on
every project in it, and the template-version badge would be a broken image on
projects without the `doctor` job. The placeholders make the same entries fit
every project:

| Badge | Image URL | Link URL |
|---|---|---|
| Pipeline | `https://gitlab.uzh.ch/%{project_path}/badges/%{default_branch}/pipeline.svg?ignore_skipped=true` | `https://gitlab.uzh.ch/%{project_path}/-/pipelines?ref=%{default_branch}` |
| Template version | `https://gitlab.uzh.ch/%{project_path}/-/jobs/artifacts/%{default_branch}/raw/template-version.svg?job=doctor` | `https://gitlab.uzh.ch/%{project_path}/-/blob/%{default_branch}/scripts/TEMPLATE_VERSION` |
| Latest release | `https://gitlab.uzh.ch/%{project_path}/-/badges/release.svg` | `https://gitlab.uzh.ch/%{project_path}/-/releases` |

The `doctor` job writes `template-version.svg` with `scripts/ci/badge.sh`.
GitLab serves it from the default branch's latest *successful* pipeline, so
the badge is missing until one has passed. GitLab has no per-job status badge,
and an artifact-based one could never turn red for the same reason, so the
pipeline badge is the only status badge.

## Variables

Set these in the root `.gitlab-ci.yml`, or per project in
*Settings → CI/CD → Variables*.

| Variable | Used by | What it is |
|----------|---------|------------|
| `ORX_DOCKER_TAG` | doctor, lint, colcon, package | Tag of any docker-executor runner. |
| `ORX_SHELL_TAG` | image-dev, image-deploy | Tag of a **shell**-executor runner with Docker and isaac-ros-cli >= 2.4.0. |
| `ORX_ARCH_TAG` | colcon, image-dev, image-deploy, package | `amd64` (workstation) or `arm64` (Jetson). |
| `ORX_DEV_IMAGE` | colcon, image-deploy, package | The dev image the jobs run in. Must equal `${REGISTRY}/${PROJECT_NAME}:dev` from `config/project.env`. `image:dev` overrides it on branches that change the image, so set it in `.gitlab-ci.yml`, not as a project variable, which would take precedence. |
| `ORX_PKG_DIR` | package | Package directory to release, e.g. `src/my_pkg`. No default. |
| `DEPLOY_TOKEN` | package | `<token-name>:<token>` with `write_package_registry` scope on the rosdep_registry project. Set it masked **and** protected. |
| `ORX_SHELLCHECK_PATHS` | lint | Paths searched for `*.sh`. |
| `ORX_SHELLCHECK_SEVERITY` | lint | `error`, `warning` (default), `info` or `style`. |
| `ORX_YAMLLINT_PATHS` | lint | Paths searched for `*.yml` and `*.yaml`. |

Runner tags are the usual first mistake. A job tagged for a runner that does
not exist stays **queued**, which looks like a hung pipeline rather than a
failure. *Settings → CI/CD → Runners* shows the tags your runners advertise.

`ORX_DEV_IMAGE` restates a name that `config/project.env` already defines,
because GitLab resolves `image:` before any script runs.
`./scripts/doctor.sh` (check C24) fails if the two disagree.

## Linting

`lint.gitlab-ci.yml` covers the workspace's infrastructure: the shell scripts
under `scripts/` and `config/`, the root wrappers, and the YAML. To include a
package's own files, append its directory to `ORX_SHELLCHECK_PATHS` or
`ORX_YAMLLINT_PATHS`. The rules live in `.shellcheckrc` and `.yamllint` at the
workspace root, so this local run matches CI:

```bash
git ls-files -- scripts config '*_orx.sh' | grep '\.sh$' | xargs shellcheck --severity=warning
git ls-files -- config scripts .gitlab .gitlab-ci.yml | grep -E '\.ya?ml$' | xargs yamllint --strict
```

C++ and Python under `src/` are linted by `colcon test`, not here. A package
opts in through its `package.xml`:

```xml
<test_depend>ament_lint_auto</test_depend>
<test_depend>ament_lint_common</test_depend>
```

and its `CMakeLists.txt`:

```cmake
if(BUILD_TESTING)
  find_package(ament_lint_auto REQUIRED)
  ament_lint_auto_find_test_dependencies()
endif()
```

`copyright`, `cpplint`, `flake8`, `uncrustify` and `xmllint` then run as
ordinary tests, which `colcon.gitlab-ci.yml` reports with everything else.
Because the linters are declared in `package.xml`, `colcon test` behaves the
same on a developer's machine as in CI.

## Releasing a package

`package.gitlab-ci.yml` builds and publishes, but never creates a release.
`package_registry.sh release` rewrites `CHANGELOG.rst`, bumps `package.xml` and
creates the tag. That is a decision for a person, made once per version on any
host:

```bash
./scripts/package_registry.sh release src/my_pkg --bump minor --push
```

CI takes over from the tag: `package:build` runs automatically, and
`package:publish` waits for someone to trigger it. See
[`ORX_PACKAGE_REGISTRY.md`](../../doc/template/ORX_PACKAGE_REGISTRY.md).
