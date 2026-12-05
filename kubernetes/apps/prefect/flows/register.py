"""REQ-011 — register the Titanic deployments on work pool `local` and run the ingest once.

Runs in the prefect-register Job. titanic-synthetic has no schedule: run it by hand.
"""

import time

from prefect import flow
from prefect.client.orchestration import get_client
from prefect.deployments import run_deployment
from prefect.exceptions import ObjectNotFound

SOURCE = "/opt/flows"
POOL = "local"


async def pool_exists() -> bool:
    async with get_client() as client:
        try:
            await client.read_work_pool(POOL)
        except ObjectNotFound:  # created by the worker on its first start
            return False
    return True


def main() -> None:
    import asyncio

    for _ in range(60):  # the worker creates the pool on its first start
        if asyncio.run(pool_exists()):
            break
        time.sleep(10)
    else:
        raise SystemExit(f"work pool {POOL!r} not found")
    flow.from_source(source=SOURCE, entrypoint="titanic.py:ingest_titanic").deploy(
        name="titanic-ingest", work_pool_name=POOL
    )
    flow.from_source(source=SOURCE, entrypoint="titanic.py:synthesize_titanic").deploy(
        name="titanic-synthetic", work_pool_name=POOL
    )
    flow.from_source(source=SOURCE, entrypoint="titanic.py:load_titanic_db").deploy(
        name="titanic-load-db", work_pool_name=POOL
    )
    flow.from_source(source=SOURCE, entrypoint="train.py:train_titanic").deploy(
        name="titanic-train", work_pool_name=POOL
    )
    # REQ-027: hourly drift of the last 24 h of inference inputs against the training data.
    flow.from_source(source=SOURCE, entrypoint="drift.py:drift_titanic").deploy(
        name="titanic-drift", work_pool_name=POOL, cron="0 * * * *"
    )
    run_deployment("titanic-ingest/titanic-ingest", timeout=0)


if __name__ == "__main__":
    main()
