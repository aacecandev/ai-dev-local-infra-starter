"""REQ-011 — Titanic dataset in s3://datasets and SDV GaussianCopula synthetic copies.

Spec: specs/requirements.md#REQ-011. Heavy imports (boto3, hvac, pandas, sdv) live inside
functions so that loading this module for deployment registration needs only Prefect.
"""

from __future__ import annotations

import hashlib
import io
import os
import secrets
import urllib.request
from collections.abc import Callable
from datetime import UTC, datetime

from prefect import flow, get_run_logger, runtime

BUCKET = "datasets"
ORIGINAL_KEY = "titanic/titanic.csv"
SYNTHETIC_PREFIX = "titanic/synthetic/"
SOURCE_URL = (
    "https://raw.githubusercontent.com/datasciencedojo/datasets/"
    "f0ccab6a7ceafdff780052166fb6fab3311398eb/titanic.csv"
)
SOURCE_SHA256 = "4a437fde05fe5264e1701a7387ac6fb75393772ba38bb2c9c566405af5af4bd7"
DEFAULT_ROWS = 891


class OriginalDatasetMissing(RuntimeError):
    """titanic/titanic.csv is not in the bucket yet."""


def s3_client():
    """S3 client with the keys of the RustFS user prefect, read from OpenBao (never from env)."""
    import boto3
    import hvac
    from botocore.config import Config

    vault = hvac.Client(url=os.environ["VAULT_ADDR"])
    with open(os.environ["VAULT_K8S_TOKEN_PATH"], encoding="utf-8") as token:
        vault.auth.kubernetes.login(role=os.environ["VAULT_ROLE"], jwt=token.read())
    keys = vault.secrets.kv.v2.read_secret_version(
        path=os.environ["S3_CREDENTIALS_PATH"],
        mount_point="secret",
        raise_on_deleted_version=True,
    )["data"]["data"]
    return boto3.client(
        "s3",
        endpoint_url=os.environ["AWS_ENDPOINT_URL"],
        region_name=os.environ.get("AWS_REGION", "us-east-1"),
        aws_access_key_id=keys["accesskey"],
        aws_secret_access_key=keys["secretkey"],
        config=Config(s3={"addressing_style": "path"}),
    )


def object_exists(s3, key: str) -> bool:
    from botocore.exceptions import ClientError

    try:
        s3.head_object(Bucket=BUCKET, Key=key)
    except ClientError as err:
        if err.response.get("Error", {}).get("Code") in (
            "404",
            "NoSuchKey",
            "NotFound",
        ):
            return False
        raise
    return True


def fetch_url(url: str) -> bytes:
    with urllib.request.urlopen(url, timeout=60) as resp:
        return resp.read()


def ingest(s3, fetch: Callable[[str], bytes] = fetch_url) -> bool:
    """Upload the pinned Titanic CSV unless it is already there. Returns True if uploaded."""
    if object_exists(s3, ORIGINAL_KEY):
        return False
    data = fetch(SOURCE_URL)
    digest = hashlib.sha256(data).hexdigest()
    if digest != SOURCE_SHA256:
        raise ValueError(
            f"titanic.csv SHA-256 mismatch: expected {SOURCE_SHA256}, got {digest}"
        )
    s3.put_object(Bucket=BUCKET, Key=ORIGINAL_KEY, Body=data, ContentType="text/csv")
    return True


