"""Offline release lifecycle tests. No GitHub, Keychain or Apple requests."""
import json
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import release
import route

SHA = "a" * 40
OTHER = "b" * 40
REPO = release.REPO


def pr(head, base, repo=REPO, merged=True):
    return {"head": {"ref": head, "repo": {"full_name": repo}},
            "base": {"ref": base, "repo": {"full_name": REPO}},
            "merged_at": "now" if merged else None, "merge_commit_sha": SHA}


def published(tag, build, commit=SHA):
    return {"tag_name": tag, "draft": False, "id": build, "prerelease": "-beta." in tag,
            "body": f"<!-- typeee {commit} {build} {'1'*64} {'2'*64} -->",
            "assets": [{"name": f} for f in release.files(tag)]}


class PromotionTests(unittest.TestCase):
    def test_merge_proof(self):
        for head, base, expected in [
            ("feature/abc", "dev", "test"), ("main", "dev", ""),
            ("feature/abc", "main", ""), ("dev", "main", "stable")
        ]:
            event = pr(head, base)
            self.assertEqual(route.merged_channel([event], REPO, base, SHA), expected)
            self.assertEqual(route.merged_channel([event], REPO, base, OTHER), "")
            self.assertEqual(route.merged_channel([event], REPO, "other", SHA), "")
        self.assertEqual(route.merged_channel([pr("dev", "main", repo="fork/Typeee")], REPO, "main", SHA), "")
        self.assertEqual(route.merged_channel([pr("dev", "main", merged=False)], REPO, "main", SHA), "")
        self.assertEqual(route.merged_channel([], REPO, "dev", SHA), "")
        self.assertEqual(route.route({"created": True}, REPO), "")
        self.assertEqual(route.route({"pull_request": pr("dev", "main")}, REPO), "")
        with self.assertRaises(SystemExit):
            route.route({"pull_request": pr("feature", "main")}, REPO)

    def test_auto_version_and_build(self):
        self.assertEqual(release.plan("test", SHA, "2.0.0", [], {}), ("v2.0.0-beta.19", "2.0.0", 19, 18))
        beta = published("v2.0.0-beta.19", 19)
        self.assertEqual(release.plan("stable", OTHER, "2.0.0", [beta], {}),
                         ("v2.0.0", "2.0.0", 20, 19))
        prod = published("v2.0.0", 20, OTHER)
        releases = [prod, beta]
        self.assertEqual(release.plan("test", "c"*40, "2.0.0", releases, {})[0], "v2.0.1-beta.21")
        self.assertEqual(release.plan("stable", "c"*40, "2.1.0", releases, {"test": (27,)}),
                         ("v2.1.0", "2.1.0", 28, 27))
        self.assertEqual(release.plan("stable", OTHER, "2.0.0", releases, {})[0], "v2.0.0")
        with self.assertRaises(SystemExit):
            release.plan("test", SHA, "2.0.0", releases, {"test": (21,)})

    def test_image_name_carries_the_version(self):
        self.assertEqual(release.files("v2.0.0")[0], "Typeee-2.0.0.dmg")
        self.assertEqual(release.files("v2.0.1-beta.21")[0], "Typeee-2.0.1-beta.21.dmg")
        # The build scripts name the file. The publisher must look for the same one.
        info = plistlib.loads(release.INFO.read_bytes())
        version, build = info["CFBundleShortVersionString"], info["CFBundleVersion"]
        for lane, tag in (("stable", f"v{version}"), ("test", f"v{version}-beta.{build}")):
            name = subprocess.check_output(
                ["bash", "-c", "source scripts/distribution-common.sh; configure_channel $0; echo $tag $image_name", lane],
                text=True)
            self.assertEqual(name.split(), [tag, release.files(tag)[0]])

    def test_draft_and_immutability(self):
        entry = dict(tag_name="v2.0.0", name="Typeee 2.0.0", draft=True, body="Original note",
                     prerelease=False, assets=[], target_commitish="main")
        self.assertEqual(release.check_target(entry, "v2.0.0", SHA, False, None), "build")
        for changes in (dict(assets=[{"name": "Typeee-2.0.0.dmg"}]), dict(draft=False),
                        dict(target_commitish="other"), dict(prerelease=True)):
            with self.assertRaises(SystemExit):
                release.check_target({**entry, **changes}, "v2.0.0", SHA, False, None)
        with self.assertRaises(SystemExit):
            release.check_target(None, "v2.0.0", SHA, False, {"ref": "already set"})
        complete = published("v2.0.0", 19)
        self.assertEqual(release.check_target(complete, "v2.0.0", SHA, False, None), "resume")
        with self.assertRaises(SystemExit):
            release.check_target(complete, "v2.0.0", OTHER, False, None)

    def test_safe_draft_recovery(self):
        entry = dict(published("v2.0.0", 19), draft=True, assets=[], target_commitish=SHA)
        self.assertEqual(release.plan("stable", SHA, "2.0.0", [entry], {})[2:], (19, 18))
        self.assertEqual(release.check_target(entry, "v2.0.0", SHA, False, None), "build")
        with self.assertRaises(SystemExit):
            release.plan("stable", SHA, "2.0.0", [entry], {"test": (20,)})
        entry["assets"].append({"name": "Typeee-2.0.0.dmg"})
        with self.assertRaises(SystemExit):
            release.check_target(entry, "v2.0.0", SHA, False, None)

    def test_feed_is_compare_and_swap(self):
        with patch.object(release, "api") as api, patch.object(release, "feed_state",
                return_value={"test": (19, "old-id", b"same")}):
            release.update_feed("test", 19, b"same")
            api.assert_not_called()
            with self.assertRaises(SystemExit):
                release.update_feed("test", 19, b"conflicting")
            release.update_feed("test", 20, b"next")
            url, method, data = api.call_args.args
            self.assertEqual((url, method, data["sha"], data["branch"]),
                             ("contents/v2/test/appcast.xml", "PUT", "old-id", "gh-pages"))

    def test_no_feed_when_public_dmg_differs(self):
        with tempfile.TemporaryDirectory() as temp:
            (Path(temp) / "plan.json").write_text(json.dumps({"build": 19, "tag": "v2.0.0"}))
            with patch.dict(os.environ, GITHUB_REPOSITORY=REPO, CHANNEL="stable", GITHUB_SHA=SHA,
                            RUNNER_TEMP=temp), patch("sys.argv", ["release.py", "publish"]), \
                    patch.object(release, "publish_release"), patch.object(release, "update_feed") as feed, \
                    patch.object(release, "verify_public", side_effect=SystemExit):
                with self.assertRaises(SystemExit):
                    release.main()
                feed.assert_not_called()
