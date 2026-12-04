# Titanic dataset and synthetic data with Prefect (REQ-011)

Branch `feature/REQ-011-titanic-prefect`; delivery `ask-on-risk`; runner `mise run test` (spec tests in `tests/specs/*.sh`).

## Specs

- **S1** "a feature that makes the Titanic dataset available in the S3 bucket datasets": the Titanic CSV is uploaded to the RustFS bucket `datasets` (key `titanic/titanic.csv`), idempotently (an existing object is left alone), from a pinned source verified by SHA-256.
- **S2** "that manually generates synthetic data if the original dataset already exists": a Prefect deployment with no schedule, run by hand, generates synthetic rows from `titanic/titanic.csv` and writes them to `datasets` under `titanic/synthetic/`. If the original is missing, the run fails with a clear message and writes nothing.
- **S3** Orchestrator: Prefect (user decision, 2026-12-04). Server + worker in the cluster, UI at `https://prefect.ai.local.test`, database on CloudNativePG, credentials generated in OpenBao (REQ-010 pattern).
- **S4** Synthetic method: "SDV with GaussianCopula" (user decision, 2026-12-04).
- **S5** Assumption: the worker reads its S3 keys from OpenBao with hvac (own RustFS user `prefect`, own OpenBao policy/role), never from its pod environment, as JupyterLab does (T-034).

## Tasks

| ID | Specs | Task | Route | Status | Commit |
| --- | --- | --- | --- | --- | --- |
| T-036 | S3, S5 | Prefect server + worker (process), CNPG DB, OpenBao `prefect` policy/role, RustFS user `prefect`, HTTPRoute, basic auth, spec test, docs | inline | done | see Log |
| T-037 | S1, S2, S4 | Flows `titanic-ingest` and `titanic-synthetic` + deployment registration Job, spec test, docs | inline | done | see Log |
| T-038 | S1-S5 | Live check on the cluster (needs OpenBao re-init for the new policy) | inline | done | see Log L9 |

## Log

- **L1** (2026-12-04) "use ODD / I need a feature that makes the Titanic dataset available in the S3 bucket datasets, and that manually generates synthetic data if the original dataset already exists. I don't know whether to use Airflow, Prefect or DVC for this"
- **L2** User chose Prefect (over a plain Job, DVC, Airflow) and "SDV with GaussianCopula".
- **L3** Design: process worker (flows run in the worker pod, its ServiceAccount is the OpenBao identity); Python deps (sdv 2.2.0 with CPU torch, boto3, hvac) installed by an init container into an emptyDir (no image registry in the repo); flow code in a ConfigMap; in-cluster HTTP endpoints (`rustfs-io.rustfs.svc:9000`, `openbao.openbao.svc:8200`) as the tofu modules do. Source: datasciencedojo/datasets@f0ccab6a `titanic.csv`, sha256 `4a437fde05fe5264e1701a7387ac6fb75393772ba38bb2c9c566405af5af4bd7`, 891 rows.
- **L4** Added basic auth on the Prefect UI/API (`platform/prefect/admin`), per CLAUDE.md "authentication for non-public endpoints"; the UI can run flows.
- **L5** RED: `tests/specs/req-011-prefect.sh` 23 FAIL before any manifest. GREEN: 28 ok, flow unit tests 8 passed (fake S3, no SDV fit), `./scripts/run.sh test` 418 ok / 0 FAIL, pre-commit clean. Not verified: a real SDV fit, the init-container install, deployment registration against a live server.
- **L6** Commits: OpenBao/RustFS identity (high-risk item 2) alone; Prefect app, flows, docs in the next one. Next: T-038 live check, which needs OpenBao re-initialized for the `prefect` policy.
- **L7** Real SDV check found the flow written for the SDV 1.x API (`sdv.evaluation.single_table`, `Metadata.detect_from_dataframe`); sdv 2.2.0 takes `{table: DataFrame}`. Fixed; new test `test_req_011_gaussian_copula_real_fit` (RED on the old code, GREEN after). On the real CSV: 891 rows in 2.5 s, quality score 0.703, female/male survival 0.57/0.33. `register.py` against a local Prefect 3.9.6 server: both deployments on pool `local`, `titanic-synthetic` with `schedules: []`, one `titanic-ingest` run scheduled.
- **L8** Native review (lenses risk, reliability; lineage review-b584a09ddeac9349) approved and acknowledged; warnings addressed: deps hash-locked (`flows/uv.lock`, exported `requirements.txt`, `pip --require-hashes --no-deps`, torch only from the explicit CPU index), spec test asserts the credentials path value and prints pytest output on failure, `register.py` retries only `ObjectNotFound`, synthetic key with microseconds, explicit seccomp on worker containers. Install verified in `prefecthq/prefect:3.9.6-python3.11` (uid 1001, read-only root): 1.4 GB, SDV fit and imports OK.
- **L9** (2026-12-04) Live check on a new cluster (`down` + `up -- -var flux_ref=refs/heads/feature/REQ-011-titanic-prefect`, Flux at ab20e7b): all layers and Terraform `prefect`/`rustfs` Ready; `prefect-db` healthy; Job `prefect-register` Complete (3 restarts while the server started); deployments `titanic-ingest` and `titanic-synthetic` on pool `local`. Ingest 16:12 "Uploaded", 16:21 "already exists; left alone"; `titanic/titanic.csv` 60302 B, SHA-256 matches. Two manual synthetic runs wrote `titanic_synthetic_20261204T162337585945Z.csv` and `...T162954180841Z.csv` (68361 B each, quality 0.703). Role `prefect` gets 403 on `platform/rustfs/admin`; no AWS keys in the worker env; unauthenticated `POST /api/deployments/filter` returns 401 (`/api/health` is public). Not run live: synthetic without the original (would delete data; covered by unit test). Observation: both synthetic runs produced the same output (SDV samples with a fixed seed by default).

- **L10** (2026-12-04) "add the seed parameter": `titanic-synthetic` takes `seed: int | None` (none draws a random one and logs it). The registration Job now mounts a hash-suffixed copy of the flows so a flow change re-registers the deployments. RED 4 failed → GREEN 11 passed; suite 422 ok.
- **L11** (2026-12-04) The seed commit left the flow function unchanged (a scripted replace missed it; unit tests only covered synthesize()), so it unpacked 2 of 3 values. Fixed in 3280ef6 with a test that runs the flow body. Live (Flux at 3280ef6): Job re-registered with the hash-suffixed ConfigMap, deployment schema ['num_rows', 'seed']; two runs without seed got seeds 463246438 and 1151228070 and different data; two runs with seed 42 produced identical data (sha256 ce0b17e15b2f...).
