import os
import plistlib
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from macagency import i18n, menu, settings, usage
from macagency.hooks.claude import v2_1 as claude
from tests.helpers import fixture, sandbox


class I18nTests(unittest.TestCase):
    def test_every_message_has_both_languages(self):
        for key, entry in i18n.MESSAGES.items():
            self.assertEqual(set(entry), set(i18n.LANGUAGES), key)

    def test_setting_overrides_system_language(self):
        with sandbox(MACAGENCY_LANG="ko"):
            self.assertEqual(i18n.language(), "ko")
            settings.set_value("language", "en")
            self.assertEqual(i18n.language(), "en")
            self.assertEqual(usage.claude()[0]["label"], "Usage")
            self.assertEqual(menu.build()["language"], "en")
            request = claude.to_request("Stop", dict(fixture("claude", "v2_1", "Stop"), last_assistant_message=""))
            self.assertTrue(request["title"].endswith("Task complete") or request["subtitle"] == "Task complete")
            output = claude.to_output("PermissionRequest", {}, {"outcome": "deny"})
            self.assertEqual(output["hookSpecificOutput"]["decision"]["message"],
                             "The user denied this from the notification.")
            with self.assertRaises(ValueError):
                settings.set_value("language", "ja")

    def test_system_language_from_preferences(self):
        with tempfile.TemporaryDirectory() as home:
            prefs = Path(home) / "Library/Preferences/.GlobalPreferences.plist"
            prefs.parent.mkdir(parents=True)
            for preferred, expected in ((["ja-JP", "ko-KR"], "ko"), (["en-US"], "en"), (["ja-JP"], "en"), ([], "en")):
                prefs.write_bytes(plistlib.dumps({"AppleLanguages": preferred}, fmt=plistlib.FMT_BINARY))
                env = {k: v for k, v in os.environ.items() if k != "MACAGENCY_LANG"}
                with patch.dict(os.environ, dict(env, HOME=home), clear=True), patch.object(i18n, "_system", None):
                    self.assertEqual(i18n.system_language(), expected, preferred)


if __name__ == "__main__":
    unittest.main()
