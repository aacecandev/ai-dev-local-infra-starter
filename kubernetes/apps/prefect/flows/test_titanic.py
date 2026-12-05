"""REQ-011 — Spec: specs/requirements.md#REQ-011 (criteria 2 and 3)."""

import hashlib
import io
import logging
from datetime import UTC, datetime
from pathlib import Path

import pandas as pd
import pytest
from botocore.exceptions import ClientError

import datasets_db
import synthetic
import titanic

CSV = b"PassengerId,Survived,Pclass\n1,0,3\n2,1,1\n"
# Every column of the real file, as titanic_eda.clean() needs them.
FULL_CSV = (
    b"PassengerId,Survived,Pclass,Name,Sex,Age,SibSp,Parch,Ticket,Fare,Cabin,Embarked\n"
    b'1,0,3,"Braund, Mr. Owen",male,22,1,0,A/5 21171,7.25,,S\n'
    b'2,1,1,"Cumings, Mrs. John",female,38,1,0,PC 17599,71.2833,C85,C\n'
    b'3,1,3,"Heikkinen, Miss. Laina",female,26,0,0,STON/O2,7.925,,S\n'
)


class FakeBody:
    def __init__(self, data):
        self.data = data

    def read(self):
        return self.data


class FakeS3:
    def __init__(self, objects=None):
        self.objects = dict(objects or {})
        self.metadata = {}

    def head_object(self, Bucket, Key):
        if (Bucket, Key) not in self.objects:
            raise ClientError({"Error": {"Code": "404"}}, "HeadObject")
        return {}

    def get_object(self, Bucket, Key):
        return {"Body": FakeBody(self.objects[(Bucket, Key)])}

    def put_object(self, Bucket, Key, Body, ContentType, Metadata=None):
        self.objects[(Bucket, Key)] = Body
        self.metadata[(Bucket, Key)] = Metadata or {}


@pytest.fixture
def pinned(monkeypatch):
    monkeypatch.setattr(titanic, "SOURCE_SHA256", hashlib.sha256(CSV).hexdigest())


def test_req_011_ingest_uploads_original(pinned):
    s3 = FakeS3()
    assert titanic.ingest(s3, fetch=lambda url: CSV) is True
    assert s3.objects[("datasets", "titanic/titanic.csv")] == CSV


def test_req_011_ingest_is_idempotent(pinned):
    s3 = FakeS3({("datasets", "titanic/titanic.csv"): b"existing"})
    fetched = []
    assert titanic.ingest(s3, fetch=lambda url: fetched.append(url) or CSV) is False
    assert fetched == []
    assert s3.objects[("datasets", "titanic/titanic.csv")] == b"existing"


def test_req_011_ingest_rejects_wrong_checksum():
    s3 = FakeS3()
    with pytest.raises(ValueError, match="SHA-256 mismatch"):
        titanic.ingest(s3, fetch=lambda url: b"tampered")
    assert s3.objects == {}


def test_req_011_ingest_source_is_pinned_commit():
    assert "/f0ccab6a7ceafdff780052166fb6fab3311398eb/" in titanic.SOURCE_URL


def test_req_011_synthetic_fails_without_original():
    s3 = FakeS3()
    with pytest.raises(
        titanic.OriginalDatasetMissing, match="run the titanic-ingest deployment"
    ):
        titanic.synthesize(
            s3, generate=lambda real, n, seed: pytest.fail("must not generate")
        )
    assert s3.objects == {}


def test_req_011_synthetic_writes_timestamped_csv():
    """REQ-028: the generator gets the cleaned rows; the CSV keeps every column the loader reads."""
    s3 = FakeS3({("datasets", "titanic/titanic.csv"): FULL_CSV})
    seen = {}

    def generate(real, num_rows, seed):
        seen["rows"], seen["cols"], seen["seed"] = num_rows, list(real.columns), seed
        return real[synthetic.COLUMNS].sample(
            n=num_rows, replace=True, random_state=0
        ), 0.9

    now = datetime(2026, 12, 4, 10, 30, 0, tzinfo=UTC)
    key, score, seed = titanic.synthesize(
        s3, num_rows=5, seed=7, generate=generate, now=now
    )
    assert key == "titanic/synthetic/titanic_synthetic_20261204T103000000000Z.csv"
    assert score == 0.9
    assert seed == 7
    assert seen["rows"] == 5 and seen["seed"] == 7
    assert set(synthetic.COLUMNS) <= set(seen["cols"])  # cleaned, database names
    written = pd.read_csv(io.BytesIO(s3.objects[("datasets", key)]))
    assert len(written) == 5
    assert list(written.columns) == list(datasets_db.COLUMNS)  # what load_object reads
    assert list(written["PassengerId"]) == [1, 2, 3, 4, 5]
    assert written[["Name", "Ticket", "Cabin"]].isna().all().all()
    assert s3.objects[("datasets", "titanic/titanic.csv")] == FULL_CSV


