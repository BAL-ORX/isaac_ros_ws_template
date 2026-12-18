#!/usr/bin/env bash
# scripts/doctor.sh — executable form of the @validation suite documented in
# doc/template/ISAAC_ROS_SETUP.doclang.md. Run it after any template modification.
# See scripts/NOEDIT.md — part of the template's fixed mechanism.
#
# Usage:
#   ./scripts/doctor.sh              # contract + structure checks (the "unit test")
#   ./scripts/doctor.sh --env        # also report on this machine (advisory only)
#   ./scripts/doctor.sh --list       # list every check without running it
#   ./scripts/doctor.sh --quiet      # print failures only
#
# Exit status: 0 if every check passed, 1 if any failed. SKIP and WARN never
# affect the exit status, so this is safe to run in CI and from a git hook.
#
# Adding a constraint: add the row to @constraints in the doclang AND a
# check_<ID> function below. The `coverage` check fails if either is missing,
# which is what keeps the spec and this file from drifting apart.

# NOTE: deliberately no `pipefail`. Nearly every check here is
# `code_only <file> | grep -q <pattern>`, and `grep -q` exits the moment it
# matches, which SIGPIPEs the producer (exit 141). Under pipefail the pipeline
# would then report 141 — a failure — even though the match succeeded, and
# whether the producer finished writing first is pure timing. That made the
# suite intermittently report correct code as broken. Without pipefail each
# pipeline reports the consumer's status, which is what every check wants.
set -u

WORKSPACE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${WORKSPACE}" || exit 1

DOCLANG="doc/template/ISAAC_ROS_SETUP.doclang.md"

# ── Options ──────────────────────────────────────────────────────────────────
QUIET=false
LIST=false
RUN_ENV=false
for arg in "$@"; do
    case "${arg}" in
        --quiet|-q) QUIET=true ;;
        --list|-l)  LIST=true ;;
        --env)      RUN_ENV=true ;;
        --help|-h)  sed -n '2,18p' "${BASH_SOURCE[0]}" | sed 's/^# \?//'; exit 0 ;;
        *) echo "doctor: unknown argument '${arg}' (try --help)" >&2; exit 2 ;;
    esac
done

if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
    C_OK=$'\e[32m'; C_BAD=$'\e[31m'; C_SKIP=$'\e[33m'; C_DIM=$'\e[2m'; C_OFF=$'\e[0m'
else
    C_OK=""; C_BAD=""; C_SKIP=""; C_DIM=""; C_OFF=""
fi

# ── Reporting ────────────────────────────────────────────────────────────────
# A check function calls fail/skip/warn zero or more times. Saying nothing
# means it passed.
N_PASS=0; N_FAIL=0; N_SKIP=0; N_WARN=0
STATE=""            # set by fail/skip/warn for the check currently running
DETAILS=()

fail() { STATE="fail"; DETAILS+=("$*"); }
skip() { [[ "${STATE}" == "fail" ]] || STATE="skip"; DETAILS+=("$*"); }
warn() { [[ "${STATE}" == "fail" ]] || STATE="warn"; DETAILS+=("$*"); }
note() { DETAILS+=("$*"); }   # context only; never changes the verdict

run_check() {
    local id="$1" title="$2"
    STATE=""; DETAILS=()
    "check_${id}"
    local tag colour
    case "${STATE}" in
        fail) ((N_FAIL++)); tag="FAIL"; colour="${C_BAD}"  ;;
        skip) ((N_SKIP++)); tag="skip"; colour="${C_SKIP}" ;;
        warn) ((N_WARN++)); tag="warn"; colour="${C_SKIP}" ;;
        *)    ((N_PASS++)); tag="ok";   colour="${C_OK}"   ;;
    esac
    if [[ "${QUIET}" == true && "${STATE}" != "fail" ]]; then
        return
    fi
    printf '  %s%-4s%s  %-10s %s\n' "${colour}" "${tag}" "${C_OFF}" "${id}" "${title}"
    local line
    for line in "${DETAILS[@]}"; do
        printf '        %s%s%s\n' "${C_DIM}" "${line}" "${C_OFF}"
    done
}

# ── Helpers ──────────────────────────────────────────────────────────────────
# Inspect CODE, not prose. Most patterns below also occur in the explanatory
# comments of the very files being checked, so a naive grep over a whole file
# reports violations for a perfectly correct tree. (Named code_only, not code,
# because a bare `code` is also the VS Code CLI — an easy trap to fall into.)
code_only() { grep -vE '^[[:space:]]*#' "$@"; }

in_git()  { git rev-parse --is-inside-work-tree &>/dev/null; }
ignored() { git check-ignore -q "$1"; }

