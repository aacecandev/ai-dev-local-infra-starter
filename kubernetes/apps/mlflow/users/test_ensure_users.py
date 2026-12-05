"""REQ-014 / T-046 — Spec: specs/requirements.md#REQ-014 (criterion 2) for ensure_users.py.

A small in-process HTTP server plays the MLflow auth API (users/get, users/create,
users/update-password) with basic auth.
"""

import base64
import json
import threading
from http.server import BaseHTTPRequestHandler, HTTPServer
from typing import ClassVar
from urllib.parse import parse_qs, urlparse

import pytest

import ensure_users

ADMIN = ("admin", "adminpw")


class FakeMlflow(BaseHTTPRequestHandler):
    users: ClassVar[dict] = {}
    calls: ClassVar[list] = []
    models: ClassVar[set] = set()
    perms: ClassVar[dict] = {}  # (username, model) -> permission

    def log_message(self, *_):
        pass

    def _reply(self, status, body=None):
        raw = json.dumps(body or {}).encode() if status != 401 else b"Unauthorized"
        self.send_response(status)
        self.end_headers()
        self.wfile.write(raw)

    def _authorized(self):
        expected = "Basic " + base64.b64encode(":".join(ADMIN).encode()).decode()
        return self.headers.get("Authorization") == expected

    def do_GET(self):
        url = urlparse(self.path)
        if url.path == "/health":
            return self._reply(200)
        if not self._authorized():
            return self._reply(401)
        query = {k: v[0] for k, v in parse_qs(url.query).items()}
        if url.path.endswith("/registered-models/get"):
            return self._reply(200 if query["name"] in self.models else 404)
        if url.path.endswith("/users/permissions/get"):
            perm = self.perms.get((query["username"], query["resource_id"]), "READ")
            return self._reply(200, {"allowed": True, "permission": perm})
        name = query["username"]
        self.calls.append(("get", name))
        self._reply(200 if name in self.users else 404, {"user": {"username": name}})

    def _body(self):
        return json.loads(self.rfile.read(int(self.headers["Content-Length"])))

    def do_POST(self):
        if not self._authorized():
            return self._reply(401)
        body = self._body()
        path = urlparse(self.path).path
        if path.endswith("/registered-models/create"):
            self.calls.append(("create-model", body["name"]))
            self.models.add(body["name"])
            return self._reply(200)
        key = (body.get("username"), body.get("resource_id"))
        if path.endswith("/permissions/grant"):
            if key in self.perms:
                return self._reply(400, {"error_code": "RESOURCE_ALREADY_EXISTS"})
            self.calls.append(("grant", *key))
            self.perms[key] = body["permission"]
            return self._reply(200)
        if path.endswith("/permissions/revoke"):
            self.perms.pop(key, None)
            return self._reply(200)
        self.calls.append(("create", body["username"]))
        self.users[body["username"]] = body["password"]
        self._reply(200)

    def do_PATCH(self):
        if not self._authorized():
            return self._reply(401)
        body = self._body()
        self.calls.append(("update", body["username"]))
        self.users[body["username"]] = body["password"]
        self._reply(200)


@pytest.fixture
def mlflow():
    FakeMlflow.users, FakeMlflow.calls = {}, []
    FakeMlflow.models, FakeMlflow.perms = set(), {}
    server = HTTPServer(("127.0.0.1", 0), FakeMlflow)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    yield f"http://127.0.0.1:{server.server_port}"
    server.shutdown()


@pytest.fixture
def env(monkeypatch, mlflow):
    for key, value in {
        "MLFLOW_URL": mlflow,
        "MLFLOW_ADMIN_USERNAME": ADMIN[0],
        "MLFLOW_ADMIN_PASSWORD": ADMIN[1],
        "MLFLOW_USERS": "jupyter",
        "JUPYTER_USERNAME": "jupyter",
        "JUPYTER_PASSWORD": "pw1",
    }.items():
        monkeypatch.setenv(key, value)
    return monkeypatch


def test_req_014_creates_a_missing_user(env, capsys):
    assert ensure_users.main() == 0
    assert FakeMlflow.users == {"jupyter": "pw1"}
    assert "jupyter: created" in capsys.readouterr().out


def test_req_014_second_run_only_sets_the_same_password(env, capsys):
    ensure_users.main()
    ensure_users.main()
    assert FakeMlflow.users == {"jupyter": "pw1"}
    assert [c for c in FakeMlflow.calls if c[0] == "create"] == [("create", "jupyter")]
    assert "jupyter: updated" in capsys.readouterr().out


def test_req_014_rotated_password_is_applied(env):
    ensure_users.main()
    env.setenv("JUPYTER_PASSWORD", "pw2")
    ensure_users.main()
    assert FakeMlflow.users == {"jupyter": "pw2"}


def test_req_014_wrong_admin_fails(env):
    env.setenv("MLFLOW_ADMIN_PASSWORD", "wrong")
    with pytest.raises(RuntimeError, match="get jupyter: 401"):
        ensure_users.main()
    assert FakeMlflow.users == {}


def test_req_014_unreachable_server_stops_after_waiting(monkeypatch):
    monkeypatch.setattr(ensure_users.time, "sleep", lambda _: None)
    with pytest.raises(SystemExit, match="not ready"):
        ensure_users.wait_ready("http://127.0.0.1:9", attempts=2)


def test_req_014_username_is_url_encoded(env):
    env.setenv("JUPYTER_USERNAME", "team a&b")
    ensure_users.main()
    assert ("get", "team a&b") in FakeMlflow.calls
    assert FakeMlflow.users == {"team a&b": "pw1"}


@pytest.fixture
def models_env(env):
    env.setenv("MLFLOW_MODELS", "titanic-survival")
    env.setenv("MLFLOW_MODEL_EDITORS", "jupyter prefect")
    return env


def test_req_021_creates_the_model_and_grants_edit(models_env, capsys):
    ensure_users.main()
    assert FakeMlflow.models == {"titanic-survival"}
    assert FakeMlflow.perms == {
        ("jupyter", "titanic-survival"): "EDIT",
        ("prefect", "titanic-survival"): "EDIT",
    }
    assert "model titanic-survival: created" in capsys.readouterr().out


def test_req_021_second_run_keeps_model_and_grants(models_env, capsys):
    ensure_users.main()
    FakeMlflow.calls.clear()
    ensure_users.main()
    assert not [c for c in FakeMlflow.calls if c[0] in ("create-model", "grant")]
    out = capsys.readouterr().out
    assert "model titanic-survival: exists" in out
    assert "EDIT for prefect: kept" in out


def test_req_021_weaker_permission_is_raised_to_edit(models_env, capsys):
    FakeMlflow.models.add("titanic-survival")
    FakeMlflow.perms[("prefect", "titanic-survival")] = "READ"
    ensure_users.main()
    assert FakeMlflow.perms[("prefect", "titanic-survival")] == "EDIT"
    assert "EDIT for prefect: updated" in capsys.readouterr().out


def test_req_021_manage_is_kept(models_env):
    FakeMlflow.models.add("titanic-survival")
    FakeMlflow.perms[("jupyter", "titanic-survival")] = (
        "MANAGE"  # the creator's permission
    )
    ensure_users.main()
    assert FakeMlflow.perms[("jupyter", "titanic-survival")] == "MANAGE"
