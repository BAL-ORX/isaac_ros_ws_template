# shellcheck shell=bash
# scripts/lib/registry.sh — shared helpers for scripts/package_registry.sh.
# Sourced, not executed. Mirrors lib/common.sh's isaac_infra:: convention, kept
# as a separate file since these are rosdep/apt-registry concerns, not
# docker-image-build concerns.

REGISTRY_PROJECT_ID="${REGISTRY_PROJECT_ID:-14021}"
REGISTRY_API="https://gitlab.uzh.ch/api/v4/projects/${REGISTRY_PROJECT_ID}/packages/generic"
# Per-platform apt-repo namespace: <distro>-<os_version>-<arch>/main, e.g.
# lyrical-noble-amd64 (workstation dev container) and lyrical-noble-arm64
# (Jetson). Each platform gets its own pool of .debs and its own
# Packages/Packages.gz/Release without touching any other. The ROS distro is
# part of the key because Jazzy and Lyrical share Ubuntu 24.04 noble.
isaac_infra::registry_platform_url() {
    local distro="$1" os_version="$2" arch="$3"
    echo "${REGISTRY_API}/${distro}-${os_version}-${arch}/main"
}

# rosdep key file for one ROS distro. rosdep's yaml format nests mappings by OS
# codename only, so two distros on noble need separate files.
isaac_infra::registry_rosdep_file() {
    echo "bal-orx-$1.yaml"
}

# The rosdep key file is not platform-specific (rosdep's yaml format already nests
# package mappings under <os_name>/<os_version>), so it lives in its own
# namespace, decoupled from any one platform's apt repo. Note there is no arch
# level in that format: amd64 and arm64 publishes both write the
# same ubuntu/noble entry, which is safe only because the debian package name
# is arch-independent (the arch lives in the .deb filename and the Packages
# stanza's Architecture: field). See "One rosdep entry for both architectures" in
# doc/template/ORX_PACKAGE_REGISTRY.md.
isaac_infra::registry_rosdep_url() {
    echo "${REGISTRY_API}/rosdep-index/main"
}

# Rename the binary package(s) bloom-generate just produced, in-place, by
# string-substituting the literal name across debian/control, debian/changelog
# and debian/rules. Operates only on bloom's generated *output* (a stable,
# documented artifact), not on bloom's Python internals — so it isn't tied to
# any particular bloom version's naming implementation.
# Args: $1 = path to the debian/ dir, $2 = string to insert (e.g. "orx").
isaac_infra::rename_debian_packages() {
    local debian_dir="$1" insert="$2"
    local control="${debian_dir}/control"
    local old new
    while IFS= read -r old; do
        # ros-<distro>-<name> -> ros-<distro>-<insert>-<name>
        new="$(echo "${old}" | sed -E "s/^(ros-[^-]+-)(.*)$/\1${insert}-\2/")"
        if [[ "${new}" == "${old}" ]]; then
            echo "[registry] WARNING: '${old}' doesn't match the expected ros-<distro>-<name> pattern, skipping rename" >&2
            continue
        fi
        echo "[registry] renaming ${old} -> ${new}"
        grep -rl --fixed-strings "${old}" "${debian_dir}" \
            | xargs -r sed -i "s/${old}/${new}/g"
    done < <(grep '^Package: ' "${control}" | awk '{print $2}')
}

# bloom-generate, with package.xml conditions evaluated against the
# environment as rosdep does, so that e.g. $ISAAC_ROS_PLATFORM conditions reach
# the .deb's Depends. bloom itself only knows ROS_VERSION, ROS_DISTRO and
# ROS_PYTHON_VERSION.
# Args: bloom-generate's arguments.
isaac_infra::bloom_generate() {
    python3 - "$@" <<'PYEOF'
import os
import sys

import bloom.generators.common as common
from bloom.commands.generate import main

bloom_context = common.package_conditional_context
common.package_conditional_context = lambda distro: {**os.environ, **bloom_context(distro)}
sys.argv[0] = 'bloom-generate'
sys.exit(main())
PYEOF
}

