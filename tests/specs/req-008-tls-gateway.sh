#!/usr/bin/env bash
# REQ-008, REQ-009 / T-011 — Spec: specs/requirements.md#REQ-008
# cert-manager issues the wildcard certificate through OpenBao PKI; the Cilium Gateway serves HTTPS
# on 192.168.200.200 and redirects HTTP.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."

fail=0
ok() { echo "ok   $1"; }
no() { echo "FAIL $1"; fail=1; }
has() { if grep -qE -- "$2" <<<"$1"; then ok "$3"; else no "$3"; fi; }
doc() { awk -v k="kind: $2" -v n="  name: $3" 'BEGIN{RS="---"} index($0, k"\n") && index($0, n"\n")' <<<"$1"; }

ip="$(mise exec -- kubectl kustomize kubernetes/infra-platform)"
pc="$(mise exec -- kubectl kustomize kubernetes/platform-config)"

# cert-manager (infra-platform)
has "$ip" "url: oci://quay.io/jetstack/charts/cert-manager$" "cert-manager chart from its OCI registry"
has "$ip" "tag: v1.21.3$" "cert-manager pinned to v1.21.3"
has "$ip" "enabled: true" "cert-manager installs its CRDs"
sa="$(doc "$ip" ServiceAccount openbao-issuer)"
has "$sa" "namespace: cert-manager" "issuer ServiceAccount openbao-issuer in cert-manager"
role="$(doc "$ip" Role openbao-issuer-token)"
has "$role" "serviceaccounts/token" "cert-manager may request tokens..."
has "$role" "- openbao-issuer" "...only for openbao-issuer"

# OpenBao self-init
has "$ip" 'path += "sys/policies/acl/cert-manager"' "self-init creates the cert-manager policy"
has "$ip" 'path "pki/sign/ai-local-test"' "policy allows signing with the ai-local-test role"
has "$ip" 'path += "auth/kubernetes/role/cert-manager"' "self-init creates the cert-manager role"
has "$ip" 'bound_service_account_names += \["openbao-issuer"\]' "role bound to openbao-issuer"

# Issuer, certificate, Gateway (platform-config)
ci="$(doc "$pc" ClusterIssuer openbao)"
has "$ci" "server: http://openbao.openbao.svc:8200" "ClusterIssuer uses the in-cluster OpenBao"
has "$ci" "path: pki/sign/ai-local-test" "ClusterIssuer signs with the ai-local-test role"
has "$ci" "role: cert-manager" "ClusterIssuer authenticates with the cert-manager role"
cert="$(doc "$pc" Certificate wildcard-ai-local-test)"
has "$cert" "- '\*.ai.local.test'|- \"\*.ai.local.test\"|- \*.ai.local.test" "wildcard certificate for *.ai.local.test"
has "$cert" "name: openbao" "certificate issued by the openbao ClusterIssuer"
gw="$(doc "$pc" Gateway main)"
has "$gw" "gatewayClassName: cilium" "Gateway uses the Cilium GatewayClass"
has "$gw" "lbipam.cilium.io/ips: 192.168.200.200" "Gateway pinned to 192.168.200.200"
has "$gw" "port: 443" "HTTPS listener"
has "$gw" "name: wildcard-ai-local-test-tls" "HTTPS listener uses the wildcard certificate"
has "$gw" "port: 80" "HTTP listener"
redir="$(doc "$pc" HTTPRoute https-redirect)"
has "$redir" "scheme: https" "HTTP is redirected to HTTPS"
has "$redir" "statusCode: 301" "redirect is permanent"
has "$redir" "sectionName: http" "redirect only attached to the HTTP listener"
bao="$(doc "$pc" HTTPRoute openbao)"
has "$bao" "- bao.ai.local.test" "OpenBao UI at bao.ai.local.test"
has "$bao" "sectionName: https" "OpenBao only over HTTPS"
exit $fail
