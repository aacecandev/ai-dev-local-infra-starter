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