# Every Dockerfile the template builds from, for the "only here" constraints.
ALL_DOCKERFILES=()
for _f in scripts/docker/Dockerfile.* config/docker/Dockerfile.*; do
    [[ -f "${_f}" ]] && ALL_DOCKERFILES+=("${_f}")
done
unset _f

# ── Structural checks ────────────────────────────────────────────────────────
check_files() {
    local required=(
        config/project.env config/cyclone_profile.xml config/rosdep.yaml config/dockerargs
        config/docker/Dockerfile.project config/entrypoint_additions/README.md
        .dockerignore
        scripts/run_dev.sh scripts/launch.sh scripts/build_package.sh
        scripts/deploy.sh scripts/doctor.sh scripts/lib/common.sh
        scripts/docker/Dockerfile.orx scripts/docker/Dockerfile.deploy scripts/docker/rosdep.yaml
        scripts/NOEDIT.md scripts/TEMPLATE_VERSION
        scripts/entrypoint_additions/README.md
        run_dev_orx.sh launch_orx.sh build_package_orx.sh
    )
    local f
    for f in "${required[@]}"; do
        [[ -f "${f}" ]] || fail "missing: ${f}"
    done
}

executable_scripts() {
    printf '%s\n' scripts/run_dev.sh scripts/launch.sh scripts/build_package.sh \
        scripts/deploy.sh scripts/doctor.sh run_dev_orx.sh launch_orx.sh build_package_orx.sh
}

check_exec() {
    local f
    while read -r f; do
        [[ -f "${f}" ]] || continue
        [[ -x "${f}" ]] || fail "not executable: ${f}"
    done < <(executable_scripts)
}

check_syntax() {
    local f out
    while read -r f; do
        [[ -f "${f}" ]] || continue
        out="$(bash -n "${f}" 2>&1)" || fail "${f}: ${out}"
    done < <(executable_scripts; printf '%s\n' scripts/lib/common.sh \
        scripts/lib/registry.sh scripts/package_registry.sh)
}

# ── Constraint checks ────────────────────────────────────────────────────────
# C1 — comments are stripped before injection (see "Docker args loading"), so a
# commented-out mention is harmless; only a live one violates the constraint.
check_C1() {
    code_only config/dockerargs 2>/dev/null | grep -q 'CYCLONEDDS_URI' \
        && fail "CYCLONEDDS_URI is set in config/dockerargs; it is injected by run_dev/launch"
    return 0
}

check_C2() {
    code_only scripts/docker/Dockerfile.orx 2>/dev/null | grep -q 'rmw-cyclonedds-cpp' \
        || fail "ros-\${ROS_DISTRO}-rmw-cyclonedds-cpp is not installed in scripts/docker/Dockerfile.orx"
    code_only config/docker/Dockerfile.project 2>/dev/null | grep -q 'rmw-cyclonedds' \
        && fail "rmw-cyclonedds is installed in config/docker/Dockerfile.project; it belongs in Dockerfile.orx"
    return 0
}

check_C3() {
    local allowed="scripts/docker/Dockerfile.orx scripts/docker/Dockerfile.deploy"
    local f
    for f in "${ALL_DOCKERFILES[@]}"; do
        [[ " ${allowed} " == *" ${f} "* ]] && continue
        code_only "${f}" | grep -q 'rosdep install' \
            && fail "rosdep install in ${f}; only Dockerfile.orx and Dockerfile.deploy may call it"
    done
    return 0
}

check_C4() {
    local f
    for f in "${ALL_DOCKERFILES[@]}"; do
        [[ "${f}" == "scripts/docker/Dockerfile.deploy" ]] && continue
        code_only "${f}" | grep -q 'colcon build' \
            && fail "colcon build in ${f}; only Dockerfile.deploy may bake a build into the image"
    done
    return 0
}

check_C5() {
    grep -q "isaac_infra::discover_image_keys" scripts/lib/common.sh \
        || fail "isaac_infra::discover_image_keys not defined in common.sh"
    local f
    for f in scripts/run_dev.sh scripts/launch.sh; do
        grep -q "isaac_infra::discover_image_keys" "${f}" \
            || fail "${f} does not call isaac_infra::discover_image_keys"
    done
    # Removed in 0.2.0. Scoped to code in common.sh: discover_image_keys carries
    # a comment explaining the removal, and the docs discuss it at length, so a
    # repo-wide grep would flag the very prose documenting it.
    code_only scripts/lib/common.sh | grep -q 'src/\*/docker' \
        && fail "src/*/docker/ auto-discovery reappeared in common.sh; it was removed in 0.2.0"
    # Full key-sync comparison needs both generated artifacts to exist.
    local layers="scripts/.build_image_layers.yaml"
    local cli="scripts/.isaac-home/.config/isaac-ros-cli/config.yaml"
    if [[ ! -f "${layers}" || ! -f "${cli}" ]]; then
        skip "key sync not compared: run ./run_dev_orx.sh once to generate both configs"
        return 0
    fi
    local from_layers from_cli
    from_layers="$(awk '/^image_key_order:/{getline; gsub(/^ *- */,""); print; exit}' "${layers}" \
        | tr '.' '\n' | grep -v '^isaac_ros$' | paste -sd, -)"
    from_cli="$(awk '/additional_image_keys:/{f=1;next} f&&/^ *- /{gsub(/^ *- */,"");print;next} f{exit}' "${cli}" \
        | paste -sd, -)"
    [[ "${from_layers}" == "${from_cli}" ]] \
        || fail "key order differs: build_image_layers=[${from_layers}] cli_config=[${from_cli}]"
    return 0
}

