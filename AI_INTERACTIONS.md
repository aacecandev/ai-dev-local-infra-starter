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
**Commit:** 84711e2

## 2026-11-29 - T-005 Talos machine config and bootstrap
**H:** Continue with T-005.
**AI:** Added `iac/talos.tf`: machine secrets, controlplane config, bootstrap, kubeconfig/talosconfig in `.secrets/` (0600). Talos 1.14 uses a multi-document config: patches delete `KubeFlannelCNIConfig`/`KubeProxyConfig`, drop the control-plane taint and LB-exclusion label, and set disk + installer in one `UnattendedInstallConfig`.
**Result:** ✅ node `ai-dev-node` v1.37.3 `NotReady` (no CNI until T-009); rerun plan shows no changes.
**Spec Updated:** specs/tasks.md T-005
**Commit:** 0979b92, 2f3da63, 882d7cb

## 2026-11-29 - T-009 Cilium before Flux
**H:** Cilium first (before Flux), Gateway API CRDs applied before Cilium; follow medallion-mlops iac/talos/cilium.tf.
**AI:** Cilium 1.20.5 + Gateway API v1.6.3 CRDs rendered by OpenTofu into Talos inline manifests (CRDs first). Fixes found on the live cluster: qemu-guest-agent virtio channel missing; deleting `KubeProxyConfig` still rendered kube-proxy, so `cluster.proxy.disabled: true` is set too. LB pool and L2 policy moved to T-023 (Flux).
**Result:** ✅ node Ready, Cilium OK with KubeProxyReplacement, kube-proxy gone, in-cluster DNS resolves, plan shows no changes.
**Spec Updated:** specs/tasks.md (T-009 before T-006, new T-023), specs/design.md
**Commit:** 039bf06, 4b894b1, 69d87a6

## 2026-11-29 - T-006 Flux after Cilium
**H:** Continue with T-006 (push main and the feature branch; test Flux on the branch).
**AI:** Flux Operator v0.64.0 + FluxInstance (Flux 2.10.x) as Talos inline manifests after Cilium, syncing `kubernetes/flux/cluster` from the public repo; five layered Kustomizations with `dependsOn` and `wait`. Found on the live cluster: libvirt `domain` handed out `ai.local.test` as DHCP search domain, so with ndots:5 the dnsmasq wildcard resolved github.com to the Gateway IP; removed the `domain` block.
**Result:** ✅ Git source and all five layers Ready; wildcard still resolves; plan shows no changes.
**Spec Updated:** specs/tasks.md T-006, specs/design.md
**Commit:** 41ec19d, 38bd69f

## 2026-11-30 - T-023 Cilium LB IPAM and L2 announcements
**H:** Move on to T-023.
**AI:** `kubernetes/infra-base/cilium/lb-ipam.yaml`: `CiliumLoadBalancerIPPool` (cilium.io/v2, 192.168.200.200-250) and `CiliumL2AnnouncementPolicy` (cilium.io/v2alpha1, `^enp`, LoadBalancer IPs only) + spec test.
**Result:** ✅ server dry-run accepted; live check: a LoadBalancer Service got 192.168.200.200 and answered from the host (ARP via the node NIC). Test namespace removed.
**Spec Updated:** specs/tasks.md T-023
**Commit:** 29abc01

## 2026-11-30 - T-010 OpenEBS hostpath default StorageClass
**H:** Continue with T-010.
**AI:** `kubernetes/infra-base/openebs`: privileged namespace, OCIRepository (chart 4.6.2) and HelmRelease with LocalPV hostpath only, default class `openebs-hostpath`, basePath `/var/mnt/openebs`, reclaim `Delete`. Talos 1.14 has no `kubelet.extraMounts` in the new documents; `/var/mnt` is already bind-mounted into the kubelet (checked in its mountinfo), so no machine config change.
**Result:** ✅ HelmRelease Ready; test PVC bound, data survived a pod restart, PV and directory removed on delete.
**Spec Updated:** specs/tasks.md T-010
**Commit:** 97947cf

