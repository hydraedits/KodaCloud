import copy
import hashlib
import importlib.util
import plistlib
import unittest
import zipfile
from io import BytesIO
from pathlib import Path

spec = importlib.util.spec_from_file_location("source", Path(__file__).with_name("altstore-source.py"))
source = importlib.util.module_from_spec(spec)
spec.loader.exec_module(source)


def fixture(build="6", version="0.4.1", **overrides):
    info = {
        "CFBundleIdentifier": "ivors.Koda",
        "CFBundleShortVersionString": version,
        "CFBundleVersion": build,
        "CFBundleSupportedPlatforms": ["iPhoneOS"],
        "MinimumOSVersion": "26.0",
        "NSMicrophoneUsageDescription": "Fixture microphone permission.",
    }
    info.update(overrides)
    data = BytesIO()
    with zipfile.ZipFile(data, "w") as archive:
        archive.writestr("Payload/Koda.app/Info.plist", plistlib.dumps(info, fmt=plistlib.FMT_BINARY))
    data = data.getvalue()
    asset = {
        "name": "Koda.ipa", "size": len(data),
        "browser_download_url": source.ASSET_PREFIX + f"test-{version}-{build}/Koda.ipa",
        "digest": "sha256:" + hashlib.sha256(data).hexdigest(),
    }
    release = {
        "tag_name": f"test-{version}-{build}", "name": "Test", "body": "Notes",
        "published_at": "2026-12-08T12:00:00Z", "draft": False,
        "prerelease": True, "assets": [asset],
    }
    return release, data


class SourceTests(unittest.TestCase):
    def test_metadata_comes_from_binary_plist(self):
        release, data = fixture()
        app = source.generate([release], lambda _: data)["apps"][0]
        self.assertEqual(app["name"], "KodaCloud")
        self.assertEqual(app["bundleIdentifier"], "ivors.Koda")
        self.assertEqual(app["versions"][0]["buildVersion"], "6")
        self.assertEqual(app["versions"][0]["version"], "0.4.1")
        self.assertEqual(app["versions"][0]["size"], len(data))
        self.assertEqual(app["appPermissions"]["privacy"], {"NSMicrophoneUsageDescription": "Fixture microphone permission."})
        self.assertIn("com.apple.security.application-groups", app["appPermissions"]["entitlements"])

    def test_drafts_and_non_iphone_releases_are_not_downloaded(self):
        release, _ = fixture()
        release["draft"] = True
        other = copy.deepcopy(release)
        other.update(draft=False, assets=[])
        def unexpected(_):
            self.fail("Draft/non-iPhone asset was downloaded")
        self.assertEqual(source.generate([release, other], unexpected)["apps"], [])

    def test_numeric_order_not_publication_time_and_paginated_input(self):
        old, old_data = fixture("6")
        new, new_data = fixture("10")
        old["published_at"] = "2027-01-01T00:00:00Z"
        files = {old["assets"][0]["browser_download_url"]: old_data, new["assets"][0]["browser_download_url"]: new_data}
        versions = source.generate([[old], [new]], files.__getitem__)["apps"][0]["versions"]
        self.assertEqual([v["buildVersion"] for v in versions], ["10", "6"])

    def test_rejects_wrong_bundle_and_simulator(self):
        for fields in ({"CFBundleIdentifier": "someone.Else"}, {"CFBundleSupportedPlatforms": ["iPhoneSimulator"]}):
            with self.subTest(fields=fields):
                release, data = fixture(**fields)
                with self.assertRaises(ValueError):
                    source.generate([release], lambda _: data)

    def test_rejects_size_and_checksum_mismatch(self):
        for field, value in (("size", 1), ("digest", "sha256:bad")):
            with self.subTest(field=field):
                release, data = fixture()
                release["assets"][0][field] = value
                with self.assertRaises(ValueError):
                    source.generate([release], lambda _: data)

    def test_rejects_external_asset_before_downloading(self):
        release, _ = fixture()
        release["assets"][0]["browser_download_url"] = "https://example.com/Koda.ipa"
        with self.assertRaises(ValueError):
            source.generate([release], lambda _: self.fail("Unexpected network access"))

    def test_rejects_duplicate_version_build(self):
        release, data = fixture()
        with self.assertRaises(ValueError):
            source.generate([release, release], lambda _: data)

    def test_version_and_build_must_be_numeric(self):
        release, data = fixture(build="dev")
        with self.assertRaises(ValueError):
            source.generate([release], lambda _: data)


if __name__ == "__main__":
    unittest.main()