check_C6() {
    local decl
    decl="$(code_only scripts/lib/common.sh | grep -F 'IMAGE_CONTEXT_OVERRIDES')"
    grep -q '\[isaac_ros\]' <<<"${decl}" || fail "no context_override declared for isaac_ros"
    grep -q '\[orx\]'       <<<"${decl}" || fail "no context_override declared for orx"
    return 0
}

check_C7() {
    local d
    for d in 'build/' 'install/' 'log/' '.git/'; do
        grep -qxF "${d}" .dockerignore 2>/dev/null \
            || fail ".dockerignore does not exclude ${d}"
    done
}

check_C8() {
    code_only scripts/lib/common.sh | grep -F 'IMAGE_CONTEXT_OVERRIDES' | grep -q '\[project\]' \
        && fail "project has a context_override; it must default to config/docker/"
    local layers="scripts/.build_image_layers.yaml"
    if [[ ! -f "${layers}" ]]; then
        skip "generated overrides not inspected: run ./run_dev_orx.sh once"
        return 0
    fi
    local key
    while read -r key; do
        case "${key}" in isaac_ros|orx) continue ;; esac
        fail "key '${key}' has a context_override; it must default to config/docker/"
    done < <(awk '/^context_overrides:/{f=1;next}
                  f && /^[[:space:]]+[A-Za-z_]+:/{k=$1; sub(/:$/,"",k); print k; next}
                  f && /^[^[:space:]]/{exit}' "${layers}")
    return 0
}

check_C9() {
    skip "downstream-only: after a template sync, verify with 'git diff template/template/main -- scripts/'"
}

check_C10() {
    local fn
    for fn in isaac_infra::activate_build isaac_infra::activate_start isaac_infra::require_cli_version; do
        code_only scripts/lib/common.sh | grep -q "^${fn}()" \
            || fail "${fn} not defined in common.sh"
    done
    code_only scripts/lib/common.sh | grep -qF 'ISAAC_ROS_WS="${WORKSPACE}/scripts"' \
        || fail "build pass does not pin ISAAC_ROS_WS to WORKSPACE/scripts"
    code_only scripts/lib/common.sh | grep -qF 'ISAAC_ROS_WS="${WORKSPACE}"' \
        || fail "launch pass does not pin ISAAC_ROS_WS to WORKSPACE"
    local f
    for f in scripts/run_dev.sh scripts/launch.sh; do
        code_only "${f}" | grep -q 'isaac-ros activate' \
            && fail "${f} calls isaac-ros activate inline instead of via the helpers"
        code_only "${f}" | grep -q 'ISAAC_DIR' \
            && fail "${f} sets ISAAC_DIR, which CLI 2.4.0+ ignores"
    done
    return 0
}

check_C10a() {
    code_only scripts/lib/common.sh | grep -q 'isaac-ros activate --build-only' \
        || fail "activate_build does not use --build-only"
    code_only scripts/lib/common.sh | grep -q 'isaac-ros activate --start-only' \
        || fail "activate_start does not use --start-only"
    # doctor.sh is excluded: it is the checker, so it necessarily names the very
    # symbols it forbids, in both the patterns and the messages below.
    local f
    while read -r f; do
        [[ "${f}" == "scripts/doctor.sh" ]] && continue
        code_only "${f}" | grep -q 'run_dev\.py' \
            && fail "${f} invokes run_dev.py directly (private CLI surface)"
        code_only "${f}" | grep -q 'isaac_ros_cli' \
            && fail "${f} uses the private isaac_ros_cli package"
    done < <(find scripts -name '*.sh' -o -name '*.py')
    return 0
}

check_C10b() {
    code_only scripts/lib/common.sh scripts/run_dev.sh scripts/launch.sh \
        | grep -q -- '--build-only.*--use-cached-build-image\|--use-cached-build-image.*--build-only' \
        && fail "--build-only combined with --use-cached-build-image; the build would silently no-op"
    return 0
}

