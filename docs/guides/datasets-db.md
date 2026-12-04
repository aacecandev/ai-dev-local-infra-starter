# Datasets database (REQ-012)

PostgreSQL database `datasets` on the CloudNativePG cluster `datasets-db` (namespace `datasets`).
The Prefect flow `titanic-load-db` copies the Titanic objects of the `datasets` bucket into it,
so JupyterLab and other applications can query them with SQL.

## Tables (schema `titanic`)

| Table | Content | Key |
| --- | --- | --- |
| `titanic.original` | `titanic/titanic.csv`; replaced in one transaction when the object changes | `passenger_id` |
| `titanic.synthetic` | Every `titanic/synthetic/*.csv`, loaded once, with `source_key`, `row_number`, `seed`, `run_id` | `source_key`, `row_number` |
| `titanic.loads` | One row per loaded object: `source_key`, `sha256`, `seed`, `run_id`, `rows`, `loaded_at` | `source_key` |

Columns follow the CSV in snake case: `passenger_id`, `survived`, `pclass`, `name`, `sex`,
`age`, `sib_sp`, `parch`, `ticket`, `fare`, `cabin`, `embarked`. A missing value is `NULL`.

## Roles

| Role | Who | Can | Credentials |
| --- | --- | --- | --- |
| `app` (owner) | Prefect worker (`titanic-load-db`) | Create and load the tables | `secret/platform/datasets-db/owner`, policy `prefect` |
| `reader` | JupyterLab, other applications | `SELECT` on schema `titanic` only | `secret/platform/datasets-db/reader`, policy `jupyter` |

`reader` gets `SELECT` on every table `app` creates in `titanic` through default privileges set
when the cluster is bootstrapped. Both passwords are generated in OpenBao by the tofu module
`kubernetes/apps/datasets-db/tofu` and read with hvac; no pod has them in its environment.
Clients connect to `datasets-db-rw.datasets.svc:5432` with `sslmode=require` (CNPG serves TLS
with its own CA, so the server certificate is not verified).

## Query from JupyterLab

The pod has `DATASETS_DB_HOST`, `DATASETS_DB_NAME` and `DATASETS_DB_CREDENTIALS_PATH`:

```python
%pip install hvac "psycopg[binary]"
import os, hvac, pandas as pd, psycopg
bao = hvac.Client(url=os.environ["VAULT_ADDR"], verify=os.environ["VAULT_CACERT"])
bao.auth.kubernetes.login(os.environ["VAULT_ROLE"], open(os.environ["VAULT_K8S_TOKEN_PATH"]).read())
creds = bao.secrets.kv.v2.read_secret_version(os.environ["DATASETS_DB_CREDENTIALS_PATH"],
                                              mount_point="secret", raise_on_deleted_version=True)["data"]["data"]
with psycopg.connect(host=os.environ["DATASETS_DB_HOST"], dbname=os.environ["DATASETS_DB_NAME"],
                     user=creds["username"], password=creds["password"], sslmode="require") as conn:
    df = pd.read_sql("SELECT * FROM titanic.original", conn)
```

The Titanic notebook (`~/titanic/titanic.ipynb`, REQ-013) does exactly this and goes on to EDA
and training.

## Reload

The load runs after `titanic-ingest` and `titanic-synthetic`. To run it by hand:

```bash
mise exec -- kubectl -n prefect exec deploy/prefect-worker -- \
  prefect deployment run titanic-load-db/titanic-load-db
```

To reload everything, delete the rows of `titanic.loads` (as `app`) and run it again.

## Troubleshooting

| Symptom | Cause and fix |
| --- | --- |
| `permission denied for table` as `reader` on a table created before | The default privileges only cover tables `app` creates after the bootstrap; `GRANT SELECT ON ALL TABLES IN SCHEMA titanic TO reader` as `app` |
| Flow fails with `permission denied` from OpenBao | The policies `prefect` and `jupyter` are extended at OpenBao initialization. On a cluster older than REQ-012, re-initialize OpenBao ([openbao.md](openbao.md#re-initialize)) |
