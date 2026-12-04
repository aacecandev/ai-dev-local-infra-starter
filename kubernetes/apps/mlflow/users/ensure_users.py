"""REQ-014 / T-046 — create or update MLflow basic-auth users through the MLflow API.

Run by the Job mlflow-users as the MLflow admin. Each user comes from an environment pair
<NAME>_USERNAME / <NAME>_PASSWORD (read from OpenBao-fed Secrets), listed in MLFLOW_USERS.
Idempotent: an existing user only gets its password set again, so a second run changes nothing.
Standard library only (no extra dependency in the MLflow image).
"""

from __future__ import annotations

import base64
import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request


def request(
    base: str, admin: tuple[str, str], method: str, path: str, body: dict | None = None
):
    token = base64.b64encode(f"{admin[0]}:{admin[1]}".encode()).decode()
    req = urllib.request.Request(
        f"{base}{path}",
        method=method,
        data=json.dumps(body).encode() if body is not None else None,
        headers={"Authorization": f"Basic {token}", "Content-Type": "application/json"},
    )
    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
            return resp.status, _json(resp.read())
    except urllib.error.HTTPError as err:
        return err.code, _json(err.read())


def _json(raw: bytes):
    """Response body as JSON, or as text when it is not (a 401 answers in plain text)."""
    try:
        return json.loads(raw or b"{}")
    except ValueError:
        return raw.decode(errors="replace")[:200]


def wait_ready(base: str, attempts: int = 60, delay: float = 5.0) -> None:
    for _ in range(attempts):
        try:
            with urllib.request.urlopen(f"{base}/health", timeout=10) as resp:
                if resp.status == 200:
                    return
        except OSError:
            pass
        time.sleep(delay)
    raise SystemExit(f"MLflow at {base} not ready")


def ensure_user(base: str, admin: tuple[str, str], username: str, password: str) -> str:
    """Return 'created' or 'updated'; raise on any other answer."""
    status, _ = request(
        base,
        admin,
        "GET",
        f"/api/2.0/mlflow/users/get?username={urllib.parse.quote(username, safe='')}",
    )
    if status == 200:
        status, body = request(
            base,
            admin,
            "PATCH",
            "/api/2.0/mlflow/users/update-password",
            {"username": username, "password": password},
        )
        if status != 200:
            raise RuntimeError(f"update-password {username}: {status} {body}")
        return "updated"
    if status != 404:
        raise RuntimeError(f"get {username}: {status}")  # 401: wrong admin credentials
    status, body = request(
        base,
        admin,
        "POST",
        "/api/2.0/mlflow/users/create",
        {"username": username, "password": password},
    )
    if status != 200:
        raise RuntimeError(f"create {username}: {status} {body}")
    return "created"


def main() -> int:
    base = os.environ.get("MLFLOW_URL", "http://mlflow.mlflow.svc").rstrip("/")
    admin = (os.environ["MLFLOW_ADMIN_USERNAME"], os.environ["MLFLOW_ADMIN_PASSWORD"])
    wait_ready(base)
    for name in os.environ["MLFLOW_USERS"].split():
        prefix = name.upper()
        username = os.environ[f"{prefix}_USERNAME"]
        print(
            f"{username}: {ensure_user(base, admin, username, os.environ[f'{prefix}_PASSWORD'])}"
        )
    return 0


if __name__ == "__main__":
    sys.exit(main())