check_C10c() {
    local f
    for f in scripts/run_dev.sh scripts/launch.sh; do
        grep -q "isaac_infra::require_cli_version" "${f}" \
            || fail "${f} does not call isaac_infra::require_cli_version"
    done
}

check_C10d() {
    local fn
    for fn in isaac_infra::mirror_workspace_for_lfs_check isaac_infra::unmirror_workspace_for_lfs_check; do
        code_only scripts/lib/common.sh | grep -q "^${fn}()" \
            || fail "${fn} not defined in common.sh"
    done

    # Order is the whole point: mirror, then the CLI call, then unmirror.
    local body n_mirror n_activate n_unmirror
    body="$(code_only scripts/lib/common.sh | sed -n '/^isaac_infra::activate_build()/,/^}/p')"
    n_mirror="$(grep -n 'isaac_infra::mirror_workspace_for_lfs_check' <<<"${body}" | head -1 | cut -d: -f1)"
    n_activate="$(grep -n 'isaac-ros activate' <<<"${body}" | head -1 | cut -d: -f1)"
    n_unmirror="$(grep -n 'isaac_infra::unmirror_workspace_for_lfs_check' <<<"${body}" | head -1 | cut -d: -f1)"
    [[ -n "${n_mirror}" ]]   || fail "activate_build does not mirror before isaac-ros activate"
    [[ -n "${n_unmirror}" ]] || fail "activate_build does not unmirror after isaac-ros activate"
    if [[ -n "${n_mirror}" && -n "${n_activate}" && "${n_mirror}" -gt "${n_activate}" ]]; then
        fail "activate_build mirrors after the CLI call, too late to affect it"
    fi
    if [[ -n "${n_unmirror}" && -n "${n_activate}" && "${n_unmirror}" -lt "${n_activate}" ]]; then
        fail "activate_build unmirrors before the CLI call"
    fi
    grep -q 'return "${rc}"' <<<"${body}" \
        || fail "activate_build does not preserve the CLI exit status across the cleanup"

    # A blanket glob would also mirror build/, install/ and log/, and a
    # .gitignore rule ending in / never matches a symlink to a directory.
    code_only scripts/lib/common.sh | grep -qF '"${WORKSPACE}"/*/' \
        && fail "LFS mirror uses a blanket WORKSPACE/*/ glob instead of git lfs ls-files"

    # Cleanup makes the links transient, but an interrupted build leaves them
    # behind, so every directory that would be mirrored must be gitignored.
    if ! command -v git-lfs &>/dev/null || ! in_git; then
        skip "git-lfs unavailable or not a git work tree; mirror targets unchecked"
        return 0
    fi
    local d found=false
    for d in $(git lfs ls-files 2>/dev/null | sed -n 's|^[0-9a-f]* [-*] ||p' | cut -d/ -f1 | sort -u); do
        [[ -n "${d}" && "${d}" != "scripts" && -d "${d}" ]] || continue
        found=true
        ignored "scripts/${d}" || fail "scripts/${d} (LFS mirror target) is not gitignored"
    done
    [[ "${found}" == true ]] || note "no LFS-bearing top-level directory here; nothing would be mirrored"
    return 0
}

check_C10e() {
    code_only scripts/lib/common.sh | grep -q '^isaac_infra::clear_global_cache()' \
        || fail "isaac_infra::clear_global_cache is not defined in common.sh"

    # `isaac-ros activate` always exits 0, so the verdict has to come from the
    # global cache tag: clear it before the CLI call, probe it after.
    local body n_clear n_activate n_probe n_abort
    body="$(code_only scripts/lib/common.sh | sed -n '/^isaac_infra::activate_build()/,/^}/p')"
    n_clear="$(grep -n 'isaac_infra::clear_global_cache' <<<"${body}" | head -1 | cut -d: -f1)"
    n_activate="$(grep -n 'isaac-ros activate' <<<"${body}" | head -1 | cut -d: -f1)"
    n_probe="$(grep -n 'docker image inspect "${CACHED}"' <<<"${body}" | tail -1 | cut -d: -f1)"
    n_abort="$(grep -n 'return 1' <<<"${body}" | tail -1 | cut -d: -f1)"

    if [[ -z "${n_clear}" ]]; then
        fail "activate_build does not clear the global cache tag before building"
    elif [[ -n "${n_activate}" && "${n_clear}" -gt "${n_activate}" ]]; then
        fail "activate_build clears the global cache tag after the CLI call, defeating the probe"
    fi

    if [[ -z "${n_probe}" ]]; then
        fail "activate_build never re-inspects the global cache tag, so a failed build looks like a success"
    elif [[ -n "${n_activate}" && "${n_probe}" -lt "${n_activate}" ]]; then
        fail "activate_build probes the global cache tag before the CLI call, too early to be a verdict"
    fi

    [[ -n "${n_abort}" && -n "${n_activate}" && "${n_abort}" -gt "${n_activate}" ]] \
        || fail "activate_build has no post-build failure return, so callers cannot abort"

    # An untested call is what lets `set -e` fire. `if activate_build`,
    # `activate_build || true` and friends would silently restore the old bug.
    grep -q '^set -euo pipefail' scripts/run_dev.sh \
        || fail "scripts/run_dev.sh does not use 'set -euo pipefail'; a failed build would not abort it"
    local line
    while read -r line; do
        [[ "${line}" =~ (^|[[:space:]])(if|elif|while|until|!)[[:space:]]|\|\||\&\& ]] \
            && fail "scripts/run_dev.sh tests activate_build's status, so set -e cannot abort on it: ${line}"
    done < <(code_only scripts/run_dev.sh | grep 'isaac_infra::activate_build' | sed 's/^[[:space:]]*//')
    return 0
}

