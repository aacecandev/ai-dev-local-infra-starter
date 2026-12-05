"""REQ-012 — load the Titanic objects of s3://datasets into the database `datasets`.

Spec: specs/requirements.md#REQ-012. Tables live in schema `titanic` (owned by `app`; the role
`reader` gets SELECT through default privileges):

- `titanic.original`: the original CSV, replaced in one transaction when its content changes.
- `titanic.synthetic`: every synthetic CSV once, with `source_key`, `seed` and `run_id`.
- `titanic.loads`: one row per loaded object (key, SHA-256, rows); makes the load idempotent.
"""

from __future__ import annotations

import hashlib
import io
import math
import os

COLUMNS = {  # CSV header -> column
    "PassengerId": "passenger_id",
    "Survived": "survived",
    "Pclass": "pclass",
    "Name": "name",
    "Sex": "sex",
    "Age": "age",
    "SibSp": "sib_sp",
    "Parch": "parch",
    "Ticket": "ticket",
    "Fare": "fare",
    "Cabin": "cabin",
    "Embarked": "embarked",
}
PASSENGER_DDL = """
    passenger_id integer,
    survived smallint,
    pclass smallint,
    name text,
    sex text,
    age double precision,
    sib_sp smallint,
    parch smallint,
    ticket text,
    fare double precision,
    cabin text,
    embarked text"""
SCHEMA_DDL = f"""
CREATE TABLE IF NOT EXISTS titanic.loads (
    source_key text PRIMARY KEY,
    sha256 text NOT NULL,
    seed bigint,
    run_id text,
    rows integer NOT NULL,
    loaded_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS titanic.original ({PASSENGER_DDL},
    PRIMARY KEY (passenger_id)
);
CREATE TABLE IF NOT EXISTS titanic.synthetic (
    source_key text NOT NULL REFERENCES titanic.loads (source_key),
    row_number integer NOT NULL,
    seed bigint,
    run_id text,{PASSENGER_DDL},
    PRIMARY KEY (source_key, row_number)
);
"""


def connect():
    """Connection as the datasets-db owner; the password is read from OpenBao (never from env)."""
    import hvac
    import psycopg

    vault = hvac.Client(url=os.environ["VAULT_ADDR"])
    with open(os.environ["VAULT_K8S_TOKEN_PATH"], encoding="utf-8") as token:
        vault.auth.kubernetes.login(role=os.environ["VAULT_ROLE"], jwt=token.read())
    creds = vault.secrets.kv.v2.read_secret_version(
        path=os.environ["DATASETS_DB_CREDENTIALS_PATH"],
        mount_point="secret",
        raise_on_deleted_version=True,
    )["data"]["data"]
    return psycopg.connect(
        host=os.environ["DATASETS_DB_HOST"],
        dbname=os.environ.get("DATASETS_DB_NAME", "datasets"),
        user=creds["username"],
        password=creds["password"],
        sslmode="require",
        autocommit=True,  # each load_object() is its own explicit transaction
    )


def _rows(frame):
    """DataFrame rows in COLUMNS order, as Python values; NaN becomes NULL."""
    for record in frame[list(COLUMNS)].itertuples(index=False):
        values = []
        for value in record:
            if hasattr(value, "item"):  # numpy scalar -> Python
                value = value.item()
            if isinstance(value, float) and math.isnan(value):
                value = None
            values.append(value)
        yield values


def _copy(cur, table, columns, rows):
    with cur.copy(f"COPY {table} ({', '.join(columns)}) FROM STDIN") as copy:
        for row in rows:
            copy.write_row(row)