def synthesize(
    s3,
    num_rows: int = DEFAULT_ROWS,
    seed: int | None = None,
    generate=None,
    now=None,
    run_id: str | None = None,
):
    """Write synthetic rows next to the original. Returns (key, quality score, seed).

    Without a seed, a random one is drawn, so every run yields different rows; pass the logged
    seed back to reproduce a run.
    """
    import pandas as pd

    if num_rows < 1:
        raise ValueError("num_rows must be at least 1")
    if not object_exists(s3, ORIGINAL_KEY):
        raise OriginalDatasetMissing(
            f"s3://{BUCKET}/{ORIGINAL_KEY} not found: run the titanic-ingest deployment first"
        )
    import synthetic as syn
    import titanic_eda as eda
    from datasets_db import COLUMNS

    body = s3.get_object(Bucket=BUCKET, Key=ORIGINAL_KEY)["Body"].read()
    # REQ-028: learn from the rows the model trains on (cleaned, database column names).
    real, _ = eda.clean(pd.read_csv(io.BytesIO(body)).rename(columns=COLUMNS))
    if seed is None:
        seed = secrets.randbelow(2**31)
    rows, score = (generate or syn.generate)(real, num_rows, seed)
    # Same file layout as the original, so titanic-load-db reads it alike: identifiers are a
    # sequence, name, ticket and cabin are not generated.
    synthetic = pd.DataFrame({
        "passenger_id": range(1, len(rows) + 1), "name": None, "ticket": None, "cabin": None,
        **{c: rows[c].to_numpy() for c in syn.COLUMNS},
    })[list(COLUMNS.values())].rename(columns={v: k for k, v in COLUMNS.items()})  # fmt: skip
    stamp = (now or datetime.now(UTC)).strftime("%Y%m%dT%H%M%S%fZ")
    key = f"{SYNTHETIC_PREFIX}titanic_synthetic_{stamp}.csv"
    # The seed and the flow run travel with the object, so titanic-load-db can record them.
    metadata = {"seed": str(seed)} | ({"run-id": run_id} if run_id else {})
    s3.put_object(
        Bucket=BUCKET,
        Key=key,
        Body=synthetic.to_csv(index=False).encode(),
        ContentType="text/csv",
        Metadata=metadata,
    )
    return key, score, seed


@flow(name="titanic-ingest")
def ingest_titanic() -> bool:
    """Make the Titanic dataset available at s3://datasets/titanic/titanic.csv (idempotent)."""
    uploaded = ingest(s3_client())
    get_run_logger().info(
        "Uploaded s3://%s/%s" if uploaded else "s3://%s/%s already exists; left alone",
        BUCKET,
        ORIGINAL_KEY,
    )
    load_titanic_db()  # REQ-012: the database follows the bucket
    return uploaded


@flow(name="titanic-synthetic")
def synthesize_titanic(num_rows: int = DEFAULT_ROWS, seed: int | None = None) -> str:
    """Generate synthetic Titanic rows with SDV (TVAE on the cleaned features; manual runs only).

    Leave `seed` empty for new rows on every run; set it to reproduce an earlier run.
    """
    key, score, seed = synthesize(
        s3_client(), num_rows, seed, run_id=runtime.flow_run.id
    )
    get_run_logger().info(
        "Wrote s3://%s/%s (seed %d, SDV quality score %.3f)", BUCKET, key, seed, score
    )
    load_titanic_db()  # REQ-012: the database follows the bucket
    return key


@flow(name="titanic-load-db")
def load_titanic_db() -> dict:
    """Load the original and every new synthetic object into datasets-db (idempotent)."""
    import datasets_db

    with datasets_db.connect() as conn:
        done = datasets_db.load_bucket(
            s3_client(), conn, BUCKET, ORIGINAL_KEY, SYNTHETIC_PREFIX
        )
        # REQ-028: titanic.joined (what titanic-train trains on) follows every new load.
        changed = bool(
            done["original"] or done["synthetic"]
        ) or not datasets_db.joined_exists(conn)
        if changed:
            done["joined"] = datasets_db.rebuild_joined(conn)
    get_run_logger().info(
        "datasets-db: original loaded %(original)d, synthetic loaded %(synthetic)d,"
        " already there %(skipped)d, joined rows %(joined)s",
        {"joined": "unchanged", **done},
    )
    if changed:
        # New training data, so retrain.
        from prefect.deployments import run_deployment

        run_deployment(
            "titanic-train/titanic-train", parameters={"trigger": "new-data"}, timeout=0
        )
    return done