check_C10f() {
    code_only scripts/lib/common.sh | grep -q '^isaac_infra::drop_composed_images()' \
        || fail "isaac_infra::drop_composed_images is not defined in common.sh"

    # The CLI reuses any local image under the composed name, so only an
    # untag before the CLI call forces a build.
    local body n_drop n_activate
    body="$(code_only scripts/lib/common.sh | sed -n '/^isaac_infra::activate_build()/,/^}/p')"
    n_drop="$(grep -n 'isaac_infra::drop_composed_images' <<<"${body}" | head -1 | cut -d: -f1)"
    n_activate="$(grep -n 'isaac-ros activate' <<<"${body}" | head -1 | cut -d: -f1)"
    if [[ -z "${n_drop}" ]]; then
        fail "activate_build does not drop composed images, so the CLI may reuse a stale one"
    elif [[ -n "${n_activate}" && "${n_drop}" -gt "${n_activate}" ]]; then
        fail "activate_build drops composed images after the CLI call, too late to force a build"
    fi
    return 0
}

check_C11() {
    local f
    for f in scripts/run_dev.sh scripts/launch.sh; do
        grep -q "isaac_infra::build_docker_args_file" "${f}" \
            || fail "${f} does not use the shared dockerargs builder"
    done
    [[ -f scripts/.isaac_ros_dev-dockerargs ]] \
        && fail "scripts/.isaac_ros_dev-dockerargs exists; this template must never maintain it"
    return 0
}

check_C12() {
    local fn
    for fn in isaac_infra::set_image_vars isaac_infra::consistency_guard isaac_infra::stamp_global_cache; do
        grep -q "${fn}" scripts/lib/common.sh || fail "${fn} not defined in common.sh"
        grep -q "${fn}" scripts/run_dev.sh    || fail "${fn} not called from run_dev.sh"
        grep -q "${fn}" scripts/launch.sh     || fail "${fn} not called from launch.sh"
    done
}

check_C13() {
    if ! in_git; then skip "not a git work tree; cannot check gitignore state"; return 0; fi
    local f
    for f in scripts/.isaac-home/.config/isaac-ros-cli/config.yaml \
             scripts/.build_image_layers.yaml scripts/.isaac_ros_common-config; do
        ignored "${f}" || fail "${f} is not gitignored"
    done
    [[ -e scripts/.isaac-ros-cli ]] \
        && fail "stale pre-0.3.0 scripts/.isaac-ros-cli/ present; it outranks the USER-scope config"
    return 0
}

check_C14() {
    [[ -f scripts/.build_image_layers.yaml ]] || { skip "not generated yet"; return 0; }
    grep -q 'Dockerfile.deploy' scripts/.build_image_layers.yaml \
        && fail "Dockerfile.deploy is referenced from .build_image_layers.yaml"
    return 0
}

check_C15() {
    local v
    for v in LAUNCH_PKG LAUNCH_FILE; do
        grep -qE "^ARG ${v}" scripts/docker/Dockerfile.deploy \
            || fail "${v} is not an ARG in Dockerfile.deploy (no build-time default)"
        grep -qE "^ENV ${v}=" scripts/docker/Dockerfile.deploy \
            || fail "${v} is not an ENV in Dockerfile.deploy (not overridable at run time)"
    done
}

check_C16() {
    local layers="scripts/.build_image_layers.yaml"
    [[ -f "${layers}" ]] || { skip "run ./run_dev_orx.sh once to generate it"; return 0; }
    local n
    n="$(awk '/^image_key_order:/{f=1;next} f&&/^ *- /{c++;next} f&&!/^ *- /{exit} END{print c+0}' "${layers}")"
    [[ "${n}" == "1" ]] \
        || fail "image_key_order has ${n} entries; the CLI silently ignores all but the first"
}

