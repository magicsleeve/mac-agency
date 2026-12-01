import json
import os
import unittest

from macagency import pending
from macagency.model import Request
from macagency.paths import pending_directory
from tests.helpers import sandbox


def make(actions=("allow", "deny")):
    return pending.PendingRequest(Request(kind="permission", agent="codex", title="t", body="b", actions=list(actions)))


class PendingTests(unittest.TestCase):
    def test_entry_lifecycle_and_schema(self):
        with sandbox():
            with make() as item:
                [entry] = pending.load_pending()
                self.assertEqual(entry["schema"], pending.SCHEMA)
                self.assertEqual(entry["actions"], ["allow", "deny"])
                pending.write_response(item.request_id, "allow")
                with self.assertRaises(FileExistsError):
                    pending.write_response(item.request_id, "deny")
                self.assertEqual(item.take_response(), {"action": "allow", "text": ""})
                self.assertIsNone(item.take_response())
            self.assertEqual(pending.load_pending(), [])
            self.assertEqual(list(pending_directory().iterdir()), [])

    def test_rejects_actions_the_request_does_not_offer(self):
        with sandbox():
            with make(actions=("allow", "deny")) as item:
                with self.assertRaises(ValueError):
                    pending.write_response(item.request_id, "always")
                with self.assertRaises(ValueError):
                    pending.write_response(item.request_id, "reply", "x")
                pending.write_response(item.request_id, "click")  # 창으로 이동은 언제나 가능

    def test_rejects_other_schema(self):
        with sandbox():
            directory = pending_directory()
            directory.mkdir(parents=True)
            (directory / "old.json").write_text(json.dumps({"schema": 99, "id": "old", "pid": os.getpid(),
                                                            "actions": ["allow"]}), encoding="utf-8")
            with self.assertRaises(ValueError):
                pending.write_response("old", "allow")

    def test_dead_process_entries_are_reaped(self):
        with sandbox():
            directory = pending_directory()
            directory.mkdir(parents=True)
            (directory / "dead.json").write_text(json.dumps({"schema": 1, "id": "dead", "pid": 99999999}), encoding="utf-8")
            (directory / "dead.response").write_text("{}", encoding="utf-8")
            self.assertEqual(pending.load_pending(), [])
            self.assertEqual(list(directory.iterdir()), [])

    def test_cleanup_on_exception(self):
        with sandbox():
            with self.assertRaises(RuntimeError):
                with make():
                    raise RuntimeError("boom")
            self.assertEqual(list(pending_directory().glob("*.json")), [])


if __name__ == "__main__":
    unittest.main()
