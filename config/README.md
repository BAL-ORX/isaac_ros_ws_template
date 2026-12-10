# `config/` — project settings

Everything that differs between projects lives in this directory. Nothing under
`scripts/` should need to change (see
[`scripts/NOEDIT.md`](../scripts/NOEDIT.md)). The
[template README](../doc/template/README.md#configuration) explains each file
in context.

| File | Purpose |
| --- | --- |
| `project.env` | Project identity: `PROJECT_NAME`, `REGISTRY`, `LAUNCH_PKG`, `LAUNCH_FILE` and `DEPLOY_TAG`. Every new project edits this file. |
| `cyclone_profile.xml` | CycloneDDS network settings. To use a different file on one host, set `CYCLONEDDS_PROFILE=/path/to/other.xml`. |
| `rosdep.yaml` | rosdep rules for keys that no other source maps, e.g. a package apt has but rosdistro does not index for this distro. |
| `config.yaml` | Defaults for the project's code: launch arguments, ROS parameters and non-ROS settings. Also baked into the deploy image. The comment at the top of the file describes its sections and their priority. |
| `dockerargs` | Extra `docker run` flags for the dev container, one per line. `#` comments are allowed. Must not set `CYCLONEDDS_URI`. |
| `docker/Dockerfile.project` | Required. apt or pip packages that no `package.xml` declares. The `rosdep` dependencies are already installed one layer down. Its build context is `config/docker/`. |
| `docker/Dockerfile.<key>` | Optional vendor layers. They are discovered automatically, built between `orx` and `project`, and use `config/docker/` as their build context. |
| `entrypoint_additions/` | Scripts that run at container start, with prefixes `50`-`99`. See [their README](entrypoint_additions/README.md). |

Changes in `docker/` or `entrypoint_additions/` take effect only after
`./run_dev_orx.sh --rebuild`.

One project-specific file lives outside this directory. The workspace root's
`.gitlab-ci.yml` holds the CI variables and decides which pipelines in
`scripts/ci/` are switched on. It has to sit at the root, because that is the
only place GitLab looks for it. See
[`scripts/ci/README.md`](../scripts/ci/README.md).
