#!/usr/bin/env bash
# REQ-001, REQ-007 / T-004 — Spec: specs/requirements.md#REQ-001
# Formats, validates and plan-tests the OpenTofu libvirt module with mocked providers.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../../iac"

mise exec -- tofu fmt -check -recursive
mise exec -- tofu init -backend=false -input=false >/dev/null
mise exec -- tofu validate
mise exec -- tofu test
