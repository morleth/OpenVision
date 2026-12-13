"""Offline integration checks for private IPA preparation, using synthetic credentials."""

import contextlib
import io
from pathlib import Path
import plistlib
import stat
import tempfile
import unittest
import zipfile

from prepare_ipa import prepare, read_config


class PrepareIPATests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.source = self.root / "original.ipa"
        self.output = self.root / "private.ipa"
        self.config = {
            "DEVELOPMENT_TEAM": "AB123CD456",
            "PRODUCT_BUNDLE_IDENTIFIER": "com.example.personalvision",
            "META_APP_ID": "1234567890",
            "CLIENT_TOKEN": "AR|1234567890|SYNTHETIC_TEST_TOKEN",
            "APP_LINK_URL_SCHEME": "openvision",
        }
        self.config_path = self.root / "Config.xcconfig"
        self.config_path.write_text("\n".join(f"{k} = {v}" for k, v in self.config.items()))
        self.info_name = "Payload/OpenVision.app/Info.plist"

    def make_ipa(self, platform="iPhoneOS", extra=None):
        with zipfile.ZipFile(self.source, "w") as archive:
            archive.writestr(self.info_name, plistlib.dumps({
                "CFBundleExecutable": "OpenVision",
                "CFBundleIdentifier": "com.yourcompany.openvision",
                "CFBundleSupportedPlatforms": [platform],
                "MWDAT": {"ExistingFlag": True, "MetaAppID": "PLACEHOLDER",
                          "ClientToken": "PLACEHOLDER", "TeamID": "PLACEHOLDER"},
            }, fmt=plistlib.FMT_BINARY))
            executable = zipfile.ZipInfo("Payload/OpenVision.app/OpenVision")
            executable.create_system = 3
            executable.external_attr = (stat.S_IFREG | 0o755) << 16
            archive.writestr(executable, b"SYNTHETIC_BINARY")
            archive.writestr("Payload/OpenVision.app/model.bundle/weights.bin", b"model-resource")
            if extra:
                archive.writestr(extra, b"test")

    def test_patch_preserves_resources_permissions_and_input_without_logging_token(self):
        self.make_ipa()
        original_bytes = self.source.read_bytes()
        stdout = io.StringIO()
        with contextlib.redirect_stdout(stdout):
            digest = prepare(self.source, self.output, read_config(self.config_path))
        self.assertEqual(stdout.getvalue(), "")
        self.assertEqual(len(digest), 64)
        self.assertEqual(self.source.read_bytes(), original_bytes)
        with zipfile.ZipFile(self.source) as original, zipfile.ZipFile(self.output) as output:
            info = plistlib.loads(output.read(self.info_name))
            self.assertEqual(info["MWDAT"]["ClientToken"], self.config["CLIENT_TOKEN"])
            self.assertEqual(info["MWDAT"]["TeamID"], self.config["DEVELOPMENT_TEAM"])
            self.assertTrue(info["MWDAT"]["ExistingFlag"])
            self.assertEqual(info["CFBundleIdentifier"], self.config["PRODUCT_BUNDLE_IDENTIFIER"])
            self.assertEqual(info["CFBundleURLTypes"][0]["CFBundleURLSchemes"], ["openvision"])
            self.assertEqual(original.namelist(), output.namelist())
            for name in original.namelist():
                if name != self.info_name:
                    self.assertEqual(original.read(name), output.read(name))
                self.assertEqual(original.getinfo(name).external_attr, output.getinfo(name).external_attr)

    def test_rejects_template_config(self):
        self.config_path.write_text("DEVELOPMENT_TEAM = YOUR_TEAM_ID")
        with self.assertRaises(ValueError):
            read_config(self.config_path)

    def test_rejects_mismatched_app_token(self):
        self.config_path.write_text(self.config_path.read_text().replace("AR|1234567890|", "AR|999|"))
        with self.assertRaises(ValueError):
            read_config(self.config_path)

    def test_rejects_simulator(self):
        self.make_ipa(platform="iPhoneSimulator")
        with self.assertRaises(ValueError):
            prepare(self.source, self.output, self.config)
        self.assertFalse(self.output.exists())

    def test_rejects_signed_or_provisioned_archive(self):
        for entry in ["Payload/OpenVision.app/_CodeSignature/CodeResources", "Payload/OpenVision.app/embedded.mobileprovision"]:
            with self.subTest(entry=entry):
                self.make_ipa(extra=entry)
                with self.assertRaises(ValueError):
                    prepare(self.source, self.output, self.config)

    def test_rejects_unsafe_path(self):
        self.make_ipa(extra="../../outside")
        with self.assertRaises(ValueError):
            prepare(self.source, self.output, self.config)

    def test_preserves_vendor_framework_signatures_in_unsigned_app(self):
        entry = "Payload/OpenVision.app/Frameworks/Vendor.framework/_CodeSignature/CodeResources"
        self.make_ipa(extra=entry)
        prepare(self.source, self.output, self.config)
        with zipfile.ZipFile(self.output) as output:
            self.assertEqual(output.read(entry), b"test")

    def test_developer_mode_removes_production_credentials_keeps_callback(self):
        self.make_ipa()
        prepare(self.source, self.output, self.config, developer_mode=True)
        with zipfile.ZipFile(self.output) as output:
            info = plistlib.loads(output.read(self.info_name))
            self.assertEqual(info["MWDAT"]["AppLinkURLScheme"], "openvision://")
            for key in ("MetaAppID", "ClientToken", "TeamID"):
                self.assertNotIn(key, info["MWDAT"])
            self.assertEqual(info["CFBundleURLTypes"][0]["CFBundleURLSchemes"], ["openvision"])

    def test_never_overwrites_existing_output(self):
        self.make_ipa()
        self.output.write_bytes(b"existing private build")
        with self.assertRaises(ValueError):
            prepare(self.source, self.output, self.config)
        self.assertEqual(self.output.read_bytes(), b"existing private build")

    def test_never_overwrites_input(self):
        self.make_ipa()
        with self.assertRaises(ValueError):
            prepare(self.source, self.source, self.config)


if __name__ == "__main__":
    unittest.main()