def test_req_011_synthetic_rejects_zero_rows():
    with pytest.raises(ValueError, match="at least 1"):
        titanic.synthesize(
            FakeS3({("datasets", "titanic/titanic.csv"): CSV}), num_rows=0
        )


def test_req_011_synthetic_has_no_schedule_and_ingest_runs_on_registration():
    src = (Path(__file__).parent / "register.py").read_text(encoding="utf-8")
    # Only titanic-drift (REQ-027) is scheduled; every other deployment runs on demand.
    calls = src.split("flow.from_source(")[1:]  # one chunk per deployment
    for call in calls:
        scheduled = any(
            k in call
            for k in ("schedule=", "schedules=", "cron=", "interval=", "rrule=")
        )
        assert scheduled == ('name="titanic-drift"' in call), call
    assert any('name="titanic-synthetic"' in c for c in calls)
    assert 'run_deployment("titanic-ingest/titanic-ingest"' in src


def test_req_011_synthetic_without_seed_draws_a_random_one():
    s3 = FakeS3({("datasets", "titanic/titanic.csv"): FULL_CSV})
    seeds = []

    def generate(real, num_rows, seed):
        seeds.append(seed)
        return real[synthetic.COLUMNS], 0.5

    _, _, first = titanic.synthesize(s3, num_rows=2, generate=generate)
    _, _, second = titanic.synthesize(s3, num_rows=2, generate=generate)
    assert seeds == [first, second]
    assert first != second
    assert all(isinstance(x, int) and 0 <= x < 2**31 for x in seeds)


def test_req_011_synthetic_flow_passes_seed_through(monkeypatch):
    """The Prefect flow itself (what the deployment runs) takes `seed` and writes the CSV."""
    pytest.importorskip("sdv")
    # REQ-028: the real file layout, which titanic_eda.clean() needs (40 copies of 3 rows).
    lines = FULL_CSV.decode().splitlines()
    s3 = FakeS3(
        {
            ("datasets", "titanic/titanic.csv"): (
                "\n".join([lines[0], *lines[1:] * 40]) + "\n"
            ).encode()
        }
    )
    monkeypatch.setattr(titanic, "s3_client", lambda: s3)
    # .fn runs the body without a Prefect run context, where get_run_logger is unavailable.
    monkeypatch.setattr(titanic, "get_run_logger", lambda: logging.getLogger("test"))
    loads = []
    monkeypatch.setattr(titanic, "load_titanic_db", lambda: loads.append(1))
    keys = [titanic.synthesize_titanic.fn(num_rows=20, seed=5) for _ in range(2)]
    outputs = [s3.objects[("datasets", k)] for k in keys]
    assert outputs[0] == outputs[1]
    assert "seed" in titanic.synthesize_titanic.parameters.properties
    assert loads == [1, 1]  # REQ-012: each synthetic run ends with a database load
    assert s3.metadata[("datasets", keys[0])]["seed"] == "5"


def test_req_012_synthetic_object_carries_seed_and_run_id():
    s3 = FakeS3({("datasets", "titanic/titanic.csv"): FULL_CSV})
    key, _, _ = titanic.synthesize(
        s3,
        num_rows=2,
        seed=9,
        run_id="run-1",
        generate=lambda real, n, seed: (real[synthetic.COLUMNS].head(n), 0.5),
    )
    assert s3.metadata[("datasets", key)] == {"seed": "9", "run-id": "run-1"}


@pytest.mark.parametrize(
    ("done", "joined_exists", "rebuilt", "trained"),
    [
        ({"original": 1, "synthetic": 0, "skipped": 0}, True, True, True),
        ({"original": 0, "synthetic": 2, "skipped": 1}, True, True, True),
        ({"original": 0, "synthetic": 0, "skipped": 3}, True, False, False),
        ({"original": 0, "synthetic": 0, "skipped": 3}, False, True, True),
    ],
)
def test_req_028_load_rebuilds_joined_and_retrains_when_it_changed(
    monkeypatch, done, joined_exists, rebuilt, trained
):
    """titanic-load-db: new original or synthetic rows (or no joined yet) -> rebuild + train."""
    import contextlib

    import prefect.deployments

    calls = []
    monkeypatch.setattr(titanic, "s3_client", lambda: None)
    monkeypatch.setattr(titanic, "get_run_logger", lambda: logging.getLogger("test"))
    monkeypatch.setattr(datasets_db, "connect", lambda: contextlib.nullcontext("conn"))
    monkeypatch.setattr(datasets_db, "load_bucket", lambda *a: dict(done))
    monkeypatch.setattr(datasets_db, "joined_exists", lambda conn: joined_exists)
    monkeypatch.setattr(
        datasets_db, "rebuild_joined", lambda conn: calls.append("rebuild") or 9
    )
    monkeypatch.setattr(
        prefect.deployments,
        "run_deployment",
        lambda name, **kw: calls.append((name, kw["parameters"])),
    )
    titanic.load_titanic_db.fn()
    assert ("rebuild" in calls) == rebuilt
    assert (
        ("titanic-train/titanic-train", {"trigger": "new-data"}) in calls
    ) == trained