def load_object(conn, key, body: bytes, seed=None, run_id=None, original=False) -> bool:
    """Load one CSV object in its own transaction. Returns False if it was already loaded.

    `conn` must be in autocommit mode, so that `conn.transaction()` commits on exit.
    """
    import pandas as pd

    digest = hashlib.sha256(body).hexdigest()
    with conn.transaction(), conn.cursor() as cur:
        cur.execute(SCHEMA_DDL)
        cur.execute(
            "SELECT sha256 FROM titanic.loads WHERE source_key = %s FOR UPDATE", (key,)
        )
        loaded = cur.fetchone()
        if loaded and (not original or loaded[0] == digest):
            return False
        frame = pd.read_csv(io.BytesIO(body))
        if original:
            cur.execute("TRUNCATE titanic.original")
            cur.execute("DELETE FROM titanic.loads WHERE source_key = %s", (key,))
        cur.execute(
            "INSERT INTO titanic.loads (source_key, sha256, seed, run_id, rows)"
            " VALUES (%s, %s, %s, %s, %s)",
            (key, digest, seed, run_id, len(frame)),
        )
        if original:
            _copy(cur, "titanic.original", list(COLUMNS.values()), _rows(frame))
        else:
            _copy(
                cur,
                "titanic.synthetic",
                ["source_key", "row_number", "seed", "run_id", *COLUMNS.values()],
                (
                    (key, n, seed, run_id, *values)
                    for n, values in enumerate(_rows(frame), start=1)
                ),
            )
    return True


def load_bucket(
    s3, conn, bucket: str, original_key: str, synthetic_prefix: str
) -> dict:
    """Load the original and every synthetic object not loaded yet. Returns counts."""
    from botocore.exceptions import ClientError

    done = {"original": 0, "synthetic": 0, "skipped": 0}
    try:
        body = s3.get_object(Bucket=bucket, Key=original_key)["Body"].read()
    except ClientError as err:
        if err.response.get("Error", {}).get("Code") not in (
            "404",
            "NoSuchKey",
            "NotFound",
        ):
            raise
    else:
        done[
            "original"
            if load_object(conn, original_key, body, original=True)
            else "skipped"
        ] += 1
    paginator = s3.get_paginator("list_objects_v2")
    for page in paginator.paginate(Bucket=bucket, Prefix=synthetic_prefix):
        for obj in page.get("Contents", []):
            key = obj["Key"]
            if not key.endswith(".csv") or _already_loaded(conn, key):
                done["skipped"] += 1
                continue
            got = s3.get_object(Bucket=bucket, Key=key)
            meta = got.get("Metadata", {})
            seed = int(meta["seed"]) if meta.get("seed") else None
            loaded = load_object(
                conn, key, got["Body"].read(), seed=seed, run_id=meta.get("run-id")
            )
            done["synthetic" if loaded else "skipped"] += 1
    return done


JOINED_DDL = f"""
CREATE TABLE IF NOT EXISTS titanic.joined (
    source text NOT NULL,{PASSENGER_DDL}
)
"""


def joined_exists(conn) -> bool:
    with conn.cursor() as cur:
        cur.execute("SELECT to_regclass('titanic.joined')")
        return cur.fetchone()[0] is not None


def rebuild_joined(conn) -> int:
    """REQ-028: titanic.joined = every original row plus every synthetic row, in one transaction.

    `source` is `original` or the synthetic object's key. Readers see either the old or the new
    content, never a half-built table. Returns the row count.
    """
    columns = ", ".join(COLUMNS.values())
    with conn.transaction(), conn.cursor() as cur:
        cur.execute(SCHEMA_DDL)
        cur.execute(JOINED_DDL)
        cur.execute("TRUNCATE titanic.joined")
        cur.execute(
            f"INSERT INTO titanic.joined (source, {columns})"
            f" SELECT 'original', {columns} FROM titanic.original"
            f" UNION ALL SELECT source_key, {columns} FROM titanic.synthetic"
        )
        cur.execute("SELECT count(*) FROM titanic.joined")
        return cur.fetchone()[0]


def _already_loaded(conn, key) -> bool:
    with conn.cursor() as cur:
        cur.execute("SELECT to_regclass('titanic.loads')")
        if cur.fetchone()[0] is None:
            return False
        cur.execute("SELECT 1 FROM titanic.loads WHERE source_key = %s", (key,))
        return cur.fetchone() is not None
