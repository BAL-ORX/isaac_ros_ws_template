#!/usr/bin/env bash
# scripts/package_registry.sh — release/build/publish ROS packages to the
# BAL-ORX rosdep registry (GitLab project rosdep_registry, id 14021).
#
# Usage:
#   ./scripts/package_registry.sh release <pkg_dir> [--bump major|minor|patch | --version X.Y.Z] [--push]
#   ./scripts/package_registry.sh build   <pkg_dir>
#   ./scripts/package_registry.sh publish <deb_file>...
#   ./scripts/package_registry.sh --setup    # one-time tool install
#
# See doc/template/ORX_PACKAGE_REGISTRY.md for the full workflow.
#
# Env vars (all have defaults matching today's setup):
#   ROS_DISTRO, OS_NAME, OS_VERSION, ARCH, DEB_NAME_INSERT
#   DEPLOY_TOKEN — required for `publish`, must be "<token-name>:<token>" with
#                  write_package_registry scope on the rosdep_registry project.

WORKSPACE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/registry.sh
source "${WORKSPACE}/scripts/lib/registry.sh"

ROS_DISTRO="${ROS_DISTRO:-lyrical}"
OS_NAME="${OS_NAME:-ubuntu}"
OS_VERSION="${OS_VERSION:-noble}"
ARCH="${ARCH:-$(dpkg --print-architecture)}"
DEB_NAME_INSERT="${DEB_NAME_INSERT:-orx}"

cmd_release() {
    local pkg_dir="$1"; shift
    local bump="patch" version="" push_flag="--no-push"
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --bump) bump="$2"; shift 2 ;;
            --version) version="$2"; shift 2 ;;
            --push) push_flag=""; shift ;;
            *) echo "[release] unknown arg: $1" >&2; exit 1 ;;
        esac
    done

    cd "${pkg_dir}"
    # --all backfills the changelog from existing tags on the first release.
    local all_flag=""
    [[ -f CHANGELOG.rst ]] || all_flag="--all"
    catkin_generate_changelog ${all_flag} -y
    read -rp "[release] Review/edit ${pkg_dir}/CHANGELOG.rst, then press Enter to commit it (Ctrl-C to abort) "
    # catkin_prepare_release refuses to run with an uncommitted changelog.
    git add CHANGELOG.rst
    git diff --cached --quiet || git commit -m "Update changelog"
    if [[ -n "${version}" ]]; then
        catkin_prepare_release --version "${version}" ${push_flag}
    else
        catkin_prepare_release --bump "${bump}" ${push_flag}
    fi
    [[ -z "${push_flag}" ]] || echo "[release] Not pushed — run 'git push --follow-tags' in ${pkg_dir} when ready (or rerun with --push)."
}

cmd_build() {
    local pkg_dir="$1"

    set +u
    source "/opt/ros/${ROS_DISTRO}/setup.bash"
    set -u

    ( cd "${pkg_dir}" \
        && isaac_infra::bloom_generate rosdebian --os-name "${OS_NAME}" --os-version "${OS_VERSION}" --ros-distro "${ROS_DISTRO}" \
        && isaac_infra::rename_debian_packages "debian" "${DEB_NAME_INSERT}" \
        && isaac_infra::tolerate_unpackaged_libs "debian/rules" \
        && fakeroot debian/rules binary )

    echo "Built:"
    ls -1 "${pkg_dir}/../"*.deb
}

cmd_publish() {
    local debs=("$@")
    [[ ${#debs[@]} -gt 0 ]] || { echo "Usage: $0 publish <deb_file>..." >&2; exit 1; }
    : "${DEPLOY_TOKEN:?DEPLOY_TOKEN must be <token-name>:<token>, with write_package_registry scope}"

    local platform_url rosdep_url rosdep_file
    platform_url="$(isaac_infra::registry_platform_url "${ROS_DISTRO}" "${OS_VERSION}" "${ARCH}")"
    rosdep_url="$(isaac_infra::registry_rosdep_url)"
    rosdep_file="$(isaac_infra::registry_rosdep_file "${ROS_DISTRO}")"

    local workdir
    workdir="$(mktemp -d)"
    trap 'rm -rf "${workdir}"' EXIT
    mkdir -p "${workdir}/new" "${workdir}/index"

    local deb
    for deb in "${debs[@]}"; do
        cp "${deb}" "${workdir}/new/"
    done

    echo "[publish] Scanning $(ls "${workdir}/new" | wc -l) new package(s)..."
    ( cd "${workdir}/new" && dpkg-scanpackages . /dev/null > "${workdir}/new_Packages" )

    isaac_infra::fetch_optional "${platform_url}/Packages" "${workdir}/old_Packages" >/dev/null
    isaac_infra::merge_packages_index "${workdir}/old_Packages" "${workdir}/new_Packages" "${workdir}/index/Packages"
    gzip -9 -c "${workdir}/index/Packages" > "${workdir}/index/Packages.gz"
    ( cd "${workdir}/index" && apt-ftparchive release . > Release )

    echo "[publish] Updating rosdep index..."
    isaac_infra::fetch_optional "${rosdep_url}/${rosdep_file}" "${workdir}/${rosdep_file}" >/dev/null
    local strip_prefix="ros-${ROS_DISTRO}-${DEB_NAME_INSERT}-"
    for deb in "${debs[@]}"; do
        local deb_pkg_name rosdep_key
        deb_pkg_name="$(dpkg-deb -f "${deb}" Package)"
        rosdep_key="${deb_pkg_name#"${strip_prefix}"}"
        rosdep_key="${rosdep_key//-/_}"
        if [[ "${rosdep_key}" == "${deb_pkg_name}" ]]; then
            echo "[publish] WARNING: '${deb_pkg_name}' doesn't match the expected ${strip_prefix}<name> pattern — skipping rosdep index update for it" >&2
            continue
        fi
        echo "[publish]   ${rosdep_key} -> ${deb_pkg_name}"
        isaac_infra::update_rosdep_yaml "${workdir}/${rosdep_file}" "${rosdep_key}" "${deb_pkg_name}" "${OS_NAME}" "${OS_VERSION}"
    done

    echo "[publish] Uploading to ${platform_url}/ and ${rosdep_url}/ ..."
    local f name
    for f in "${workdir}/index"/* "${workdir}/new"/*; do
        name="$(basename "${f}")"
        echo "  - ${platform_url}/${name}"
        curl --fail --silent --show-error --user "${DEPLOY_TOKEN}" --upload-file "${f}" "${platform_url}/${name}"
        echo ""
    done
    echo "  - ${rosdep_url}/${rosdep_file}"
    curl --fail --silent --show-error --user "${DEPLOY_TOKEN}" \
        --upload-file "${workdir}/${rosdep_file}" "${rosdep_url}/${rosdep_file}"
    echo ""

    echo "[publish] Done."
}

ACTION="${1:-}"
shift || true

case "${ACTION}" in
    --setup)
        # Already root (CI container, Dockerfile) — sudo may not even be installed.
        SUDO=""; [[ ${EUID} -eq 0 ]] || SUDO="sudo"
        ${SUDO} apt update
        ${SUDO} apt-get install -y python3-bloom fakeroot debhelper dh-python dpkg-dev apt-utils python3-yaml python3-catkin-pkg-modules
        rosdep fix-permissions
        rosdep update
        ;;
    release) set -euo pipefail; cmd_release "$@" ;;
    build)   set -euo pipefail; cmd_build "$@" ;;
    publish) set -euo pipefail; cmd_publish "$@" ;;
    *)
        echo "Usage: $0 {release|build|publish|--setup} ..." >&2
        exit 1
        ;;
esac
