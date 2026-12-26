"""Check calendar versions without touching release state."""
import importlib.util
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[3]
spec = importlib.util.spec_from_file_location("release_version", ROOT / "scripts/release_version.py")
version = importlib.util.module_from_spec(spec)
spec.loader.exec_module(version)


class ReleaseVersionTest(unittest.TestCase):
    def test_checked_in_versions_agree(self):
        for path, expected in version.version_files(version.release_version()).items():
            with self.subTest(path=path):
                self.assertEqual(expected, path.read_text())

    def test_all_channels_follow_the_release_day(self):
        for channel in ["local", "desktop-daily", "web-daily", "android-daily", "ios-daily", "mcp-linux"]:
            self.assertEqual(version.release_version(f"{channel}-20280109.12-a123456789bc"), "20280109.12")
        self.assertEqual(version.release_version("mcp-linux-20280229.2"), "20280229.2")
        self.assertEqual(version.native_version("20280109.12"), "2028.109.12")
        self.assertEqual(version.native_version("20281231.2"), "2028.1231.2")
        self.assertEqual(version.release_version("desktop-v1.2.3"), version.release_version())

    def test_invalid_dates_and_counters(self):
        for stamp in ["20270229.1", "20261301.1", "20261201.0", "20261201.01", "20261201.10000", "1.0.5"]:
            with self.subTest(stamp=stamp), self.assertRaises(ValueError):
                version.native_version(stamp)


if __name__ == "__main__":
    unittest.main()