check_C18() {
    grep -q "isaac_infra::render_common_config" scripts/lib/common.sh \
        || fail "isaac_infra::render_common_config not defined in common.sh"
    code_only scripts/lib/common.sh | grep -qF 'local dirs=(docker ../config/docker /etc/isaac-ros-cli/docker)' \
        || fail "search dirs are not ordered docker, ../config/docker, /etc/isaac-ros-cli/docker"
    if [[ -f scripts/.isaac_ros_common-config ]] && grep -q '[*?]' scripts/.isaac_ros_common-config; then
        fail "scripts/.isaac_ros_common-config contains a glob character; the CLI does not expand them"
    fi
}

check_C19() {
    [[ -f scripts/TEMPLATE_VERSION ]] || { fail "scripts/TEMPLATE_VERSION is missing"; return 0; }
    [[ "$(wc -l < scripts/TEMPLATE_VERSION)" -le 1 ]] \
        && grep -qE '^[0-9]+\.[0-9]+\.[0-9]+$' scripts/TEMPLATE_VERSION \
        || fail "scripts/TEMPLATE_VERSION is not a single semver line"
    [[ -f CHANGELOG.md ]] \
        && fail "CHANGELOG.md exists; git history on the template's main is the source of truth"
    return 0
}

check_C20() {
    grep -q "isaac_infra::isolated_home" scripts/lib/common.sh \
        || fail "isaac_infra::isolated_home not defined in common.sh"
    local f home_line xauth_line config_line
    for f in scripts/run_dev.sh scripts/launch.sh; do
        grep -q "isaac_infra::isolated_home" "${f}" \
            || { fail "${f} does not call isaac_infra::isolated_home"; continue; }
        # setup_xauth reads the real ~/.Xauthority, so it must run BEFORE $HOME moves.
        xauth_line="$(grep -n 'isaac_infra::setup_xauth' "${f}" | head -1 | cut -d: -f1)"
        home_line="$(grep -n '^HOME=.*isaac_infra::isolated_home' "${f}" | head -1 | cut -d: -f1)"
        if [[ -n "${xauth_line}" && -n "${home_line}" && "${xauth_line}" -gt "${home_line}" ]]; then
            fail "${f}: setup_xauth (line ${xauth_line}) runs after the HOME override (line ${home_line})"
        fi
        # Docker finds registry logins under $HOME/.docker unless DOCKER_CONFIG pins them.
        config_line="$(grep -n '^export DOCKER_CONFIG=' "${f}" | head -1 | cut -d: -f1)"
        if [[ -z "${config_line}" || -z "${home_line}" || "${config_line}" -gt "${home_line}" ]]; then
            fail "${f}: DOCKER_CONFIG is not exported before the HOME override"
        fi
    done
    if in_git; then
        ignored scripts/.isaac-home/ || fail "scripts/.isaac-home/ is not gitignored"
    fi
    return 0
}

