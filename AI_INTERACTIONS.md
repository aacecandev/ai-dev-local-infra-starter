# AI Interactions Log

## 2026-11-29 - Initialize SDD framework
**H:** /xnew (project: ai-dev-local-infra-starter, stack: mixed)
**AI:** Created CLAUDE.md, specs/ templates, scripts/run.sh, directory structure, .gitignore, README.md
**Result:** ✅ Scaffold created
**Spec Updated:** none

## 2026-11-29 - T-004 OpenTofu libvirt VM
**H:** Continue with T-004.
**AI:** Added `iac/` (libvirt NAT network with dnsmasq wildcard for `ai.local.test`, storage pool, Talos Image Factory qcow2 base volume, VM with optional GPU hostdevs) and mocked `tofu test`. Switched the GPU extension to NVIDIA open kernel modules (Blackwell support).
**Result:** ✅ fmt/validate/test green; real `tofu plan` shows 6 resources. Not applied yet.
**Spec Updated:** specs/design.md (GPU extensions, VM network decision), specs/tasks.md T-004
**Commit:** see git log

## 2026-11-29 - T-005 Talos machine config and bootstrap
**H:** Continue with T-005.
**AI:** Added `iac/talos.tf`: machine secrets, controlplane config, bootstrap, kubeconfig/talosconfig in `.secrets/` (0600). Talos 1.14 uses a multi-document config: patches delete `KubeFlannelCNIConfig`/`KubeProxyConfig`, drop the control-plane taint and LB-exclusion label, and set disk + installer in one `UnattendedInstallConfig`.
**Result:** ✅ node `ai-dev-node` v1.37.3 `NotReady` (no CNI until T-009); rerun plan shows no changes.
**Spec Updated:** specs/tasks.md T-005
**Commit:** 0979b92, 2f3da63, 882d7cb
