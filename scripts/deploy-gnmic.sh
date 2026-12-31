#!/usr/bin/env bash

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

SOURCE_CONFIG="${REPO_ROOT}/config/gnmic/gnmic.yaml"
SOURCE_QUADLET="${REPO_ROOT}/quadlets/gnmic.container"

RUNTIME_DIR="/etc/noc/gnmic"
QUADLET_DIR="/etc/containers/systemd"

if [[ $EUID -ne 0 ]]; then
    echo "ERROR: Run this script with sudo." >&2
    exit 1
fi

if [[ ! -f "${SOURCE_CONFIG}" ]]; then
    echo "ERROR: Missing ${SOURCE_CONFIG}" >&2
    exit 1
fi

if [[ ! -f "${SOURCE_QUADLET}" ]]; then
    echo "ERROR: Missing ${SOURCE_QUADLET}" >&2
    exit 1
fi

if [[ ! -f "${RUNTIME_DIR}/gnmic.env" ]]; then
    echo "ERROR: Missing runtime credentials file:"
    echo "       ${RUNTIME_DIR}/gnmic.env"
    exit 1
fi

if [[ ! -d "${RUNTIME_DIR}/tls" ]]; then
    echo "ERROR: Missing TLS directory:"
    echo "       ${RUNTIME_DIR}/tls"
    exit 1
fi

install -d -m 0750 -o root -g root "${RUNTIME_DIR}"
install -d -m 0755 -o root -g root "${QUADLET_DIR}"

install -m 0600 -o root -g root \
    "${SOURCE_CONFIG}" \
    "${RUNTIME_DIR}/gnmic.yaml"

install -m 0644 -o root -g root \
    "${SOURCE_QUADLET}" \
    "${QUADLET_DIR}/gnmic.container"

restorecon -Rv "${RUNTIME_DIR}" "${QUADLET_DIR}" >/dev/null || true

systemctl daemon-reload
systemctl restart gnmic.service

systemctl --no-pager --full status gnmic.service 
