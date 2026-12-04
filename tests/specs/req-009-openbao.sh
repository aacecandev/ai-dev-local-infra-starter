#!/usr/bin/env bash
# REQ-009 / T-013 — Spec: specs/requirements.md#REQ-009
# infra-platform deploys OpenBao with static-seal auto-unseal and declarative self-initialization.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

fail=0
ok() { echo "ok   $1"; }
no() { echo "FAIL $1"; fail=1; }
has() { if grep -qE -- "$2" <<<"$1"; then ok "$3"; else no "$3"; fi; }
hasnt() { if grep -qE -- "$2" <<<"$1"; then no "$3"; else ok "$3"; fi; }

if ! out="$(mise exec -- kubectl kustomize kubernetes/infra-platform 2>&1)"; then
  echo "FAIL kubernetes/infra-platform does not build: $out"; exit 1
fi

has "$out" "url: oci://ghcr.io/openbao/charts/openbao$" "chart from the OpenBao OCI registry"
has "$out" "tag: 0.30.8$" "chart pinned to 0.30.8"
ns_openbao="$(awk 'BEGIN{RS="---"} /kind: Namespace\n/ && /\n  name: openbao\n/' <<<"$out")"
if [[ -z "$ns_openbao" ]]; then ok "namespace openbao comes from Talos (iac/openbao.tf), not Flux"; else no "namespace openbao must not be created by Flux"; fi
has "$out" 'current_key += "file:///openbao/bootstrap/unseal.key"' "static seal reads the bootstrap unseal key"
has "$out" "secretName: openbao-bootstrap" "bootstrap Secret mounted"
has "$out" 'path += "sys/auth/kubernetes"' "self-init enables Kubernetes auth"
has "$out" 'path += "sys/mounts/secret"' "self-init mounts KV at secret/"
has "$out" 'version += "2"' "KV version 2"
has "$out" 'path += "pki/issuers/import/bundle"' "self-init imports the local CA into PKI"
has "$out" 'path += "/openbao/bootstrap/ca-bundle.pem"' "CA bundle read from the mounted file"
has "$out" 'path += "pki/roles/ai-local-test"' "PKI role for ai.local.test"
has "$out" 'allowed_domains += \["ai.local.test"\]' "PKI role limited to ai.local.test"
has "$out" 'require_cn += false' "PKI role accepts SAN-only requests (cert-manager sends no CN)"
has "$out" 'env_var += "BAO_ADMIN_PASSWORD"' "admin password from the environment"
has "$out" "envName: BAO_ADMIN_PASSWORD" "admin password injected from the Secret"
has "$out" "storageClass: openebs-hostpath" "data on the default StorageClass"
has "$out" "runAsNonRoot: true" "pod runs as non-root (restricted)"
has "$out" "type: RuntimeDefault" "seccomp RuntimeDefault (restricted)"
has "$out" "- ALL" "capabilities dropped (restricted)"
has "$out" "enabled: false" "injector disabled"
hasnt "$out" "root_token|BEGIN (EC |)PRIVATE KEY" "no secret material in Git"
# REQ-005 / T-020: JupyterLab reads its own secrets (secret/jupyter/*) with its ServiceAccount.
jb="$(awk '/initialize "jupyter"/{f=1} f{print} f&&/^          }$/{exit}' <<<"$out")"
has "$jb" 'path += "sys/policies/acl/jupyter"' "policy jupyter created at init"
has "$jb" 'path \"secret/data/jupyter/\*\"' "policy reads secret/data/jupyter/*"
has "$jb" 'path \"secret/metadata/jupyter/\*\"' "policy lists secret/metadata/jupyter/*"
pol="$(awk '/<<-EOP/{f=1; next} /EOP$/{f=0} f' <<<"$jb")"
has "$pol" 'capabilities' "policy text found"
hasnt "$pol" '"create"|"update"|"delete"|"sudo"' "policy is read-only"
# T-043, T-046: the only platform entries JupyterLab may read are its datasets-db role and its
# MLflow user (no S3 keys).
has "$(grep -A2 'path "secret/data/platform/datasets-db/jupyter"' <<<"$pol")" 'capabilities = \["read"\]' "policy reads secret/data/platform/datasets-db/jupyter"
has "$(grep -A2 'path "secret/data/platform/mlflow/jupyter"' <<<"$pol")" 'capabilities = \["read"\]' "policy reads secret/data/platform/mlflow/jupyter"
hasnt "$(grep -oE 'path "secret/[a-z]+/platform[^"]*"' <<<"$pol" | grep -vE 'platform/(datasets-db|mlflow)/jupyter"')" "platform" "no other secret/platform path (no rustfs, owner, reader or MLflow admin)"
has "$jb" 'path += "auth/kubernetes/role/jupyter"' "Kubernetes auth role jupyter"
has "$jb" 'bound_service_account_names += \["jupyter"\]' "role bound to ServiceAccount jupyter"
has "$jb" 'bound_service_account_namespaces += \["jupyter"\]' "role bound to namespace jupyter"
# REQ-010 / T-027: tofu-controller runner role; the OpenTofu state passphrase is stored at init.
tb="$(awk '/initialize "tofu-runner"/{f=1} f{print} f&&/^          }$/{exit}' <<<"$out")"
hasnt "$tb" 'transit' "no transit engine (state encryption uses a pbkdf2 passphrase)"
tp="$(awk '/<<-EOP/{f=1; next} /EOP$/{f=0} f' <<<"$tb")"
has "$tp" 'path "secret/data/platform/\*"' "runner writes secret/data/platform/*"
has "$tp" 'path "secret/metadata/platform/\*"' "runner manages secret/metadata/platform/*"
has "$tp" 'path "secret/data/platform/tofu/\*"' "runner has an explicit rule for platform/tofu/*"
has "$(awk '/platform\/tofu\/\*/{getline; print}' <<<"$tp")" '"deny"' "runner cannot read or overwrite the state passphrase"
hasnt "$tp" '"sudo"|"delete"|sys/|auth/' "runner cannot delete or manage OpenBao"
has "$tb" 'path += "auth/kubernetes/role/tofu-runner"' "Kubernetes auth role tofu-runner"
has "$tb" 'bound_service_account_names += \["tf-runner"\]' "role bound to the tofu-controller runner ServiceAccount"
has "$tb" 'bound_service_account_namespaces += \["flux-system"\]' "role bound to flux-system, where every Terraform object and its runner live"
sb="$(awk '/initialize "secrets"/{f=1} f{print} f&&/^          }$/{exit}' <<<"$out")"
has "$sb" 'path += "secret/data/platform/tofu/state"' "state passphrase stored in secret/platform/tofu/state at init"
has "$sb" 'env_var += "BAO_TOFU_STATE_PASSPHRASE"' "passphrase read from the bootstrap Secret"
has "$out" 'envName: BAO_TOFU_STATE_PASSPHRASE' "OpenBao pod gets the passphrase from openbao-bootstrap"
exit $fail