## 2026-11-30 - T-012, T-008, T-007 host integration
**H:** Earlier tasks were still todo: do T-012, T-008 and T-007 in that order; add network docs and diagrams.
**AI:** `ca:trust`/`ca:untrust`/`ca:status` (system trust store), `dns:host`/`dns:status`/`dns:remove` (resolvectl split DNS on the libvirt bridge), `mise run up`/`down` (secrets, GPU vfio check, tofu apply, Talos manifest sync only when needed, node Ready, host DNS, empty-plan check), `docs/guides/network.md`. Found on the host: every lookup took ~6 s because dnsmasq forwarded AAAA for the wildcard domain upstream; fixed with `local=/ai.local.test/`.
**Result:** ✅ `mise run up` ends with an empty plan; CA trusted; `resolvectl query jupyter.ai.local.test` returns 192.168.200.200 in 1.7 ms.
**Spec Updated:** specs/tasks.md T-007, T-008, T-012, T-013
**Commit:** 7a5f95f, 5afca78, 40a9893, 7efcaeb, 67420f3

## 2026-11-30 - T-014 External Secrets
**H:** Continue with T-014; roles and policies only in the OpenBao self-init (re-initialize when adding one).
**AI:** ESO 2.15.0 (restricted namespace) in infra-platform; self-init block `external-secrets` (read-only policy on `secret/`, Kubernetes auth role for the ESO ServiceAccount); `ClusterSecretStore openbao` in platform-config; re-initialize procedure in `docs/guides/openbao.md`. Live test with Flux `infra-platform`/`platform-config` suspended: OpenBao re-initialized, store `Ready`, an ExternalSecret synced a KV value, a ServiceAccount without role got 403.
**Result:** ✅ REQ-009 criterion 3 met.
**Spec Updated:** specs/tasks.md T-014, specs/requirements.md REQ-009 tests
**Commit:** d0942f6

## 2026-11-30 - T-011 cert-manager, OpenBao issuer and HTTPS Gateway
**H:** Continue with T-011.
**AI:** cert-manager v1.21.3 with a Vault `ClusterIssuer` on the OpenBao PKI (Kubernetes auth role `cert-manager` for ServiceAccount `openbao-issuer`), wildcard certificate `*.ai.local.test`, Cilium Gateway on 192.168.200.200 (HTTPS 443, HTTP 301 redirect), `bao.ai.local.test` route. Found live: the PKI role required a common name and cert-manager sends SAN-only requests; set `require_cn = false` and re-initialized OpenBao.
**Result:** ✅ `curl https://bao.ai.local.test` verifies without `-k`; HTTP returns 301 to HTTPS; unknown hosts 404.
**Spec Updated:** specs/tasks.md T-011, specs/requirements.md REQ-008 tests
**Commit:** 213096b and the require_cn fix

## 2026-11-30 - T-015 CloudNativePG operator
**H:** Continue (after T-011 merged).
**AI:** CloudNativePG chart 0.29.2 (operator 1.30.2) in infra-platform, namespace `cnpg-system` (restricted); usage in `docs/guides/vm-infrastructure.md`.
**Result:** ✅ operator Running; a 1-instance `Cluster` reached healthy in 31 s on openebs-hostpath under the restricted profile (PostgreSQL 18.7); test namespace removed.
**Spec Updated:** specs/tasks.md T-015
**Commit:** 6a6c9be

## 2026-11-30 - T-016 RustFS (install only)
**H:** Can buckets + access keys be declarative? Only install RustFS for now, no buckets. Does the RustFS OpenBao doc help?
**AI:** Research: RustFS has a MinIO-compatible admin API (users, canned policies, service accounts) and works with `mc`; its chart only takes root credentials; options are a Flux-managed `mc` Job or the `aminueza/minio` OpenTofu provider. The RustFS OpenBao doc covers SSE-KMS (Transit) only, not IAM, and requires HTTPS to OpenBao. Installed RustFS 1.0.7 standalone in platform-config with root credentials from an ESO Password generator, routes `s3.`/`rustfs.ai.local.test` (console `/` redirects to `/rustfs/console/`).
**Result:** ✅ pod Running, PVCs Bound; signed ListBuckets returns an empty list; console 200; HTTP 301.
**Spec Updated:** specs/tasks.md T-016 (in progress)
**Commit:** 29b8950 and the console redirect

