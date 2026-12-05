# Experiment: how `titanic-survival` got its `champion` (2026-12-05)

This report describes the first end-to-end run of the Titanic training pipeline (REQ-021) on a
freshly built cluster: what ran by itself, what was run by hand, and why version 1 of
`titanic-survival` holds the `champion` alias while versions 2 and 3 do not.

| | |
| --- | --- |
| Cluster | New cluster built from branch `feature/REQ-021-training-flow` (commit `bbe86d0`) |
| Data | Titanic CSV, 891 rows, pinned commit of `datasciencedojo/datasets`, SHA-256 checked |
| Code | `titanic_eda.py` (cleaning) and `titanic_model.py` (training), shared by the notebook and the flow |
| Model | scikit-learn pipeline: median/most-frequent imputation, one-hot encoding, random forest (300 trees, depth 6, min 2 samples per leaf, `random_state=42`) |
| Result | `@champion` = **v1** (ROC AUC 0.8492); v2 and v3 registered, not promoted |

## The pipeline

```mermaid
flowchart LR
    up["mise run up<br/>(new cluster)"] --> reg["Job prefect-register"]
    reg -->|run once| ingest["titanic-ingest<br/>CSV -> s3://datasets"]
    ingest -->|subflow| load["titanic-load-db<br/>S3 -> titanic.original"]
    load -->|original loaded| train["titanic-train<br/>clean, train, register"]
    train -->|new version| mlflow[("MLflow<br/>titanic-survival")]
    train -->|promotion rule| champ{{"@champion"}}
    nb["Notebook titanic.ipynb<br/>(JupyterLab)"] -->|new version| mlflow
```

Every step authenticates with its own identity: the Prefect worker reads S3 keys, the database
owner and the MLflow user `prefect` from OpenBao; the notebook uses the database role `jupyter`
and the MLflow user `jupyter`. No credential is stored in a pod's environment.

## Timeline

Times in UTC.

| Time | What | Started by | Outcome |
| --- | --- | --- | --- |
| before 01:24 | Cluster built from the branch: `mise run down`, then `mise run up -- -var flux_ref=refs/heads/feature/REQ-021-training-flow` | **Manual** (operator) | Flux deploys every layer; OpenBao is initialized with the policies of this branch |
| during `up` | Job `mlflow-users`: creates the MLflow users `jupyter` and `prefect`, creates the registered model `titanic-survival`, grants EDIT on it to both | Automatic (Flux) | `created` / `granted` for each |
| 01:24 (done 01:24:10) | Job `prefect-register`: registers the deployments and runs `titanic-ingest` once | Automatic (Flux) | Deployments `titanic-ingest`, `titanic-synthetic`, `titanic-load-db`, `titanic-train` |
| 01:24:09 | `titanic-ingest`: uploads the pinned CSV to `s3://datasets/titanic/titanic.csv` | Automatic (registration Job) | Uploaded |
| 01:24:10 | `titanic-load-db` (subflow of the ingest): loads the bucket into `datasets-db` | Automatic (end of ingest) | `original loaded 1, synthetic loaded 0` |
| 01:24:15 | `titanic-train` with `trigger=new-data` (20 s) | Automatic (the load changed `titanic.original`) | **v1**, ROC AUC 0.8492, no champion before, **promoted to `@champion`** |
| 01:29:15 | `titanic-train` with `trigger=manual` (19 s) | **Manual** (`run_deployment` from the worker pod) | **v2**, ROC AUC 0.8492, champion v1 at 0.8492 on the same data, **`@champion` unchanged** |
| 01:30:14 | Notebook `~/titanic/titanic.ipynb`, all cells (`jupyter nbconvert --execute` in the JupyterLab pod) | **Manual** (operator) | **v3** registered as `jupyter`; the notebook never touches the alias |

Nothing else ran: no synthetic data was generated in this cluster (`titanic-synthetic` only runs
by hand), so the notebook's "train on synthetic, test on real" comparison was skipped.

## What each training did

All three trainings used the same 891 rows, the same cleaning and the same deterministic split
(stratified 80/20, `random_state=42`: 712 training rows, 179 held-out rows):

