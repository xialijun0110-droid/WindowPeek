"""从仓库根目录运行 python3 -B -m unittest discover -s Tests。"""
import os
import plistlib
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from scripts import release as r


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.directory = Path(tmp.name)
        self.plist = self.directory / "Info.plist"
        self.original = Path(r.PLIST).read_bytes()
        self.plist.write_bytes(self.original)
        self.info = plistlib.loads(self.original)
        self.version = self.info["CFBundleShortVersionString"]
        self.rule = r.requirement(["a" * 40, "b" * 40])
        self.pin = "ABCDEF0123" * 4

    def test_version_changes_preserve_update_settings(self):
        major, minor, patch_number = r.version_tuple(self.version)
        new = f"{major}.{minor}.{patch_number + 1}"
        previous, info = r.update_info(self.plist, new)
        self.assertEqual(previous, self.version)
        self.info.update(CFBundleShortVersionString=new, CFBundleVersion=str(int(self.info["CFBundleVersion"]) + 1))
        self.assertEqual(info, self.info)
        self.assertEqual(plistlib.loads(self.plist.read_bytes()), info)
        self.assertGreater(r.version_tuple("1.10.0"), r.version_tuple("1.9.0"))

    def test_invalid_version_does_not_write(self):
        for bad in (self.version, "0.0.0", "1.02.3", "v1.2.3", "1.2", "2.0.0-beta"):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                r.update_info(self.plist, bad)
            self.assertEqual(self.plist.read_bytes(), self.original)

    def test_installation_is_version_scoped_and_repeatable(self):
        old = f"前言\n{r.START}\n旧说明\n{r.END}\n许可"
        block = r.installation("2.3.4", self.rule, "-", False)
        generated = r.replace_installation(old, block)
        self.assertEqual(generated, f"前言\n{r.START}\n{block}\n{r.END}\n许可")
        self.assertEqual(r.replace_installation(generated, block), generated)
        self.assertIn(r.download_url("2.3.4"), block)
        self.assertIn("下载星期五 2.3.4", block)
        self.assertNotIn("林夕", block)
        command, = [line for line in block.splitlines() if "com.apple.quarantine" in line]
        self.assertIn('app="/Applications/星期五.app"', command)
        self.assertNotIn("WindowPeek.app", command)
        self.assertIn(self.rule, command)
        self.assertLess(command.index("/usr/bin/codesign"), command.index("&& /usr/bin/xattr"))
        self.assertNotIn("sudo", command)
        signed = r.installation("2.3.5", self.rule, "Developer ID Application", True)
        self.assertNotIn("quarantine", signed)
        self.assertNotIn("无法验证", signed)
        self.assertNotIn("2.3.4", r.replace_installation(generated, signed))
        local = r.installation("2.3.5", self.rule, self.pin, False, local_signing=True)
        self.assertIn("固定的自签名证书", local)
        self.assertIn("重新授权", local)
        self.assertIn(self.rule, local)

    def test_release_label_preserves_the_legacy_updater_url(self):
        self.assertEqual(r.package_name("2.3.1"), "星期五-2.3.1.dmg")
        self.assertEqual(r.download_url("2.3.1"), r.URL + "/releases/download/v2.3.1/WindowPeek-2.3.1.dmg")
        dmg = self.directory / r.update_filename("2.3.1")
        dmg.write_bytes(b"abc")
        asset = {"name": dmg.name, "label": "星期五-2.3.1.dmg", "state": "uploaded", "size": 3}
        release = {"id": 1, "tag_name": "v2.3.1", "draft": False, "prerelease": False,
                   "body": "notes", "assets": [asset]}
        client = r.GitHub.__new__(r.GitHub)
        args = (release, 1, "v2.3.1", "notes", {dmg.name: dmg}, False)
        client.check_release(*args)
        asset["label"] = dmg.name
        with self.assertRaisesRegex(ValueError, "显示名称"):
            client.check_release(*args)

    def test_release_requires_pinned_identity_and_rejects_downgrade(self):
        path = self.directory / r.SIGNING_IDENTITY
        path.parent.mkdir()
        with self.assertRaises(ValueError):
            r.configure_signing(self.directory, {}, False)
        for bad in ("", "-", self.pin.lower(), self.pin[:-1], self.pin + "\n" + self.pin):
            path.write_text(bad)
            with self.assertRaises(ValueError):
                r.configure_signing(self.directory, {}, False)
        path.write_text(self.pin + "\n")
        for env in ({"CODE_SIGN_IDENTITY": "-"}, {"CODE_SIGN_IDENTITY": "B" * 40},
                    {"WINDOWPEEK_LOCAL_SIGNING": "1", "NOTARY_PROFILE": "profile"}):
            with self.assertRaises(ValueError):
                r.configure_signing(self.directory, env, False)
        local = {}
        self.assertEqual(r.configure_signing(self.directory, local, False), self.pin)
        self.assertEqual(local, {"CODE_SIGN_IDENTITY": self.pin, "SIGN_UPDATES": "1",
                                 "WINDOWPEEK_LOCAL_SIGNING": "1"})
        dev = {"NOTARY_PROFILE": "profile"}
        self.assertEqual(r.configure_signing(self.directory, dev, False), self.pin)
        self.assertEqual(dev["WINDOWPEEK_LOCAL_SIGNING"], "0")
        self.assertIsNone(r.configure_signing(self.directory, dev, True))
        self.assertEqual(dev, {"NOTARY_PROFILE": "", "CODE_SIGN_IDENTITY": "-",
                               "SIGN_UPDATES": "0", "WINDOWPEEK_LOCAL_SIGNING": "0"})

    def test_verify_mounted_app_requires_both_architectures_and_pinned_certificate(self):
        mount = self.directory / "mounted"
        app = mount / "星期五.app"
        (app / "Contents").mkdir(parents=True)
        (app / "Contents/Info.plist").write_bytes(self.original)
        required = f'identifier "{self.info["CFBundleIdentifier"]}" and certificate leaf = H"{self.pin.lower()}"'
        arm, intel = [f"CDHash={value * 40}\ndesignated => {required}" for value in ("a", "b")]
        for local in (True, False):
            with patch.object(r, "output", side_effect=["arm64 x86_64", arm, intel]), patch.object(r, "run") as run:
                rule = r.inspect_dmg("test.dmg", self.info, mount, self.pin, local)
                self.assertIn("(" + self.rule + ") and " + required, rule)
                self.assertEqual("anchor apple generic" in rule, not local)
                run.assert_any_call("/usr/bin/codesign", "--verify", "--deep", "--strict",
                                    "--all-architectures", "-R=" + rule, app)
                run.assert_called_with("hdiutil", "detach", mount)
        for bad in (intel.splitlines()[0], intel + ' and cdhash H"' + 'b' * 40 + '"',
                    intel.replace(self.pin.lower(), "1" * 40), intel.replace("WindowPeek", "OtherApp")):
            with patch.object(r, "output", side_effect=["arm64 x86_64", arm, bad]), patch.object(r, "run") as run:
                with self.assertRaisesRegex(ValueError, "x86_64 指定要求"):
                    r.inspect_dmg("test.dmg", self.info, mount, self.pin)
                run.assert_called_with("hdiutil", "detach", mount)

    def test_legacy_or_duplicate_app_is_rejected(self):
        mount = self.directory / "mounted"
        (mount / "WindowPeek.app").mkdir(parents=True)
        with patch.object(r, "run") as run:
            for duplicate in (False, True):
                if duplicate:
                    (mount / "星期五.app").mkdir()
                with self.assertRaisesRegex(ValueError, "星期五.app"):
                    r.inspect_dmg("test.dmg", self.info, mount, self.pin)
                run.assert_called_with("hdiutil", "detach", mount)

    def test_incomplete_inputs_stop_document_generation(self):
        for hashes in (["a" * 40], ["a" * 40] * 2, ["invalid", "b" * 40]):
            with self.assertRaises(ValueError):
                r.requirement(hashes)
        for doc in ("", r.END + r.START, r.START + r.END + r.END):
            with self.assertRaises(ValueError):
                r.replace_installation(doc, "new")

    def test_signed_feed_must_point_to_this_package(self):
        package = self.directory / "test.dmg"
        package.write_bytes(b"123")
        feed = self.directory / "appcast.xml"
        link = r.download_url(self.version)
        s = r.SPARKLE[1:-1]
        doc = f"""<rss xmlns:s="{s}"><channel>
        <s:bundleIdentifier>{self.info['CFBundleIdentifier']}</s:bundleIdentifier><item>
        <s:version>{self.info['CFBundleVersion']}</s:version>
        <s:shortVersionString>{self.version}</s:shortVersionString>
        <s:minimumSystemVersion>{self.info['LSMinimumSystemVersion']}</s:minimumSystemVersion>
        <enclosure url="{link}" length="3" s:edSignature="test"/></item></channel></rss>"""
        feed.write_text(doc)
        r.check_feed(feed, self.info, package, link)
        for bad in (doc.replace(link, "other"), doc.replace('length="3"', 'length="9"'),
                    doc.replace("edSignature", "another"), doc.replace("<item>", "<item/><item>")):
            feed.write_text(bad)
            with self.assertRaises(ValueError):
                r.check_feed(feed, self.info, package, link)

    def test_mismatched_draft_cannot_pass(self):
        client = r.GitHub.__new__(r.GitHub)
        client.gh = "gh"
        dmg = self.directory / "test.dmg"
        dmg.write_bytes(b"original")
        draft = {"id": 1, "tag_name": "v2.0.0", "draft": True, "prerelease": False, "body": "notes",
                 "assets": [{"id": 10, "name": dmg.name, "size": 8, "state": "uploaded"}]}
        with patch.object(r.subprocess, "check_output", return_value=b"modified"), self.assertRaises(ValueError):
            client.check_release(draft, 1, "v2.0.0", "notes", {dmg.name: dmg}, True)

    def test_preflight_rejects_a_new_key_or_non_increasing_build(self):
        client = r.GitHub.__new__(r.GitHub)
        client.refs = lambda tag: {"refs/heads/main": "HEAD"}
        client.releases = lambda tag: []
        versions = {"releases/latest": {"tag_name": "v" + self.version},
                    f"contents/{r.PLIST}?ref=v{self.version}": {"content": r.base64.b64encode(self.original)},
                    f"contents/{r.SIGNING_IDENTITY}?ref=v{self.version}": {"content": r.base64.b64encode(self.pin.encode())}}
        client.api = versions.__getitem__
        new_info = dict(self.info, CFBundleVersion=str(int(self.info["CFBundleVersion"]) + 1))
        with patch.object(r, "run"):
            client.preflight("v9.0.0", self.version, "HEAD", new_info, self.pin)
            for bad in (self.info, dict(new_info, SUPublicEDKey="changed"), dict(new_info, SUFeedURL="other")):
                with self.assertRaises(ValueError):
                    client.preflight("v9.0.0", self.version, "HEAD", bad, self.pin)

    def test_only_legacy_113_can_migrate_without_a_previous_pin(self):
        client = r.GitHub.__new__(r.GitHub)
        client.refs = lambda tag: {"refs/heads/main": "HEAD"}
        client.releases = lambda tag: []
        new_info = dict(self.info, CFBundleVersion=str(int(self.info["CFBundleVersion"]) + 1))
        with patch.object(r, "run"):
            for previous in ("1.1.2", "1.1.3", "1.1.4"):
                old = plistlib.dumps(dict(self.info, CFBundleShortVersionString=previous))
                responses = {"releases/latest": {"tag_name": "v" + previous},
                             f"contents/{r.PLIST}?ref=v{previous}": {"content": r.base64.b64encode(old)}}
                client.api = responses.__getitem__
                args = ("v1.2.0", previous, "HEAD", new_info, self.pin)
                if previous == "1.1.3":
                    client.preflight(*args)
                elif previous == "1.1.2":
                    with self.assertRaises(ValueError):
                        client.preflight(*args)
                else:
                    with self.assertRaises(KeyError):
                        client.preflight(*args)
                    responses[f"contents/{r.SIGNING_IDENTITY}?ref=v{previous}"] = {
                        "content": r.base64.b64encode((self.pin + "\n").encode())}
                    client.preflight(*args)
                    with self.assertRaisesRegex(ValueError, "签名证书"):
                        client.preflight(*args[:-1], "B" * 40)

    def test_download_retry_preserves_raw_bytes(self):
        error = r.subprocess.CalledProcessError(1, "gh")
        with patch.object(r.time, "sleep"), patch.object(r.subprocess, "check_output",
                                                       side_effect=[error, b"\x00\xff\n"]) as read:
            self.assertEqual(r.remote_read("gh", binary=True), b"\x00\xff\n")
            self.assertEqual(read.call_count, 2)


class MirrorTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.addCleanup(os.chdir, Path.cwd())
        os.chdir(tmp.name)
        # 全程仅允许本地文件协议，不访问登录信息、全局配置和远端仓库。
        env = patch.dict(os.environ, {
            "PATH": os.defpath, "HOME": tmp.name, "TMPDIR": tmp.name, "GIT_CONFIG_GLOBAL": os.devnull,
            "GIT_CONFIG_NOSYSTEM": "1", "GIT_ALLOW_PROTOCOL": "file", "GIT_TERMINAL_PROMPT": "0"
        }, clear=True)
        env.start()
        self.addCleanup(env.stop)
        r.run("git", "init", "--quiet", "-b", "main")
        r.run("git", "init", "--quiet", "--bare", "local.git")
        r.run("git", "remote", "add", "origin", str(Path("local.git").resolve()))
        self.client = r.GitHub.__new__(r.GitHub)
        self.client.git = ["git"]
        self.client.author = "Test"
        self.client.email = "test@example.invalid"

    def files(self, version, build):
        dmg = Path(f"WindowPeek-{version}.dmg")
        dmg.write_bytes(b"\x00\xff\r\n" + version.encode())
        feed = Path(f"{build}.xml")
        feed.write_bytes((f'<rss xmlns:s="{r.SPARKLE[1:-1]}"><channel><item>'
                          f'<s:version>{build}</s:version><s:shortVersionString>{version}</s:shortVersionString>'
                          f'<enclosure url="{r.download_url(version)}" length="{dmg.stat().st_size}" s:edSignature="test"/>'
                          '</item></channel></rss>\r\n').encode())
        return {"appcast.xml": feed, dmg.name: dmg}

    def test_mirror_retries_preserve_old_packages_and_signed_bytes(self):
        first = self.files("1.2.0", 4)
        old = self.client.publish_mirror(first)
        self.assertEqual(self.client.publish_mirror(first), old)
        second = self.files("1.3.0", 5)
        tip = self.client.publish_mirror(second)
        self.assertEqual(r.output("git", "rev-parse", tip + "^"), old)
        for name, file in {**first, **second}.items():
            data = r.subprocess.check_output(["git", "-C", "local.git", "show", "updates:" + name])
            self.assertEqual(data, file.read_bytes())
        self.assertEqual(r.output("git", "branch", "--show-current"), "main")
        second["WindowPeek-1.3.0.dmg"].write_bytes(b"changed")
        for bad in (second, self.files("1.1.0", 3), self.files("1.4.0", 5)):
            with self.assertRaises(ValueError):
                self.client.publish_mirror(bad)
        self.assertEqual(self.client.mirror_head(), tip)

    def test_mirror_does_not_take_over_an_existing_branch(self):
        r.run("git", "-c", "user.name=Test", "-c", "user.email=test@example.invalid",
              "commit", "--quiet", "--allow-empty", "-m", "Unrelated commit")
        r.run("git", "push", "--quiet", "origin", "HEAD:" + r.MIRROR_REF)
        with self.assertRaisesRegex(ValueError, "不是本项目"):
            self.client.publish_mirror(self.files("1.2.0", 4))
        self.assertEqual(self.client.mirror_head(), r.output("git", "rev-parse", "HEAD"))
