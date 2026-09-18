# `.gitlab/ci/` — CI pipeline templates

These are the template's GitLab CI/CD pipelines. Like `scripts/`, they are
fixed mechanism and need no editing in a project. Unlike `scripts/`, they do
nothing until a project switches them on in the workspace root's
`.gitlab-ci.yml`, which holds the variables and the `include:` list. To enable
a pipeline, uncomment its line there; to disable it, comment the line out.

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
| `colcon.gitlab-ci.yml` | `colcon build`, then `colcon test` | docker | Pull access to `$ORX_DEV_IMAGE`. |
| `image.gitlab-ci.yml` | Build and push the `:dev` and `:deploy` images | **shell** | Docker, isaac-ros-cli >= 2.4.0, push access to the registry. |
| `package.gitlab-ci.yml` | Build `.deb`s on a tag and publish them | docker | Pull access to `$ORX_DEV_IMAGE`, and `$DEPLOY_TOKEN`. |

Only `image` needs a provisioned host. The `isaac-ros` CLI that builds the dev
image is installed on the host, which a docker-executor job cannot provide.
Its images are architecture-specific, so `$ORX_ARCH_TAG` decides which platform
a pipeline produces. To publish both, run the pipeline on a runner of each
architecture.

## Stages

The root `.gitlab-ci.yml` declares the stages `lint`, `build`, `test` and
`deploy`, and every template uses only those. A project that replaces the root
file must keep these stage names, or GitLab rejects the config with
"job ... has stage ... that does not exist".

## Variables

Set these in the root `.gitlab-ci.yml`, or per project in
*Settings → CI/CD → Variables*.

| Variable | Used by | What it is |
|----------|---------|------------|
| `ORX_DOCKER_TAG` | doctor, lint, colcon, package | Tag of any docker-executor runner. |
| `ORX_SHELL_TAG` | image | Tag of a **shell**-executor runner with Docker and isaac-ros-cli >= 2.4.0. |
| `ORX_ARCH_TAG` | colcon, image, package | `amd64` (workstation) or `arm64` (Jetson). |
| `ORX_DEV_IMAGE` | colcon, package | The dev image the jobs run in. Must equal `${REGISTRY}/${PROJECT_NAME}:dev` from `config/project.env`. |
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
git ls-files -- config .gitlab .gitlab-ci.yml | grep -E '\.ya?ml$' | xargs yamllint --strict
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