check_C21() {
    grep -q "isaac_infra::check_entrypoint_additions" scripts/lib/common.sh \
        || fail "isaac_infra::check_entrypoint_additions not defined in common.sh"
    local f
    for f in scripts/run_dev.sh scripts/launch.sh; do
        grep -q "isaac_infra::check_entrypoint_additions" "${f}" \
            || fail "${f} does not call isaac_infra::check_entrypoint_additions"
    done
    local d base
    for d in scripts/entrypoint_additions config/entrypoint_additions; do
        for f in "${d}"/*.sh; do
            [[ -f "${f}" ]] || continue
            base="$(basename "${f}")"
            [[ "${base}" =~ ^[0-9]{2}-.+\.sh$ ]] || fail "${d}/${base} does not match NN-name.sh"
        done
    done
}

check_C22() {
    local f base prefix
    for f in scripts/entrypoint_additions/*.sh; do
        [[ -f "${f}" ]] || continue
        base="$(basename "${f}")"; prefix="${base:0:2}"
        [[ "${prefix}" =~ ^[0-9]{2}$ ]] || continue   # naming itself is C21's job
        ((10#${prefix} <= 49)) || fail "scripts/entrypoint_additions/${base} uses ${prefix}, outside 00-49"
    done
    for f in config/entrypoint_additions/*.sh; do
        [[ -f "${f}" ]] || continue
        base="$(basename "${f}")"; prefix="${base:0:2}"
        [[ "${prefix}" =~ ^[0-9]{2}$ ]] || continue
        ((10#${prefix} >= 50)) || fail "config/entrypoint_additions/${base} uses ${prefix}, outside 50-99"
    done
}

check_C23() {
    local f base
    declare -A seen=()
    for f in scripts/entrypoint_additions/*.sh; do
        [[ -f "${f}" ]] && seen["$(basename "${f}")"]=1
    done
    for f in config/entrypoint_additions/*.sh; do
        [[ -f "${f}" ]] || continue
        base="$(basename "${f}")"
        [[ -n "${seen[${base}]:-}" ]] \
            && fail "${base} exists in both entrypoint_additions dirs; the second COPY would overwrite the first"
    done
    return 0
}

check_C25() {
    local calls
    calls="$(code_only scripts/launch.sh | grep 'build_package\.sh')"
    if [[ -z "${calls}" ]]; then
        fail "launch.sh never calls build_package.sh"
    elif grep -v 'gosu "\\*${USERNAME}"' <<<"${calls}" | grep -q .; then
        fail "launch.sh runs build_package.sh as root; wrap it in gosu \"\${USERNAME}\""
    fi
    code_only scripts/launch.sh | grep -q 'export PYTHONDONTWRITEBYTECODE=1' \
        || fail "launch.sh runs ros2 launch as root without PYTHONDONTWRITEBYTECODE=1"
}

# GitLab resolves `image:` before any script runs, so the CI templates cannot
# source config/project.env for the dev image name — .gitlab-ci.yml restates it
# as ORX_DEV_IMAGE. This is the cross-check that keeps the restatement honest.
check_C24() {
    local ci=".gitlab-ci.yml"
    [[ -f "${ci}" ]] || { skip "no ${ci}; this project does not use the CI templates"; return 0; }

    local declared
    declared="$(sed -n 's/^[[:space:]]*ORX_DEV_IMAGE:[[:space:]]*"\{0,1\}\([^"#]*\)"\{0,1\}.*/\1/p' \
        "${ci}" | head -1 | sed 's/[[:space:]]*$//')"
    [[ -n "${declared}" ]] || { skip "${ci} sets no ORX_DEV_IMAGE; no template that needs it is enabled"; return 0; }

    [[ -f config/project.env ]] || { skip "config/project.env missing; nothing to compare against"; return 0; }
    local expected
    expected="$( . config/project.env >/dev/null 2>&1 && echo "${REGISTRY}/${PROJECT_NAME}:dev" )"

    [[ "${declared}" == "${expected}" ]] \
        || fail "${ci} sets ORX_DEV_IMAGE=${declared}, but config/project.env gives ${expected}"
    return 0
}

# ── Repository hygiene ───────────────────────────────────────────────────────
# Each pattern brackets one character (project[_]orx, ...) so this file does
# not match itself when the scan reaches it.
check_stale() {
    local hits
    hits="$(grep -rn 'project[_]orx\.env\|Dockerfile[.]dependency\|deploy[_]orx\.sh' \
        --include='*.sh' --include='*.py' --include='*.yaml' --include='*.md' \
        --exclude-dir=.git --exclude-dir=build --exclude-dir=install --exclude-dir=log \
        . 2>/dev/null)"
    if [[ -n "${hits}" ]]; then
        local line
        while read -r line; do fail "${line}"; done <<<"${hits}"
    fi
}

# The keystone: the doclang's @constraints table and the checks above must
# describe the same set. Either side drifting is itself a failure.
check_coverage() {
    [[ -f "${DOCLANG}" ]] || { skip "${DOCLANG} not found"; return 0; }
    local documented implemented id
    documented="$(grep -oE '^\| C[0-9]+[a-z]* ' "${DOCLANG}" | tr -d '| ' | sort -u)"
    implemented="$(declare -F | awk '{print $3}' | grep '^check_C' | sed 's/^check_//' | sort -u)"
    for id in ${documented}; do
        grep -qx "${id}" <<<"${implemented}" \
            || fail "${id} is in the @constraints table but has no check_${id} in doctor.sh"
    done
    for id in ${implemented}; do
        grep -qx "${id}" <<<"${documented}" \
            || fail "check_${id} exists but ${id} is not in the @constraints table"
    done
}

# ── Environment (advisory: never affects exit status) ────────────────────────
check_ENV_docker() {
    command -v docker &>/dev/null || { warn "docker not on PATH"; return 0; }
    docker info &>/dev/null || warn "docker daemon not reachable by this user"
}

