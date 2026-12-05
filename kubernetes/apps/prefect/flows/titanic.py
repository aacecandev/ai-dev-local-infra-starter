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


def gaussian_copula(real, num_rows: int, seed: int):
    """SDV GaussianCopula fit on `real`, sampled with `seed`; returns (DataFrame, quality score)."""
    from sdv.evaluation import evaluate_quality
    from sdv.metadata import Metadata
    from sdv.single_table import GaussianCopulaSynthesizer

    # SDV 2.x takes every table as {name: DataFrame}, single-table synthesizers included.
    tables = {"titanic": real}
    metadata = Metadata.detect_from_dataframes(tables)
    synthesizer = GaussianCopulaSynthesizer(metadata)
    synthesizer.fit(tables)
    # SDV samples with a fixed seed unless one is set; sdv 2.2.0 exposes no public setter, so
    # this private call is pinned by test_req_011_gaussian_copula_seed_controls_output.
    synthesizer._set_random_state(seed)
    synthetic = synthesizer.sample(num_rows=num_rows)
    if isinstance(synthetic, dict):
        synthetic = synthetic["titanic"]
    report = evaluate_quality(tables, {"titanic": synthetic}, metadata, verbose=False)
    return synthetic, report.get_score()


def synthesize(
    s3,
    num_rows: int = DEFAULT_ROWS,
    seed: int | None = None,
    generate=gaussian_copula,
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
    body = s3.get_object(Bucket=BUCKET, Key=ORIGINAL_KEY)["Body"].read()
    real = pd.read_csv(io.BytesIO(body))
    if seed is None:
        seed = secrets.randbelow(2**31)
    synthetic, score = generate(real, num_rows, seed)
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
    """Generate SDV GaussianCopula synthetic Titanic rows (manual runs only).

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
    get_run_logger().info(
        "datasets-db: original loaded %(original)d, synthetic loaded %(synthetic)d,"
        " already there %(skipped)d",
        done,
    )
    if done["original"]:
        # REQ-021: new training data, so retrain (titanic-train trains on titanic.original).
        from prefect.deployments import run_deployment

        run_deployment(
            "titanic-train/titanic-train", parameters={"trigger": "new-data"}, timeout=0
        )
    return done