## 2026-11-30 - T-017 Gitea
**H:** Continue with T-017.
**AI:** Gitea chart 12.7.0 (1.27.0) in apps, namespace `gitea` (restricted): CNPG `Cluster gitea-db`, bundled PostgreSQL/Valkey disabled, admin password from an ESO Password generator, SSH disabled, `gitea.ai.local.test` route. Token creation in OpenBao postponed (same open question as the RustFS bucket).
**Result:** ✅ web 200 over verified TLS; admin API login; 116 tables in the CNPG database; repo create, clone/push and delete over HTTPS from the host.
**Spec Updated:** specs/tasks.md T-017 (in progress)
**Commit:** 0ec1559

## 2026-11-30 - Credentials into OpenBao (PushSecret)
**H:** Go with a writer into OpenBao (ESO PushSecret + write policy, re-initializing OpenBao).
**AI:** ESO policy: write only under `secret/platform/` (data and metadata); PushSecrets copy `gitea/gitea-admin` and `rustfs/rustfs-root` to `secret/platform/{gitea/admin,rustfs/root}` (`IfNotExists`, `deletionPolicy: None`). Found live: ESO also writes KV metadata (`managed-by`), so the policy needed `secret/metadata/platform/*`.
**Result:** ✅ both PushSecrets Ready; values match the Kubernetes Secrets (hash); as the ESO identity, writing `secret/platform/...` is allowed and `secret/other/...` is denied.
**Spec Updated:** specs/design.md, specs/tasks.md T-016, T-017
**Commit:** 4baef05, cfd89e1