check_ENV_cli() {
    local min have
    min="$(grep -oP 'ISAAC_CLI_MIN_VERSION="\K[^"]+' scripts/lib/common.sh 2>/dev/null)"
    command -v isaac-ros &>/dev/null || { warn "isaac-ros not on PATH"; return 0; }
    have="$(dpkg-query -W -f='${Version}' isaac-ros-cli 2>/dev/null)"
    [[ -n "${have}" ]] || { warn "isaac-ros-cli not installed via dpkg; version unverifiable"; return 0; }
    dpkg --compare-versions "${have}" ge "${min:-2.7.0}" \
        || warn "isaac-ros-cli ${have} is older than the required ${min:-2.7.0}"
}

check_ENV_rmem() {
    local want=10485760 have
    have="$(sysctl -n net.core.rmem_max 2>/dev/null)" || { warn "cannot read net.core.rmem_max"; return 0; }
    ((have >= want)) || warn "net.core.rmem_max=${have} < ${want} required by cyclone_profile.xml"
}

check_ENV_nic() {
    local nic
    nic="$(grep -oP 'NetworkInterface name="\K[^"]+' config/cyclone_profile.xml 2>/dev/null | head -1)"
    [[ -n "${nic}" ]] || { warn "no NetworkInterface name in config/cyclone_profile.xml"; return 0; }
    ip link show "${nic}" &>/dev/null || { warn "DDS interface '${nic}' does not exist on this host"; return 0; }
    [[ "${nic}" == "lo" ]] && warn "DDS interface is 'lo': this host cannot reach another machine's ROS graph"
    return 0
}

# ── Registry ─────────────────────────────────────────────────────────────────
CHECKS=(
    "files|repository has every file the template requires"
    "exec|entry-point scripts are executable"
    "syntax|every shell script parses"
    "C1|CYCLONEDDS_URI stays out of config/dockerargs"
    "C2|rmw_cyclonedds_cpp lives in Dockerfile.orx, not .project"
    "C3|rosdep install confined to Dockerfile.orx and .deploy"
    "C4|colcon build confined to Dockerfile.deploy"
    "C5|image keys come from one discovery pass"
    "C6|isaac_ros and orx keep their fixed context_overrides"
    "C7|.dockerignore excludes the colcon artefacts"
    "C8|project and vendor layers build from config/docker/"
    "C9|scripts/ is untouched downstream"
    "C10|two-pass activate pins ISAAC_ROS_WS per pass"
    "C10a|build and launch stay separate, on public flags"
    "C10b|--build-only never pairs with --use-cached-build-image"
    "C10c|CLI version guarded before any activate"
    "C10d|git-LFS mirror wraps the build pass"
    "C10e|failed builds abort instead of launching a stale image"
    "C10f|stale composed images are untagged before building"
    "C11|dockerargs injected via the shared builder"
    "C12|cache-tag logic centralised in common.sh"
    "C13|generated CLI configs are gitignored"
    "C14|Dockerfile.deploy stays out of the CLI build"
    "C15|LAUNCH_PKG/LAUNCH_FILE are ARG and ENV"
    "C16|image_key_order holds exactly one entry"
    "C18|search dirs are literal paths in a fixed order"
    "C19|TEMPLATE_VERSION is a single semver line"
    "C20|isolated HOME, applied after setup_xauth"
    "C21|entrypoint additions are named NN-name.sh"
    "C22|prefix ranges 00-49 template, 50-99 project"
    "C23|no basename shared across the two additions dirs"
    "C24|CI's ORX_DEV_IMAGE matches config/project.env"
    "C25|launch.sh leaves no root-owned files in the workspace"
    "stale|no references to renamed or removed files"
    "coverage|@constraints and doctor.sh describe the same set"
)

ENV_CHECKS=(
    "ENV_docker|docker is installed and reachable"
    "ENV_cli|isaac-ros-cli meets the minimum version"
    "ENV_rmem|net.core.rmem_max is large enough for CycloneDDS"
    "ENV_nic|the configured DDS interface exists here"
)

# ── Main ─────────────────────────────────────────────────────────────────────
main() {
    local entry id title
    if [[ "${LIST}" == true ]]; then
        for entry in "${CHECKS[@]}" "${ENV_CHECKS[@]}"; do
            printf '  %-9s %s\n' "${entry%%|*}" "${entry#*|}"
        done
        return 0
    fi

    printf '%sTemplate %s — %s%s\n' "${C_DIM}" "$(cat scripts/TEMPLATE_VERSION 2>/dev/null || echo '?')" \
        "${WORKSPACE}" "${C_OFF}"
    for entry in "${CHECKS[@]}"; do
        id="${entry%%|*}"; title="${entry#*|}"
        run_check "${id}" "${title}"
    done

    if [[ "${RUN_ENV}" == true ]]; then
        printf '%s  -- this machine (advisory) --%s\n' "${C_DIM}" "${C_OFF}"
        for entry in "${ENV_CHECKS[@]}"; do
            id="${entry%%|*}"; title="${entry#*|}"
            run_check "${id}" "${title}"
        done
    fi

    printf '\n  %d passed, %s%d failed%s, %d skipped' \
        "${N_PASS}" "$([[ ${N_FAIL} -gt 0 ]] && echo "${C_BAD}")" "${N_FAIL}" "${C_OFF}" "${N_SKIP}"
    [[ "${RUN_ENV}" == true ]] && printf ', %d advisory' "${N_WARN}"
    printf '\n'
    ((N_FAIL == 0))
}

main
