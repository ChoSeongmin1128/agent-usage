"""python3 -m unittest discover Scripts"""

import datetime
import json
import time
import unittest
from unittest import mock
import xml.etree.ElementTree as ET

import release


class ReleaseTests(unittest.TestCase):
    def test_feed_describes_the_update_and_escapes_notes(self):
        feed = release.appcast("staging", "v1.2.0-stg.3", "1.2.0-stg.3", 7, "- A & B <c>\n", 42, "a+b/c==")
        item = ET.fromstring(feed).find("channel/item")
        sparkle = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
        self.assertEqual(item.findtext(sparkle + "version"), "7")
        self.assertEqual(item.findtext(sparkle + "shortVersionString"), "1.2.0-stg.3")
        self.assertEqual(item.findtext("description"), "- A & B <c>\n")
        enclosure = item.find("enclosure")
        self.assertEqual(enclosure.get(sparkle + "edSignature"), "a+b/c==")
        self.assertTrue(enclosure.get("url").endswith("/v1.2.0-stg.3/AgentUsage.dmg"))

    def test_cask_keeps_ruby_interpolation(self):
        text = release.cask("1.2.0", "0" * 64)
        self.assertIn("download/v#{version}/AgentUsage.dmg", text)
        self.assertIn('binary "#{appdir}/AgentUsage.app/Contents/Resources/agentusage"', text)

    def test_only_values_the_new_app_read_itself_count(self):
        start = time.time()
        def account(service, seconds, **changes):
            fetched = datetime.datetime.fromtimestamp(start + seconds, datetime.timezone.utc)
            return {"service": service, "is_current": True, "limits": [1],
                    "fetched_at": fetched.strftime("%Y-%m-%dT%H:%M:%SZ"), **changes}

        accounts = [account("claude", 2), account("codex", -5), account("antigravity", 2, is_current=False)]
        self.assertEqual(release.read_since(start, accounts), {"claude"})
        self.assertEqual(release.read_since(start, [{"service": "claude", "is_current": True, "limits": []}]), set())

    def test_hiding_one_account_does_not_hide_the_service(self):
        claude = {"service": "claude"}
        self.assertEqual(release.unread([claude], {"codex", "antigravity"}, {"claude"}), ({"claude"}, set()))
        self.assertEqual(release.unread([], {"codex", "antigravity"}, {"claude"}), (set(), {"claude"}))

    def test_the_cask_is_written_only_after_publishing(self):
        for arguments in [["prod", "--from", "v0.0.1-stg.1"], ["staging", "--candidate", "1", "--publish"]]:
            with mock.patch("sys.argv", ["release.py", *arguments, "--tap", "tap"]), mock.patch("sys.stderr"), \
                    self.assertRaises(SystemExit):
                release.main()

    def check(self, private=False, tag=None, draft=False, feed_build=3):
        """게시할 수 있는지 볼 때 저장소가 이 상태라면"""
        answers = {("rev-parse", "HEAD"): "head", ("rev-parse", "origin/main"): "head", ("status", "--porcelain"): "",
                   ("ls-remote", "--tags", "origin", "refs/tags/v1"): f"{tag}\trefs/tags/v1" if tag else ""}

        def github(*arguments):
            if arguments[1].endswith("per_page=100"):
                return json.dumps([{"draft": draft, "tag_name": "v1", "html_url": "초안 주소"}])
            return json.dumps({"private": private})

        with mock.patch.object(release, "git", lambda *arguments: answers.get(arguments, "")), \
                mock.patch.object(release, "github", github), \
                mock.patch.object(release, "published_build", lambda _: feed_build):
            return release.check_source("staging", "v1", 4, None, True)

    def test_publishing_stops_before_anything_users_can_see(self):
        self.assertEqual(self.check(), ("head", False))
        for state in [{"private": True}, {"draft": True}, {"tag": "other"}, {"tag": "head", "feed_build": 4}, {"feed_build": 4}]:
            with self.assertRaises(release.Stop, msg=str(state)):
                self.check(**state)

    def test_an_interrupted_release_continues_from_its_files(self):
        self.assertEqual(self.check(tag="head"), ("head", True))

    def test_the_feed_is_not_published_before_the_download_works(self):
        with mock.patch.object(release, "fetch", side_effect=release.urllib.error.URLError("없음")):
            with self.assertRaises(release.Stop):
                release.check_public_dmg("v1", None)

    def test_this_version_is_ready_to_release(self):
        release.release_notes(release.project_value("MARKETING_VERSION"))
        self.assertGreater(int(release.project_value("CURRENT_PROJECT_VERSION")), 0)


if __name__ == "__main__":
    unittest.main()