## 2026-11-30 - T-017 token, T-018 JupyterLab, T-021 git
**H:** T-018 with access to Gitea (git pull/push) and RustFS; later: stop creating the bucket, just deploy JupyterLab.
**AI:** Gitea provisioning Job (user `jupyter`, API token in a Secret, copied to OpenBao); JupyterLab with the token from OpenBao via ExternalSecret and a git credential helper, local CA in the trust bundle. The RustFS bucket Job was built and worked (admin API via curl SigV4) but was reverted on request, together with the S3 wiring. Fixed live: `enableServiceLinks: false` (the `jupyter` Service injected JUPYTER_PORT=tcp://..., which crashed Jupyter).
**Result:** ✅ UI 403 without token, 200 with it over verified TLS; clone/commit/push to Gitea from the pod with TLS verification on.
**Spec Updated:** specs/tasks.md T-017, T-018, T-021 done; T-019 postponed with T-016
**Commit:** 78214b1, d00fbac, e964d73 (bucket commit 4b4bd41 reverted)

## 2026-12-03 - T-025 GPU VM boot with UEFI; up waits for the API
**H:** `mise run up` with the GPU failed: Talos unreachable on :50000, then `kubectl wait` refused on :6443.
**AI:** Found no DHCP lease and a QEMU `vfio_container_dma_map` error on the 16 GiB BAR; a manual OVMF boot got a lease in 20 s. The VM now boots with OVMF when a GPU is attached, `up` checks OVMF and polls until the node registers. Tests first (tofu test, up/down spec), docs in gpu-passthrough.md.
**Result:** ✅ tofu test 11/11, `./scripts/run.sh test` green; live node registered with the GPU attached.
**Spec Updated:** REQ-007 (criterion 3, tests), design decision, T-025
**Commit:** see PR

## 2026-12-04 - T-022 NVIDIA device plugin with time slicing
**H:** GPU mode should install the GPU stack; asked for the device plugin through Flux, time slicing configurable, tested live before docs.
**AI:** OpenTofu adds the `infra-gpu` Kustomization only in GPU mode (`gpu_time_slices` -> `GPU_REPLICAS`); `kubernetes/infra-gpu` has the RuntimeClass, time-slicing ConfigMap and device plugin HelmRelease; Talos labels the node. Live tests found and fixed: `up` skipped inline manifest updates (grep -q + pipefail), the plugin ignored ConfigMap changes, and `up` synced manifests before the API and Flux CRDs existed.
**Result:** ✅ node advertises `nvidia.com/gpu: 4`, then 2 after changing `gpu_time_slices`; `nvidia-smi` in a pod sees the RTX 5080. tofu test 14/14, spec tests green.
**Spec Updated:** REQ-007 (criterion 4, tests), design decision, T-022 done, T-026 added
**Commit:** e76e594, ffde7d4, 8d3e1c8, 2298a55

## 2026-12-04 - T-026 JupyterLab with a GPU slice
**H:** Start T-026; no second Jupyter instance.
**AI:** Compared OpenTofu-declared `apps` with patches (would prune Gitea on migration), a separate patch layer, and KEDA with two instances. Chosen: one Deployment whose runtime class and GPU limit come from an OpenTofu ConfigMap substituted by Flux; verified first that a `runc` RuntimeClass and a zero limit on a missing resource work. `gitea-provision` opts out of substitution.
**Result:** ✅ live in GPU mode: pod with `nvidia`/1, `nvidia-smi -L` shows the RTX 5080 from JupyterLab, gitea script intact. tofu test 16/16, spec tests green. Non-GPU mode covered by render tests only.
**Spec Updated:** REQ-007 (criterion 5), design decision, T-026 done
**Commit:** 7824031

## 2026-12-04 - T-016 RustFS Operator with the datasets bucket
**H:** Use the RustFS Operator for the datasets bucket; COSI was proposed, then the Tenant's own provisioning was chosen.
**AI:** Verified the operator chart and CRD (0.0.9), replaced the standalone chart with the operator and a Tenant provisioning bucket, policy and user. Live tests found: the existing `rustfs-root` Secret kept its old keys under `CreatedOnce` (new `rustfs-admin` Secret, new OpenBao entry), and user access keys need 8+ characters (`jupyter-datasets`); the stale test Secret and OpenBao entry were deleted with approval.
**Result:** ✅ Tenant Ready; as `jupyter`: put/get/list/delete in `datasets` 200/204, creating another bucket 403, only `datasets` listed; credentials in OpenBao. Spec tests green.
**Spec Updated:** REQ-004 tests, design decision, T-016 done
**Commit:** 3decf4a, 56d592c, f787548

## 2026-12-04 - T-019 S3 credentials and endpoint in JupyterLab
**H:** The access keys and endpoint should be available in the notebook.
**AI:** ExternalSecret `jupyter-s3` reads the RustFS user from OpenBao; the pod gets the standard AWS variables, the local CA bundle and a path-style AWS config. Removed the T-018 "no S3" assertion.
**Result:** ✅ from the pod with boto3 and no configuration: put/get/list/delete in `datasets`, `list_buckets` shows only `datasets`, `create_bucket` AccessDenied. The images ship no S3 client (`%pip install boto3`).
**Spec Updated:** REQ-004 tests, T-019 done
**Commit:** 57e3bfe

## 2026-12-04 - T-020 JupyterLab reads its own OpenBao secrets
**H:** Continue with T-020.
**AI:** Added the `jupyter` policy (read-only on `secret/jupyter/*`) and Kubernetes auth role to OpenBao self-init; JupyterLab runs as ServiceAccount `jupyter` with a projected 1 h token and no API token, plus `VAULT_*` env. Re-initialized OpenBao on the test cluster (approved) and forced the PushSecrets and ExternalSecrets.
**Result:** ✅ from the pod: login 200 (policies default, jupyter), read `secret/jupyter/demo` 200, list 200, read `secret/platform/rustfs/admin` 403, write 403, login with another role 403. All PushSecrets/ExternalSecrets Ready, issuer Ready, Flux Ready.
**Spec Updated:** REQ-005 tests, T-020 done
**Commit:** 2ae851c

## 2026-12-04 - REQ-010 specs, T-027 and T-028 (tofu-controller spike)
**H:** Use SDD to change how secrets are created: OpenBao as the source of truth; tofu-controller; ephemeral/write-only values; encrypted state; new clusters only.
**AI:** Wrote REQ-010, the design decision and T-027..T-033. T-027: `tofu-runner` role (flux-system) and a pbkdf2 state passphrase from `secrets:init`, stored in OpenBao at init (the OpenBao transit key provider only takes a static token). T-028: tofu-controller 0.17.0 (OCI chart), `TF_ENCRYPTION` from an ExternalSecret, spike module. Also isolated the OpenTofu Helm provider from `~/.config/helm` (a git+https repo broke every plan).
**Result:** ✅ live: spike `Terraform` applied; `platform/spike/check` written (32 chars); state Secret encrypted (`encrypted_data`, no value, no resource names); second reconcile `NoDrift`, value and version unchanged.
**Spec Updated:** REQ-010, design, T-027, T-028 done
**Commit:** db9d6fb, 80dfe6b, 5804394, be36d2b, 1681407

## 2026-12-04 - REQ-010 T-029..T-034 and end-to-end test (T-033)
**H:** Continue REQ-010; JupyterLab must read its S3 keys with hvac, not from exported variables.
**AI:** Modules for Gitea (admin, DB, user `jupyter` and token, chained), RustFS and the JupyterLab UI token; CNPG bootstraps from OpenBao; ESO read-only; no PushSecret or generator left; JupyterLab reads S3 keys with hvac (T-034). Gitea provider limits accepted as a declared exception (user password and token in encrypted state). Removed the spike module.
**Result:** ✅ new cluster (`down` + `up`, no manual step): Flux 5/5 and 6 Terraform objects applied in ~9 min; Gitea admin 200, CNPG healthy, Tenant Ready, JupyterLab 200/403; from the pod: no AWS keys in env, S3 put/get via hvac, other bucket AccessDenied, other OpenBao entries forbidden, git push OK. 6 states encrypted with none of 6 real values; ESO policy read/list only; second reconcile NoDrift with every entry still at version 1.
**Spec Updated:** REQ-010 tests, REQ-004 (hvac), T-029..T-034 done
**Commit:** 41379dd, 76d103d, 148bbb8, f971216, 6267ef0

## 2026-12-04 16:40 - REQ-011 Prefect with Titanic ingest and SDV synthetic data
**H:** Make the Titanic dataset available in the `datasets` bucket and generate synthetic data by hand when the original exists; Prefect, SDV GaussianCopula.
**AI:** Prefect server + process worker (CNPG, basic auth, OpenBao role `prefect`, RustFS user `prefect`), flows `titanic-ingest` (pinned CSV, SHA-256, idempotent) and `titanic-synthetic` (manual), hash-locked worker deps; spec test `tests/specs/req-011-prefect.sh`, guide `docs/guides/prefect.md`. Fixed the flow for the SDV 2.x table API. Verified live on a new cluster from the branch.
**Result:** ✅
**Spec Updated:** REQ-011
**Commit:** ab20e7b

## 2026-12-04 21:00 - REQ-012/REQ-013 datasets-db, Titanic notebook, JupyterLab without S3
**H:** Postgres for the datasets loaded by Prefect; a notebook with cleaning, EDA, plots and training, loaded when the environment comes up; JupyterLab reads the raw data, writes a features schema and has no S3 access.
**AI:** `datasets-db` (roles `app`, `jupyter`, `reader`; schemas `titanic`, `features`), flow `titanic-load-db` chained after ingest and synthetic, notebook + `titanic_eda.py` + `titanic_model.py` seeded into `~/titanic`, RustFS user `jupyter` removed (REQ-004 rewritten). Verified locally against PostgreSQL and live on a new cluster.
**Result:** ✅
**Spec Updated:** REQ-004, REQ-012, REQ-013
**Commit:** b14b095 (main)

## 2026-12-04 22:00 - REQ-014 MLflow tracking server and model registry
**H:** Step 2 of the MLOps path with ODD: MLflow; the notebook stores its model there; one MLflow user per client.
**AI:** MLflow 3.16.0 (community-charts 1.11.7, digest-pinned) with basic auth, CNPG `mlflow-db`, artifacts in RustFS bucket `mlflow` served by MLflow; users created by a Job through the API; all credentials from OpenBao (Flask key through `valuesFrom`); notebook logs and registers `titanic-survival` via `titanic_model.log_to_mlflow()`. Found and fixed MLflow 3.5+ Host and CORS allowlists (403) and skops trusted types. Verified locally and live.
**Result:** ✅
**Spec Updated:** REQ-013 (criterion 3), REQ-014
**Commit:** 5bc934c

## 2026-12-05 00:00 - REQ-015..017 Flux Web UI, JupyterLab dark theme, Gitea mlops/titanic
**H:** Install the Flux Web UI (standalone), make JupyterLab dark, create the titanic repo in Gitea with useful resources.
**AI:** Standalone read-only `flux-web` at flux.ai.local.test with the operator's embedded UI off (`WEB_SERVER_PORT=0` patched into install.yaml); a CiliumNetworkPolicy lets the Gateway through Flux's own `allow-egress` policy (found live: Policy denied for identity ingress). JupyterLab dark theme via `overrides.json`. tofu module `gitea-repos`: org `mlops`, repo `titanic`, `jupyter` writer, `main` protected. Verified locally and live.
**Result:** ✅
**Spec Updated:** REQ-015, REQ-016, REQ-017
**Commit:** 97213d0

## 2026-12-05 - REQ-021 Training flow with promotion in MLflow
**H:** Step 3 of the MLOps path: a Prefect flow that retrains with the notebook's code and registers the model in MLflow with its own user.
**AI:** Shared `kubernetes/apps/titanic-code` (one copy of the cleaning and training modules for JupyterLab and the worker); MLflow user `prefect` and a shared `titanic-survival` with EDIT for both clients; flow `titanic-train` chained after loads of the original, promoting `@champion` from recorded metrics and a data fingerprint (no model deserialization, per native review). Verified with a real MLflow 3.16 in tests and live.
**Result:** ✅
**Spec Updated:** REQ-021
**Commit:** bbe86d0

## 2026-12-05 - REQ-022..024 Harbor, Gitea Actions in Kubernetes mode, release pipeline
**H:** Step 4 prerequisites: Harbor on RustFS with credentials in OpenBao, Gitea Actions with a runner token, a semantic-versioning pipeline, `mlops/titanic` cloned from GitHub; runner in Kubernetes mode, builds with actions (`osscontainertools/kaniko-action`), a Harbor robot account.
**AI:** Harbor 1.19.4 (S3 on RustFS, CNPG, every secret from tofu; OpenBao PKI role accepts RSA for the token certificate); Gitea Actions with a global token from OpenBao and runner 6.1.0 in Kubernetes mode (job pods, baseline namespace, local CA); `scripts/next-version.sh` + `.gitea/workflows/release.yaml` (tag, release, Kaniko builds to Harbor with a project robot); titanic as a one-time migration. Live run found two bugs (version read only from the newest commit; runner registered with an http URL), fixed with tests.
**Result:** ✅ (pulls into pods deferred to step 4)
**Spec Updated:** REQ-017, REQ-022, REQ-023, REQ-024
**Commit:** 9a668c4 (main, PR #43)

## 2026-12-05 - REQ-025 Inference API for the Titanic champion
**H:** Step 4: an API serving `models:/titanic-survival@champion`, built by the pipeline, deployed by Flux image automation without commits, nodes trusting the local CA; document how to test a champion change and measure it.
**AI:** Talos `TrustedRootsConfig`; FastAPI `images/serving` following the alias every 60 s (12 tests with the real training code and a real MLflow registry); `ResourceSetInputProvider` (`OCIArtifactTag`) + `ResourceSet` deploying `tag@digest`; pull-only Harbor robot and MLflow user `serving` (no grant: default READ). Live: commit → `serving:0.1.0` → deployment with no commit; champion switches served in 15 s and 43.9 s without restarts. Report: `docs/experiments/2026-12-05-serving-champion-switch.md`.
**Result:** ✅
**Spec Updated:** REQ-025
**Commit:** ace5221 (PR #44)

## 2026-12-05 - REQ-026/REQ-027 Monitoring, prediction log and data drift
**H:** Step 5 of the MLOps path: service and model monitoring plus data drift (Prefect flow with Evidently); document everything before the live check.
**AI:** kube-prometheus-stack in `monitoring` (Grafana admin from OpenBao, routes, Homepage); the API exposes `/metrics`, logs its reloads, stores every prediction in `datasets-db` as an insert-only role from a background thread; ServiceMonitor, dashboard and alerts (down, no champion, 5xx); flow `titanic-drift` (hourly, Evidently 0.7.23) writing `serving.drift` and an MLflow report; Grafana datasource (reader) and drift alert in `platform-config` (no Flux substitution there). Tests against real PostgreSQL (bootstrap SQL of `database.yaml`) and MLflow; a too-broad REQ-011 schedule test scoped and mutation-checked.
**Result:** ✅ live on a new cluster: metrics, prediction log, no drift on 200 real passengers, 7/7 features drifted on purpose with the MLflow report and the Grafana alert firing then clearing, `ServingDown` firing. Fixed live: a layer deadlock (Grafana datasource Secret), Prometheus volume subPath, the metric label `endpoint` (set by Prometheus on targets, renamed `route`), and the guide's normal traffic (now sampled from the training data)
**Spec Updated:** REQ-026, REQ-027
**Commit:** d26a067 (branch `feature/REQ-026-monitoring`)

## 2026-12-05 - REQ-028 Training on original + synthetic data, evaluated on real passengers
**H:** Close the loop: `titanic-load-db` builds `titanic.joined` (original + synthetic), the flow and the notebook train on it, a mise task triggers the synthetic generation; evaluate only on real passengers; make SDV produce more realistic data.
**AI:** Compared four generators over 5 seeds (report `docs/experiments/2026-12-05-synthesizers.md`): TVAE on the cleaned features is the most realistic and useful (quality 0.836, TSTR ROC AUC 0.819; CTGAN looks realistic but trains a model worse than chance); mixing synthetic rows never beats real-only beyond noise. `titanic.joined` rebuilt atomically by every load that brings rows; training tests on a fixed 20 % of the real passengers and promotes only when that score improves (or the real data changed); `mise run titanic:synthetic`. Live: 712 synthetic rows -> joined 1603 -> v2 ROC AUC 0.8466 < 0.8492, champion kept; notebook ran on joined.
**Result:** ✅
**Spec Updated:** REQ-011, REQ-021 (criterion 4 superseded), REQ-028
**Commit:** 6c12d81 (branch `feature/REQ-028-joined-training`)

## 2026-12-06 - REQ-031 Flux controllers sized for dependency chains
**H:** Speed up Flux reconciliation (pasted generic tuning guide); implement as an SDD feature.
**AI:** Checked the guide against the repository: only the controller sizing applies (one Kustomization per app already, no image automation, no reachable webhook, 15 Kustomizations). The `FluxInstance` now sets the Flux Operator `medium` size (concurrency 10, limits 2000m/1Gi, dependency requeue 5s). Tofu assertion RED then GREEN.
**Result:** ✅ tofu test 16 passed; live effect pending the next `mise run up`
**Spec Updated:** REQ-031
**Commit:** branch `feature/REQ-031-flux-cluster-size`

