"""REQ-012 — Spec: specs/requirements.md#REQ-012 (criteria 1 and 2), against a real PostgreSQL.

A throwaway postgres container plays datasets-db: the same schema, owner and reader grants as
the CNPG bootstrap (kubernetes/apps/datasets-db/database.yaml). Skipped without Docker.
"""

import io
import shutil
import subprocess
import time
import uuid

import pytest

psycopg = pytest.importorskip("psycopg")

import datasets_db

ORIGINAL = b"""PassengerId,Survived,Pclass,Name,Sex,Age,SibSp,Parch,Ticket,Fare,Cabin,Embarked
1,0,3,"Braund, Mr. Owen Harris",male,22,1,0,A/5 21171,7.25,,S
2,1,1,"Cumings, Mrs. John Bradley",female,38,1,0,PC 17599,71.2833,C85,C
3,1,3,"Heikkinen, Miss. Laina",female,,0,0,STON/O2. 3101282,7.925,,S
"""
SYNTHETIC = ORIGINAL.replace(b"Braund", b"Synth")
# The bootstrap SQL of datasets-db (postInitApplicationSQL), as the superuser.
BOOTSTRAP = [
    "CREATE ROLE app LOGIN PASSWORD 'app'",
    "CREATE DATABASE datasets OWNER app",
]
POST_INIT = [
    "CREATE ROLE reader LOGIN PASSWORD 'reader'",
    "CREATE ROLE jupyter LOGIN PASSWORD 'jupyter'",
    "CREATE SCHEMA titanic AUTHORIZATION app",
    "CREATE SCHEMA features AUTHORIZATION jupyter",
    "GRANT CONNECT ON DATABASE datasets TO jupyter, reader",
    "GRANT USAGE ON SCHEMA titanic TO jupyter, reader",
    "GRANT USAGE ON SCHEMA features TO reader",
    "ALTER DEFAULT PRIVILEGES FOR ROLE app IN SCHEMA titanic GRANT SELECT ON TABLES TO jupyter, reader",
    "ALTER DEFAULT PRIVILEGES FOR ROLE jupyter IN SCHEMA features GRANT SELECT ON TABLES TO reader",
]


@pytest.fixture(scope="module")
def pg():
    if not shutil.which("docker"):
        pytest.skip("docker not available")
    name = f"req012-{uuid.uuid4().hex[:8]}"
    subprocess.run(
        ["docker", "run", "-d", "--rm", "--name", name, "-e", "POSTGRES_PASSWORD=pw",
         "-p", "127.0.0.1::5432", "postgres:17-alpine"],
        check=True, capture_output=True,
    )  # fmt: skip
    try:
        port = (
            subprocess.run(
                ["docker", "port", name, "5432/tcp"],
                check=True,
                capture_output=True,
                text=True,
            )
            .stdout.split(":")[-1]
            .strip()
        )
        dsn = f"host=127.0.0.1 port={port} user=postgres password=pw dbname=postgres"
        for _ in range(60):
            try:
                with psycopg.connect(dsn, autocommit=True) as conn:
                    conn.execute("SELECT 1")
                break
            except psycopg.OperationalError:
                time.sleep(1)
        with psycopg.connect(dsn, autocommit=True) as conn:
            for sql in BOOTSTRAP:
                conn.execute(sql)
        with psycopg.connect(
            dsn.replace("dbname=postgres", "dbname=datasets"), autocommit=True
        ) as c:
            for sql in POST_INIT:
                c.execute(sql)
        base = f"host=127.0.0.1 port={port} dbname=datasets"
        yield {
            "owner": f"{base} user=app password=app",
            "reader": f"{base} user=reader password=reader",
            "jupyter": f"{base} user=jupyter password=jupyter",
        }
    finally:
        subprocess.run(["docker", "rm", "-f", name], check=False, capture_output=True)


@pytest.fixture
def owner(pg):
    with psycopg.connect(pg["owner"], autocommit=True) as conn:
        conn.execute(
            "DROP TABLE IF EXISTS titanic.joined, titanic.synthetic, titanic.original, titanic.loads"
        )
        with psycopg.connect(pg["jupyter"], autocommit=True) as jupyter:
            jupyter.execute("DROP TABLE IF EXISTS features.passenger")
        yield conn


