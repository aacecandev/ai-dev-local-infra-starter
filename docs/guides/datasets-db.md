# Datasets database (REQ-012)

PostgreSQL database `datasets` on the CloudNativePG cluster `datasets-db` (namespace `datasets`).
The Prefect flow `titanic-load-db` copies the Titanic objects of the `datasets` bucket into it,
so JupyterLab and other applications can query them with SQL. JupyterLab also writes its own
derived tables in the schema `features`.

## Tables (schema `titanic`)

| Table | Content | Key |
| --- | --- | --- |
| `titanic.original` | `titanic/titanic.csv`; replaced in one transaction when the object changes | `passenger_id` |
| `titanic.synthetic` | Every `titanic/synthetic/*.csv`, loaded once, with `source_key`, `row_number`, `seed`, `run_id` | `source_key`, `row_number` |
| `titanic.loads` | One row per loaded object: `source_key`, `sha256`, `seed`, `run_id`, `rows`, `loaded_at` | `source_key` |
| `titanic.joined` | REQ-028: every original row plus every synthetic row, column `source` (`original` or the synthetic object key); rebuilt in one transaction by each load that brought new rows; what `titanic-train` and the notebook train on | none (a snapshot) |

Columns follow the CSV in snake case: `passenger_id`, `survived`, `pclass`, `name`, `sex`,
`age`, `sib_sp`, `parch`, `ticket`, `fare`, `cabin`, `embarked`. A missing value is `NULL`.

## Schemas and roles

| Schema | Content | Owner |
| --- | --- | --- |
| `titanic` | Raw data loaded by Prefect (tables above) | `app` |
| `features` | Engineered features, for example `features.passenger` written by the Titanic notebook; a starting point for a feature store | `jupyter` |

| Role | Who | Can | Credentials |
| --- | --- | --- | --- |
| `app` (owner) | Prefect worker (`titanic-load-db`) | Create and load the `titanic` tables | `secret/platform/datasets-db/owner`, policy `prefect` |
| `jupyter` | JupyterLab | `SELECT` on `titanic`; create, change and drop tables in `features` | `secret/platform/datasets-db/jupyter`, policy `jupyter` |
| `reader` | Other applications (none yet) | `SELECT` on `titanic` and `features` | `secret/platform/datasets-db/reader`, read by no OpenBao policy yet |

`jupyter` and `reader` get `SELECT` on every table `app` creates in `titanic`, and `reader` on
every table `jupyter` creates in `features`, through default privileges set when the cluster is
bootstrapped. Nobody but Prefect writes the raw data, and JupyterLab has no S3 access (REQ-004).
All passwords are generated in OpenBao by the tofu module `kubernetes/apps/datasets-db/tofu` and
read with hvac; no pod has them in its environment. Clients connect to
`datasets-db-rw.datasets.svc:5432` with `sslmode=require` (CNPG serves TLS with its own CA, so
the server certificate is not verified).

## Query from JupyterLab

The pod has `DATASETS_DB_HOST`, `DATASETS_DB_NAME` and `DATASETS_DB_CREDENTIALS_PATH` (role
`jupyter`):

```python
%pip install hvac "psycopg[binary]"
import os, hvac, pandas as pd, psycopg
bao = hvac.Client(url=os.environ["VAULT_ADDR"], verify=os.environ["VAULT_CACERT"])
bao.auth.kubernetes.login(os.environ["VAULT_ROLE"], open(os.environ["VAULT_K8S_TOKEN_PATH"]).read())
creds = bao.secrets.kv.v2.read_secret_version(os.environ["DATASETS_DB_CREDENTIALS_PATH"],
                                              mount_point="secret", raise_on_deleted_version=True)["data"]["data"]
with psycopg.connect(host=os.environ["DATASETS_DB_HOST"], dbname=os.environ["DATASETS_DB_NAME"],
                     user=creds["username"], password=creds["password"], sslmode="require") as conn:
    with conn.cursor() as cur:
        cur.execute("SELECT * FROM titanic.original")
        df = pd.DataFrame(cur.fetchall(), columns=[c.name for c in cur.description])
    # Derived tables go to the schema features, owned by jupyter:
    conn.execute("CREATE TABLE IF NOT EXISTS features.example (passenger_id integer, value real)")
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
| `permission denied for table` as `jupyter` or `reader` on a table created before | The default privileges only cover tables created after the bootstrap by `app` (in `titanic`) or `jupyter` (in `features`); grant it as the owner, for example `GRANT SELECT ON ALL TABLES IN SCHEMA titanic TO jupyter, reader` as `app` |
| `permission denied` writing `titanic.*` from JupyterLab | Expected: the raw data is read-only for `jupyter`; write derived tables in `features` |
| Flow fails with `permission denied` from OpenBao | The policies `prefect` and `jupyter` are extended at OpenBao initialization. On a cluster older than REQ-012, re-initialize OpenBao ([openbao.md](openbao.md#re-initialize)) |