| Version | Run | MLflow user | Experiment | Trigger | Accuracy | F1 | ROC AUC | Data fingerprint |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| v1 | `titanic-train-new-data` | `prefect` | `titanic-training` | `new-data` | 0.8101 | 0.7069 | 0.8492 | `c336b35a65e1…` |
| v2 | `titanic-train-manual` | `prefect` | `titanic-training` | `manual` | 0.8101 | 0.7069 | 0.8492 | `c336b35a65e1…` |
| v3 | `notebook-real` | `jupyter` | `titanic` | notebook | 0.8101 | 0.7069 | 0.8492 | (not logged by the notebook) |

The three are the same model: same data, same code, same seeds. That is expected, and it is what
makes the promotion rule observable: an identical retraining must not move the champion.

Cleaning (`titanic_eda.clean()`, identical in all three): no row dropped; 15 fares of 0 turned into
missing values; 177 ages, 15 fares and 2 ports imputed (age by the median of the same sex and
class, fare by the median of the class, port by the most frequent one); `cabin` left missing.

## How `champion` was decided

`titanic-train` applies this rule after registering each new version (`train.should_promote`):

1. **No champion yet** → promote.
2. **The champion was trained on other data** (its run's `data_sha256` differs) → promote: the new
   version learned from the current data.
3. **Same data** → promote only if the new ROC AUC on the held-out rows is **strictly higher**.

The flow never loads the champion's model to compare. It reads the metric and the data fingerprint
that the champion's run recorded, because a version registered by another client could carry an
unsafe serialization format (finding of the native review). An MLflow error other than "alias not
found" fails the run instead of promoting.

Applied to this experiment:

| Version | Champion before | Rule | Decision |
| --- | --- | --- | --- |
| v1 | none | 1 | **Promoted**: `@champion` → v1 |
| v2 | v1, 0.8492, same fingerprint | 3: 0.8492 is not higher than 0.8492 | Not promoted |
| v3 | — | The notebook does not apply the rule (it only registers) | Not promoted |

So **v1 is the champion because it was the first version trained on the current data**, and the
two identical retrainings that followed could not beat it. The serving step will load
`models:/titanic-survival@champion`, which resolves to v1.

## Manual versus automatic, summarized

| Automatic | Manual |
| --- | --- |
| MLflow users, model and grants (Job `mlflow-users`) | Building the cluster from the branch |
| Deployment registration and the first ingest (Job `prefect-register`) | The second `titanic-train` run (to check the "not better" case) |
| Load into the database after the ingest | Running the notebook in JupyterLab |
| Training and promotion of v1 after the load | Reading the results (MLflow API, Prefect API) |

In normal use only the cluster build is manual: the data, the first model and its promotion arrive
by themselves.

## Reproduce

```bash
# 1. New cluster from the branch (or from main once merged)
mise run down
mise run up -- -var flux_ref=refs/heads/feature/REQ-021-training-flow

# 2. A manual retraining (same data: registers a version, keeps the champion)
mise exec -- kubectl -n prefect exec deploy/prefect-worker -- \
  prefect deployment run titanic-train/titanic-train --param trigger=manual

# 3. The notebook: open https://jupyter.ai.local.test, ~/titanic/titanic.ipynb, run all cells

# 4. Look at the result: https://mlflow.ai.local.test/#/models/titanic-survival
#    (admin password: mise run bao:secrets -- platform/mlflow/admin)
```

To see the alias move, the training data must change (for example a different source CSV, which
changes the fingerprint) or the model must improve (for example a better pipeline in
`titanic_model.py`): the next `titanic-train` then promotes its version.

## Related

- Specs: REQ-011 (Prefect), REQ-012 (datasets-db), REQ-013 (notebook), REQ-014 (MLflow), REQ-021 (training flow) in `specs/requirements.md`
- Guides: [prefect.md](../guides/prefect.md), [mlflow.md](../guides/mlflow.md), [datasets-db.md](../guides/datasets-db.md)
- Feature log: `specs/features/req21-training-flow.md` (L7)
