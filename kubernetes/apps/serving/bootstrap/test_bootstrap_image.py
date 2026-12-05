"""REQ-030 / T-083 — Spec: specs/requirements.md#REQ-030

Unit tests of bootstrap_image.py with a fake HTTP client. Run: python3 -I test_bootstrap_image.py
"""

import json
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import bootstrap_image as b

TAGS = "https://harbor.test/v2/mlops/serving/tags/list"
RUNS = "https://gitea.test/api/v1/repos/mlops/titanic/actions/runs?limit=20"
DISPATCH = "https://gitea.test/api/v1/repos/mlops/titanic/actions/workflows/release.yaml/dispatches"


class FakeHttp:
    """Answers from per-URL scripts; the last answer of a script repeats."""

    def __init__(self, tags, runs):
        self.answers = {TAGS: list(tags), RUNS: list(runs)}
        self.calls = []

    def request(self, method, url, auth=None, body=None):
        self.calls.append((method, url, auth, body))
        if url == DISPATCH:
            return 204, None
        script = self.answers[url]
        answer = script.pop(0) if len(script) > 1 else script[0]
        if isinstance(answer, Exception):
            raise answer
        return answer

    def dispatches(self):
        return [c for c in self.calls if c[1] == DISPATCH]


def run_of(status):
    return {
        "workflow_runs": [{"path": "release.yaml@refs/heads/main", "status": status}]
    }


NO_REPO = (404, None)
NO_RUNS = (200, {"workflow_runs": []})
TAGGED = (200, {"name": "mlops/serving", "tags": ["1.0.0"]})


class BootstrapTest(unittest.TestCase):
    def setUp(self):
        d = tempfile.mkdtemp()
        self.dockerconfig = os.path.join(d, "config.json")
        with open(self.dockerconfig, "w") as f:
            json.dump({"auths": {"harbor.test": {"auth": "cm9ib3Q6cHc="}}}, f)
        self.cfg = {
            "harbor_url": "https://harbor.test",
            "registry": "harbor.test",
            "repository": "mlops/serving",
            "dockerconfig": self.dockerconfig,
            "gitea_url": "https://gitea.test",
            "gitea_repo": "mlops/titanic",
            "workflow": "release.yaml",
            "ref": "main",
            "gitea_token": "tok",
            "poll_seconds": 0,
            "max_dispatches": 3,
            "idle_polls": 2,
        }

    def go(self, http):
        return b.run(http, self.cfg, sleep=lambda s: None, log=lambda m: None)

    def test_req_030_tag_present_exits_without_dispatch(self):
        http = FakeHttp([TAGGED], [NO_RUNS])
        self.assertEqual(self.go(http), 0)
        self.assertEqual(http.dispatches(), [])

    def test_req_030_no_image_dispatches_once_then_waits_for_the_tag(self):
        http = FakeHttp(
            [NO_REPO, NO_REPO, NO_REPO, NO_REPO, TAGGED],
            [NO_RUNS, (200, run_of("queued")), (200, run_of("in_progress"))],
        )
        self.assertEqual(self.go(http), 0)
        self.assertEqual(len(http.dispatches()), 1)
        method, _, auth, body = http.dispatches()[0]
        self.assertEqual((method, auth, body), ("POST", "token tok", {"ref": "main"}))

    def test_req_030_never_dispatches_while_a_run_is_active(self):
        http = FakeHttp([NO_REPO, NO_REPO, TAGGED], [(200, run_of("running"))])
        self.assertEqual(self.go(http), 0)
        self.assertEqual(http.dispatches(), [])

    def test_req_030_run_not_listed_yet_does_not_trigger_a_second_dispatch(self):
        # Two idle polls right after the dispatch are still within idle_polls=2.
        http = FakeHttp([NO_REPO, NO_REPO, NO_REPO, TAGGED], [NO_RUNS])
        self.assertEqual(self.go(http), 0)
        self.assertEqual(len(http.dispatches()), 1)

    def test_req_030_gives_up_after_max_dispatches(self):
        http = FakeHttp([NO_REPO], [NO_RUNS])
        self.assertEqual(self.go(http), 1)
        self.assertEqual(len(http.dispatches()), 3)

    def test_req_030_unreachable_services_are_retried(self):
        http = FakeHttp([OSError("connection refused"), (503, None), TAGGED], [NO_RUNS])
        self.assertEqual(self.go(http), 0)
        self.assertEqual(http.dispatches(), [])

    def test_req_030_a_non_json_answer_is_retried(self):
        http = FakeHttp([ValueError("Expecting value"), TAGGED], [NO_RUNS])
        self.assertEqual(self.go(http), 0)

    def test_req_030_harbor_uses_the_pull_robot_basic_auth(self):
        http = FakeHttp([TAGGED], [NO_RUNS])
        self.go(http)
        self.assertEqual(http.calls[0][2], "Basic cm9ib3Q6cHc=")

    def test_req_030_only_semver_tags_count(self):
        http = FakeHttp(
            [(200, {"tags": ["latest", "sha-abc"]}), TAGGED], [(200, run_of("running"))]
        )
        self.assertEqual(self.go(http), 0)
        self.assertEqual(sum(1 for c in http.calls if c[1] == TAGS), 2)


if __name__ == "__main__":
    unittest.main()
