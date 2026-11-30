#!/usr/bin/env bash
# REQ-001 / T-007 — Delete the VM, its volumes, the storage pool and the libvirt network.
# OpenTofu asks for confirmation; pass -auto-approve to skip it. .secrets/ is kept, so the next
# `mise run up` reuses the same CA and OpenBao keys (OpenBao data is lost with the VM disk).
#
# Test override: UP_IAC_DIR.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${UP_IAC_DIR:-$root/iac}"
tofu destroy -input=false "$@"
