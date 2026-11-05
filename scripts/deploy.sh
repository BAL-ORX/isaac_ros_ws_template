#!/usr/bin/env bash
# scripts/deploy.sh — build (and optionally push) the standalone deploy image.
# Invoked directly (no root wrapper) — this is a release action, not a daily
# dev command. See scripts/NOEDIT.md.
#
# Usage:
#   ./scripts/deploy.sh build   # build only, tag locally
#   ./scripts/deploy.sh push    # build + push to registry, as this platform's
#                               # half of a multi-arch tag
#
# Prerequisite: ./run_dev_orx.sh (or --rebuild) must have been run at least
# once, so ${REGISTRY}/${PROJECT_NAME}:dev exists locally as the base image.

set -euo pipefail

WORKSPACE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "${WORKSPACE}/config/project.env"
source "${WORKSPACE}/scripts/lib/common.sh"

DEV_IMAGE="${REGISTRY}/${PROJECT_NAME}:dev"
DEPLOY_IMAGE="${REGISTRY}/${PROJECT_NAME}:${DEPLOY_TAG:-deploy}"

ACTION="${1:-build}"

if ! docker image inspect "${DEV_IMAGE}" &>/dev/null; then
    echo "[deploy] ERROR: base image ${DEV_IMAGE} not found locally."
    echo "[deploy] Run ./run_dev_orx.sh (or --rebuild) first."
    exit 1
fi

mapfile -t LABELS < <(isaac_infra::oci_label_args)

echo "[deploy] Building ${DEPLOY_IMAGE} from base ${DEV_IMAGE}..."
docker build \
    -f "${WORKSPACE}/scripts/docker/Dockerfile.deploy" \
    --provenance=false \
    "${LABELS[@]}" \
    --build-arg BASE_IMAGE="${DEV_IMAGE}" \
    --build-arg LAUNCH_PKG="${LAUNCH_PKG}" \
    --build-arg LAUNCH_FILE="${LAUNCH_FILE}" \
    -t "${DEPLOY_IMAGE}" \
    "${WORKSPACE}"

if [[ "${ACTION}" == "push" ]]; then
    echo "[deploy] Pushing ${DEPLOY_IMAGE}..."
    isaac_infra::push_multiarch "${DEPLOY_IMAGE}"
fi