class FakeS3:
    """list/get for the objects datasets_db reads; Metadata as S3 returns it."""

    def __init__(self, objects):
        self.objects = objects  # key -> (body, metadata)

    def get_object(self, Bucket, Key):
        from botocore.exceptions import ClientError

        if Key not in self.objects:
            raise ClientError({"Error": {"Code": "NoSuchKey"}}, "GetObject")
        body, meta = self.objects[Key]
        return {"Body": io.BytesIO(body), "Metadata": meta}

    def get_paginator(self, _name):
        objects = self.objects

        class Paginator:
            def paginate(self, Bucket, Prefix):
                yield {
                    "Contents": [
                        {"Key": k} for k in sorted(objects) if k.startswith(Prefix)
                    ]
                }

        return Paginator()


def load(s3, conn):
    return datasets_db.load_bucket(
        s3, conn, "datasets", "titanic/titanic.csv", "titanic/synthetic/"
    )


def test_req_012_loads_original_and_synthetic_with_seed_and_run(owner):
    s3 = FakeS3({
        "titanic/titanic.csv": (ORIGINAL, {}),
        "titanic/synthetic/a.csv": (SYNTHETIC, {"seed": "42", "run-id": "run-a"}),
    })  # fmt: skip
    assert load(s3, owner) == {"original": 1, "synthetic": 1, "skipped": 0}
    rows = owner.execute(
        "SELECT passenger_id, survived, name, age, cabin FROM titanic.original ORDER BY 1"
    ).fetchall()
    assert rows[0] == (1, 0, "Braund, Mr. Owen Harris", 22.0, None)
    assert rows[2][3] is None  # missing Age -> NULL
    syn = owner.execute(
        "SELECT source_key, row_number, seed, run_id, name FROM titanic.synthetic ORDER BY 2"
    ).fetchall()
    assert syn[0] == (
        "titanic/synthetic/a.csv",
        1,
        42,
        "run-a",
        "Synth, Mr. Owen Harris",
    )
    assert len(syn) == 3


def test_req_012_second_run_changes_nothing(owner):
    s3 = FakeS3({
        "titanic/titanic.csv": (ORIGINAL, {}),
        "titanic/synthetic/a.csv": (SYNTHETIC, {"seed": "1"}),
    })  # fmt: skip
    load(s3, owner)
    before = owner.execute(
        "SELECT source_key, loaded_at FROM titanic.loads ORDER BY 1"
    ).fetchall()
    assert load(s3, owner) == {"original": 0, "synthetic": 0, "skipped": 2}
    after = owner.execute(
        "SELECT source_key, loaded_at FROM titanic.loads ORDER BY 1"
    ).fetchall()
    assert before == after
    assert owner.execute("SELECT count(*) FROM titanic.synthetic").fetchone()[0] == 3


def test_req_012_new_synthetic_object_is_added(owner):
    objects = {
        "titanic/titanic.csv": (ORIGINAL, {}),
        "titanic/synthetic/a.csv": (SYNTHETIC, {}),
    }
    load(FakeS3(objects), owner)
    objects["titanic/synthetic/b.csv"] = (SYNTHETIC, {"seed": "7"})
    assert load(FakeS3(objects), owner) == {"original": 0, "synthetic": 1, "skipped": 2}
    assert owner.execute("SELECT count(*) FROM titanic.synthetic").fetchone()[0] == 6


def test_req_012_changed_original_replaces_the_table(owner):
    load(FakeS3({"titanic/titanic.csv": (ORIGINAL, {})}), owner)
    shorter = b"\n".join(ORIGINAL.splitlines()[:2]) + b"\n"
    assert load(FakeS3({"titanic/titanic.csv": (shorter, {})}), owner)["original"] == 1
    assert owner.execute("SELECT count(*) FROM titanic.original").fetchone()[0] == 1


def test_req_012_without_original_loads_only_synthetic(owner):
    s3 = FakeS3({"titanic/synthetic/a.csv": (SYNTHETIC, {})})
    assert load(s3, owner) == {"original": 0, "synthetic": 1, "skipped": 0}


