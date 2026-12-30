import importlib.util
import hashlib
import io
import unittest
import zipfile
import tempfile
from unittest.mock import patch
from pathlib import Path

spec = importlib.util.spec_from_file_location("public_package", Path(__file__).resolve().parents[1] / "verify-public-package.py")
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


class PublicPackageTests(unittest.TestCase):
    def test_directory_scan_preserves_nested_payload_paths(self):
        with tempfile.TemporaryDirectory() as directory:
            bundle = Path(directory) / "Example.app"
            package = bundle / "PythonPackages" / "example.py"
            package.parent.mkdir(parents=True)
            package.write_text("value = 42")
            with patch("sys.argv", ["verify-public-package", str(bundle)]), patch.object(module, "inspect_payload", wraps=module.inspect_payload) as inspect:
                self.assertEqual(module.main(), 0)
                self.assertEqual(inspect.call_args.args[0], "Example.app/PythonPackages/example.py")

    def test_linker_paths_are_rejected_in_both_app_executables(self):
        output = io.BytesIO()
        with zipfile.ZipFile(output, "w") as archive:
            for name in ("Illucet", "PlugIns/IllucetLiveActivity.appex/IllucetLiveActivity"):
                archive.writestr("Payload/Illucet.app/" + name, b"\x00/tmp/X/Intermediates.noindex/X.swiftmodule\x00")
        issues = module.inspect_payload("release.ipa", output.getvalue(), [])
        self.assertEqual(len(issues), 2)
        self.assertTrue(all(issue.endswith("local linker paths in release executable") for issue in issues))

    def test_public_application_excludes_internal_settings_and_storage(self):
        for marker in (b"watch.playbackLog.v1", "Playback log".encode("utf-16-le"), b"watch.settings.playbackLog"):
            data = io.BytesIO()
            with zipfile.ZipFile(data, "w") as archive:
                archive.writestr("Payload/Illucet.app/Illucet", marker)
            issues = module.inspect_payload("release.ipa", data.getvalue(), [])
            self.assertEqual(issues, ["release.ipa!Payload/Illucet.app/Illucet: internal feature in release executable"])
            self.assertEqual(module.inspect_payload("debug.swift", marker, []), [])

    def test_public_youtubekit_code_is_allowed_but_saved_sessions_are_not(self):
        label = "Payload/Illucet.app/Illucet"
        self.assertEqual(module.inspect_payload(label, b"YouTubeKit watch.youtubeHomeSignIn", []), [])
        archive = io.BytesIO()
        with zipfile.ZipFile(archive, "w") as zip_file:
            zip_file.writestr("Payload/Illucet.app/Library/Cookies/Cookies.binarycookies", b"")
            zip_file.writestr("Payload/Illucet.app/profile.json", b'{"refreshToken":"' + b"x" * 45 + b'"}')
            zip_file.writestr("Payload/Illucet.app/auth.txt", b"Cookie: SAPISID=" + b"x" * 45)
        issues = module.inspect_payload("release.ipa", archive.getvalue(), [])
        self.assertEqual(len(issues), 3)
        self.assertTrue(all("account data" in issue and "xxxx" not in issue for issue in issues))

    def test_simulated_entitlements_do_not_disclose_a_team(self):
        prefix = b"<key>application-identifier</key>\n\t<string>"
        suffix = b".com.local.illucet.activity</string>"
        self.assertEqual(module.inspect_payload("binary", prefix + b"0000000000" + suffix, []), [])
        sample = prefix + b"EXAMPLE123" + suffix
        self.assertEqual(module.inspect_payload("binary", sample, []), ["binary: developer App ID prefix"])

    def test_reports_categories_without_echoing_values(self):
        secret = "ghp_" + "a" * 36
        results = module.inspect_payload("payload.bin", secret.encode(), [])
        self.assertEqual(results, ["payload.bin: access token"])
        self.assertNotIn(secret, str(results))

    def test_scans_nested_archives_and_signing_profiles(self):
        inner = io.BytesIO()
        with zipfile.ZipFile(inner, "w") as archive:
            archive.writestr("Payload/App.app/embedded.mobileprovision", b"profile")
            archive.writestr("Payload/App.app/binary", ("/" + "Users/" + "someone/private/").encode())
        results = module.inspect_payload("release.ipa", inner.getvalue(), [])
        self.assertTrue(any("personal signing material" in result for result in results))
        self.assertTrue(any("personal home path" in result for result in results))

    def test_private_denylist_covers_binary_encodings_and_filenames(self):
        for encoding in ("utf-8", "utf-16-le", "utf-16-be"):
            with self.subTest(encoding=encoding):
                results = module.inspect_payload("binary", "FormerProduct".encode(encoding), ["formerproduct"])
                self.assertTrue(any("denylist match" in result for result in results))
        self.assertTrue(module.inspect_payload("FormerProduct.png", b"image", ["FormerProduct"]))

    def test_public_notices_and_synthetic_addresses_are_allowed(self):
        self.assertEqual(module.inspect_payload("LICENSE", b"Copyright contributors. Contact maintainer@example.invalid", []), [])

    def test_upstream_exception_requires_exact_bytes_and_rule(self):
        upstream = ("AIza" + "a" * 35).encode()
        allowlist = {"PythonPackages/upstream.py": {"sha256": hashlib.sha256(upstream).hexdigest(), "rules": ["access token"]}}
        label = "release.ipa!Payload/App.app/PythonPackages/upstream.py"
        self.assertEqual(module.inspect_payload(label, upstream, [], allowlist), [])
        self.assertTrue(module.inspect_payload(label, upstream + b"changed", [], allowlist))
        self.assertTrue(module.inspect_payload(label, upstream, ["upstream.py"], allowlist))

    def test_webpage_paths_are_not_personal_home_directories(self):
        self.assertEqual(module.inspect_payload("source.py", b"https://example.invalid/home/person/video", []), [])

    def test_incompatible_runtime_is_rejected_inside_archive(self):
        data = io.BytesIO()
        with zipfile.ZipFile(data, "w") as archive:
            archive.writestr("Payload/App.app/python.zip/packages/gallery_dl-1.dist-info/METADATA",
                             "Name: gallery_dl\nVersion: 1\nLicense: GPL-2.0-only\n")
        issues = module.inspect_payload("release.ipa", data.getvalue(), [])
        self.assertTrue(any("incompatible" in item for item in issues))
        self.assertEqual(module.inspect_payload("upstream/COPYING.GPLv2", b"GNU General Public License Version 2", []), [])


if __name__ == "__main__":
    unittest.main()