# Let dpkg-shlibdeps skip linked libraries without shlibs info, such as CUDA's
# or the JetPack ones the container runtime mounts. Runtime dependencies come
# from package.xml through rosdep either way.
# Args: $1 = bloom-generated debian/rules.
isaac_infra::tolerate_unpackaged_libs() {
    grep -q 'dh_shlibdeps -l' "$1" \
        || { echo "[registry] ERROR: no 'dh_shlibdeps -l' in $1" >&2; return 1; }
    sed -i 's/dh_shlibdeps -l/dh_shlibdeps --dpkg-shlibdeps-params=--ignore-missing-info -l/' "$1"
}

# Merge new dpkg-scanpackages output into the registry's existing Packages
# file, deduping by (Package, Version) so a republish of the same version
# replaces rather than duplicates. Never touches old .deb files — only the
# small text index.
# Args: $1 = old Packages file (may not exist / be empty), $2 = new entries
# file (dpkg-scanpackages output for just the .deb(s) being published),
# $3 = output path for the merged Packages file.
isaac_infra::merge_packages_index() {
    local old="$1" new="$2" out="$3"
    python3 - "${old}" "${new}" "${out}" <<'PYEOF'
import sys

def stanzas(path):
    try:
        with open(path) as f:
            text = f.read()
    except FileNotFoundError:
        return []
    return [s for s in text.split("\n\n") if s.strip()]

def key(stanza):
    pkg = ver = None
    for line in stanza.splitlines():
        if line.startswith("Package:"):
            pkg = line.split(":", 1)[1].strip()
        elif line.startswith("Version:"):
            ver = line.split(":", 1)[1].strip()
    return (pkg, ver)

old_path, new_path, out_path = sys.argv[1:4]
new_stanzas = stanzas(new_path)
new_keys = {key(s) for s in new_stanzas}
old_stanzas = [s for s in stanzas(old_path) if key(s) not in new_keys]

merged = old_stanzas + new_stanzas
with open(out_path, "w") as f:
    f.write("\n\n".join(merged))
    if merged:
        f.write("\n")
PYEOF
}

# Fetch a (possibly nonexistent) file from the registry. Echoes the local path
# on success; creates an empty file and echoes its path if the remote 404s, so
# callers can treat "doesn't exist yet" and "exists but empty" uniformly.
# Args: $1 = full URL, $2 = local destination path.
isaac_infra::fetch_optional() {
    local url="$1" dest="$2"
    if ! curl --fail --silent --location -o "${dest}" "${url}"; then
        : > "${dest}"
    fi
    echo "${dest}"
}

# Update (or create) the rosdep key file with a new package mapping.
# Args: $1 = rosdep yaml file (read + overwritten in place), $2 = rosdep key
# (the catkin package name), $3 = final debian package name, $4 = os_name
# (default ubuntu), $5 = os_version.
isaac_infra::update_rosdep_yaml() {
    local yaml_file="$1" rosdep_key="$2" deb_name="$3" os_name="${4:-ubuntu}" os_version="$5"
    python3 - "${yaml_file}" "${rosdep_key}" "${deb_name}" "${os_name}" "${os_version}" <<'PYEOF'
import sys
import yaml

yaml_file, rosdep_key, deb_name, os_name, os_version = sys.argv[1:6]

try:
    with open(yaml_file) as f:
        data = yaml.safe_load(f) or {}
except FileNotFoundError:
    data = {}

entry = data.setdefault(rosdep_key, {})
os_entry = entry.setdefault(os_name, {})
version_entry = os_entry.setdefault(os_version, {})
apt_entry = version_entry.setdefault("apt", {})
apt_entry["packages"] = [deb_name]

with open(yaml_file, "w") as f:
    yaml.safe_dump(data, f, default_flow_style=False, sort_keys=True)
PYEOF
}