def test_req_012_reader_can_select_but_not_write(pg, owner):
    load(FakeS3({"titanic/titanic.csv": (ORIGINAL, {})}), owner)
    with psycopg.connect(pg["reader"], autocommit=True) as reader:
        assert (
            reader.execute("SELECT count(*) FROM titanic.original").fetchone()[0] == 3
        )
        for sql in (
            "INSERT INTO titanic.original (passenger_id) VALUES (99)",
            "DELETE FROM titanic.original",
            "CREATE TABLE titanic.x (a int)",
        ):
            with pytest.raises(psycopg.errors.InsufficientPrivilege):
                reader.execute(sql)


def test_req_004_jupyter_reads_raw_and_owns_features(pg, owner):
    """T-043: jupyter reads titanic, cannot write it, and does feature engineering in features."""
    load(FakeS3({"titanic/titanic.csv": (ORIGINAL, {})}), owner)
    with psycopg.connect(pg["jupyter"], autocommit=True) as jupyter:
        assert (
            jupyter.execute("SELECT count(*) FROM titanic.original").fetchone()[0] == 3
        )
        for sql in (
            "INSERT INTO titanic.original (passenger_id) VALUES (99)",
            "UPDATE titanic.original SET age = 1",
            "CREATE TABLE titanic.x (a int)",
        ):
            with pytest.raises(psycopg.errors.InsufficientPrivilege):
                jupyter.execute(sql)
        jupyter.execute(
            "CREATE TABLE features.passenger AS"
            " SELECT passenger_id, sib_sp + parch + 1 AS family_size FROM titanic.original"
        )
        jupyter.execute("INSERT INTO features.passenger VALUES (100, 1)")
        assert (
            jupyter.execute("SELECT count(*) FROM features.passenger").fetchone()[0]
            == 4
        )
    with psycopg.connect(pg["reader"], autocommit=True) as reader:
        assert (
            reader.execute("SELECT count(*) FROM features.passenger").fetchone()[0] == 4
        )
        with pytest.raises(psycopg.errors.InsufficientPrivilege):
            reader.execute("INSERT INTO features.passenger VALUES (101, 1)")
    with (
        psycopg.connect(pg["owner"], autocommit=True) as app,
        pytest.raises(psycopg.errors.InsufficientPrivilege),
    ):
        app.execute("CREATE TABLE features.y (a int)")


def test_req_028_joined_has_original_and_synthetic_with_source(owner):
    s3 = FakeS3({
        "titanic/titanic.csv": (ORIGINAL, {}),
        "titanic/synthetic/a.csv": (SYNTHETIC, {"seed": "42"}),
    })  # fmt: skip
    load(s3, owner)
    assert datasets_db.rebuild_joined(owner) == 6
    rows = owner.execute(
        "SELECT source, count(*) FROM titanic.joined GROUP BY source ORDER BY source"
    ).fetchall()
    assert rows == [("original", 3), ("titanic/synthetic/a.csv", 3)]
    cols = [
        c.name
        for c in owner.execute("SELECT * FROM titanic.joined LIMIT 0").description
    ]
    assert cols[0] == "source" and set(datasets_db.COLUMNS.values()) <= set(cols)


def test_req_028_rebuild_replaces_the_previous_content(owner):
    s3 = FakeS3({"titanic/titanic.csv": (ORIGINAL, {})})
    load(s3, owner)
    datasets_db.rebuild_joined(owner)
    s3.objects["titanic/synthetic/b.csv"] = (SYNTHETIC, {})
    load(s3, owner)
    assert datasets_db.rebuild_joined(owner) == 6
    assert datasets_db.rebuild_joined(owner) == 6  # idempotent: no duplicates


def test_req_028_readers_can_select_joined(pg, owner):
    load(FakeS3({"titanic/titanic.csv": (ORIGINAL, {})}), owner)
    datasets_db.rebuild_joined(owner)
    for role in ("reader", "jupyter"):
        with psycopg.connect(pg[role]) as conn:
            assert (
                conn.execute("SELECT count(*) FROM titanic.joined").fetchone()[0] == 3
            )
