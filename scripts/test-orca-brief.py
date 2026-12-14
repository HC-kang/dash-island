import json
import runpy
import unittest
from pathlib import Path
from unittest.mock import patch

brief = runpy.run_path(str(Path(__file__).with_name('orca-brief.py')))
NOW = 1_800_000_000_000


class BriefTests(unittest.TestCase):
    def setUp(self):
        self.reading = {"runtime": "host", "accountId": "private"}
        self.limit = {"provider": "claude", "status": "ok", "updatedAt": NOW,
                      "weekly": {"usedPercent": 32, "resetsAt": NOW + 90 * 60_000},
                      "usageMetadata": {"readingAccount": self.reading}}
        self.data = {"claude": {"activeAccountIdsByRuntime": {"host": "private"}},
                     "rateLimits": {"claude": self.limit}}

    def check(self, state):
        result = brief["inspect"](self.data, "claude", NOW, 90)
        self.assertEqual(result["state"], state)
        self.assertNotIn("private", json.dumps(result))
        return result.get("windows", {})

    def test_window_independence(self):
        self.limit.update(session=None, fableWeekly={"usedPercent": 100, "resetsAt": NOW+1})
        windows = self.check("matched")
        self.assertEqual(set(windows), {"weekly", "fableWeekly"})
        self.assertEqual(windows["weekly"]["state"], "reset")
        self.assertEqual(windows["fableWeekly"]["state"], "limit")

    def test_wrong_account_or_runtime(self):
        self.reading.update(runtime="wsl")
        self.assertFalse(self.check("mismatch"))
        self.reading.update(accountId="other", runtime="host")
        self.assertFalse(self.check("mismatch"))
        self.reading.clear()
        self.check("provider")

    def test_bad_clocks(self):
        for at in [None, NOW-300001, NOW+1, True]:
            self.limit["updatedAt"] = at
            self.check("stale")
        self.limit["updatedAt"] = NOW
        for reset in [None, NOW, NOW-1]:
            self.limit["weekly"]["resetsAt"] = reset
            self.assertEqual(self.check("matched")["weekly"], {"state": "check"})

    def test_invalid_data(self):
        for used in [None, True, -1, 101, float("nan"), "private"]:
            self.limit["weekly"]["usedPercent"] = used
            self.check("unknown")
        self.limit.update(error="private")
        self.check("unavailable")

    def test_no_session_fields(self):
        agent = {"state": "working", "agent": "codex", "lastAssistantMessage": "private"}
        result = {"agents": [agent, *[dict(agent, state=s) for s in ("waiting", "blocked", "done")]], "truncated": False}
        counts = brief["activity"](result)
        self.assertEqual(counts["working"]["codex"], 1)
        self.assertEqual(counts["attention"], {"codex": 2})
        self.assertNotIn("private", json.dumps(counts))
        result["truncated"] = True
        self.assertIsNone(brief["activity"](result))

    @patch("subprocess.run", side_effect=OSError("private"))
    def test_missing_cli(self, _):
        self.assertEqual(brief["query"]("account", "list"), {})


if __name__ == "__main__":
    unittest.main()
