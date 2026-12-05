"""REQ-030 / T-083 — Spec: specs/requirements.md#REQ-030

Makes sure Harbor holds a semver tag of mlops/serving, the tag the ResourceSetInputProvider
serving-image deploys. On a new cluster there is none: this dispatches the Gitea release
workflow of mlops/titanic, which builds and pushes the images, and waits for the tag.

Idempotent: a tag already in Harbor ends it at once, and it never dispatches while a release
run is queued or running. Standard library only; TLS is verified against the local CA.
"""

import json
import os
import re
import ssl
import sys
import time
import urllib.error
import urllib.request

SEMVER = re.compile(r"^v?\d+\.\d+\.\d+$")


class Http:
    """Small JSON client: one SSL context, optional Authorization header."""

    def __init__(self, ca_file):
        self.ctx = ssl.create_default_context(cafile=ca_file)

    def request(self, method, url, auth=None, body=None):
        data = None if body is None else json.dumps(body).encode()
        req = urllib.request.Request(url, data=data, method=method)
        req.add_header("Accept", "application/json")
        if data is not None:
            req.add_header("Content-Type", "application/json")
        if auth:
            req.add_header("Authorization", auth)
        try:
            with urllib.request.urlopen(req, context=self.ctx, timeout=30) as r:
                raw = r.read()
                return r.status, (json.loads(raw) if raw else None)
        except urllib.error.HTTPError as e:
            return e.code, None


def harbor_auth(dockerconfig_path, registry):
    with open(dockerconfig_path) as f:
        return "Basic " + json.load(f)["auths"][registry]["auth"]


def has_semver_tag(http, harbor_url, repository, auth):
    """True when Harbor lists a semver tag; a repository that does not exist yet has none."""
    status, body = http.request(
        "GET", f"{harbor_url}/v2/{repository}/tags/list", auth=auth
    )
    if status == 404:
        return False
    if status != 200:
        raise RuntimeError(f"Harbor tags/list answered {status}")
    return any(SEMVER.match(t) for t in (body or {}).get("tags") or [])


def release_run_active(http, gitea_url, repo, workflow, auth):
    """True when a run of the workflow has not completed yet (queued, waiting or running)."""
    status, body = http.request(
        "GET", f"{gitea_url}/api/v1/repos/{repo}/actions/runs?limit=20", auth=auth
    )
    if status != 200:
        raise RuntimeError(f"Gitea actions/runs answered {status}")
    runs = (body or {}).get("workflow_runs") or []
    return any(
        workflow in (r.get("path") or "") and r.get("status") != "completed"
        for r in runs
    )


def dispatch(http, gitea_url, repo, workflow, ref, auth):
    url = f"{gitea_url}/api/v1/repos/{repo}/actions/workflows/{workflow}/dispatches"
    status, _ = http.request("POST", url, auth=auth, body={"ref": ref})
    if status not in (200, 201, 204):
        raise RuntimeError(f"Gitea dispatch answered {status}")


def run(http, cfg, sleep=time.sleep, log=print):
    """Returns 0 once the tag exists, 1 after cfg['max_dispatches'] runs left no tag.

    A new run can take a moment to be listed, so after a dispatch the next dispatch waits for
    cfg['idle_polls'] polls in a row with no active run.
    """
    harbor = harbor_auth(cfg["dockerconfig"], cfg["registry"])
    gitea = "token " + cfg["gitea_token"]
    args = (http, cfg["gitea_url"], cfg["gitea_repo"], cfg["workflow"])
    dispatches = 0
    idle = cfg["idle_polls"]  # nothing dispatched yet: free to dispatch
    while True:
        try:
            if has_semver_tag(http, cfg["harbor_url"], cfg["repository"], harbor):
                log(f"{cfg['repository']} has a release tag in Harbor: nothing to do")
                return 0
            if release_run_active(*args, gitea):
                idle = 0
                log("release run queued or running: waiting for its image")
            elif idle < cfg["idle_polls"]:
                idle += 1
            elif dispatches < cfg["max_dispatches"]:
                dispatch(*args, cfg["ref"], gitea)
                dispatches += 1
                idle = 0
                log(
                    f"dispatched {cfg['workflow']} on {cfg['ref']} ({dispatches}/{cfg['max_dispatches']})"
                )
            else:
                log(f"no tag after {dispatches} release runs: check the runs in Gitea")
                return 1
        except (
            OSError,
            RuntimeError,
            ValueError,
        ) as e:  # not answering yet, or not JSON
            log(f"retrying: {e}")
        sleep(cfg["poll_seconds"])


def config_from_env(env):
    return {
        "harbor_url": env.get("HARBOR_URL", "https://harbor.ai.local.test"),
        "registry": env.get("HARBOR_REGISTRY", "harbor.ai.local.test"),
        "repository": env.get("IMAGE_REPOSITORY", "mlops/serving"),
        "dockerconfig": env.get("DOCKERCONFIG", "/etc/harbor-pull/.dockerconfigjson"),
        "gitea_url": env.get("GITEA_URL", "https://gitea.ai.local.test"),
        "gitea_repo": env.get("GITEA_REPOSITORY", "mlops/titanic"),
        "workflow": env.get("WORKFLOW", "release.yaml"),
        "ref": env.get("REF", "main"),
        "gitea_token": env["GITEA_TOKEN"],
        "poll_seconds": int(env.get("POLL_SECONDS", "20")),
        "max_dispatches": int(env.get("MAX_DISPATCHES", "3")),
        "idle_polls": int(env.get("IDLE_POLLS", "3")),
    }


if __name__ == "__main__":
    environ = dict(os.environ)
    sys.exit(
        run(
            Http(environ.get("CA_FILE", "/etc/local-ca/ca.crt")),
            config_from_env(environ),
        )
    )
