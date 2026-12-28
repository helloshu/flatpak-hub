#!/usr/bin/env python3
"""Unit tests for flatpak-hub scripts/update_pin.py URL and input validation."""

from __future__ import annotations

import importlib.util
import json
from pathlib import Path
import sys
import tempfile
import unittest

REPO_ROOT = Path(__file__).resolve().parents[1]
SCRIPT_PATH = REPO_ROOT / "scripts/update_pin.py"

spec = importlib.util.spec_from_file_location("update_pin", SCRIPT_PATH)
assert spec and spec.loader
mod = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = mod
spec.loader.exec_module(mod)

SAMPLE_SHA256 = "a" * 64


class UpdatePinValidationTests(unittest.TestCase):
    def _sample_meta(self) -> dict:
        return {
            "id": "io.github.anywhere_labs.DshNext",
            "name": "DSH NEXT",
            "source_repo": "helloshu/auto-builds",
            "tag_prefix": "dsh-desktop-v",
            "asset_regex": r"^DSH-NEXT-.*-amd64\.deb$",
            "pin": {},
        }

    def test_validate_pin_url_accepts_registered_github_release_asset(self) -> None:
        meta = self._sample_meta()
        good = (
            "https://github.com/helloshu/auto-builds/releases/download/"
            "dsh-desktop-v2.0.25-next/DSH-NEXT-2.0.25-next-amd64.deb"
        )
        self.assertEqual(mod.validate_pin_url(meta, good), good)

    def test_validate_pin_url_rejects_untrusted_hosts_repos_tags_and_traversal(self) -> None:
        meta = self._sample_meta()
        bad_urls = [
            "http://github.com/helloshu/auto-builds/releases/download/dsh-desktop-v2.0.25/DSH-NEXT-2.0.25-amd64.deb",
            "https://evil.example/helloshu/auto-builds/releases/download/dsh-desktop-v2.0.25/DSH-NEXT-2.0.25-amd64.deb",
            "https://github.com/attacker/auto-builds/releases/download/dsh-desktop-v2.0.25/DSH-NEXT-2.0.25-amd64.deb",
            "https://user@github.com/helloshu/auto-builds/releases/download/dsh-desktop-v2.0.25/DSH-NEXT-2.0.25-amd64.deb",
            "https://github.com/helloshu/auto-builds/releases/download/wrong-v2.0.25/DSH-NEXT-2.0.25-amd64.deb",
            "https://github.com/helloshu/auto-builds/releases/download/dsh-desktop-v2.0.25/evil.deb",
            "https://github.com/helloshu/auto-builds/releases/download/dsh-desktop-v2.0.25/..%2FDSH-NEXT-2.0.25-amd64.deb",
            "https://github.com/helloshu/auto-builds/releases/download/dsh-desktop-v2.0.25/DSH-NEXT-2.0.25-amd64.deb?x=1",
            "https://github.com/helloshu/auto-builds/releases/download/dsh-desktop-v2.0.25/DSH-NEXT-2.0.25-amd64.deb\n        size: 1",
        ]
        for bad in bad_urls:
            with self.subTest(url=bad):
                with self.assertRaises(SystemExit):
                    mod.validate_pin_url(meta, bad)

    def test_apply_pin_to_files_validates_version_and_date_and_updates_manifest(self) -> None:
        meta = self._sample_meta()
        good_url = (
            "https://github.com/helloshu/auto-builds/releases/download/"
            "dsh-desktop-v2.0.25-next/DSH-NEXT-2.0.25-next-amd64.deb"
        )
        with tempfile.TemporaryDirectory() as td:
            app_dir = Path(td)
            (app_dir / "app.json").write_text(json.dumps(meta), encoding="utf-8")
            (app_dir / f"{meta['id']}.yml").write_text(
                "    sources:\n      # BEGIN MANAGED EXTRA-DATA\n      # END MANAGED EXTRA-DATA\n",
                encoding="utf-8",
            )
            (app_dir / f"{meta['id']}.metainfo.xml").write_text(
                "<component><releases>\n</releases></component>\n",
                encoding="utf-8",
            )

            # Reject XML/YAML injection in version or date
            with self.assertRaises(SystemExit):
                mod.apply_pin_to_files(app_dir, dict(meta), '2.0.25" /><x', "2026-12-28", good_url, SAMPLE_SHA256, 1024)
            with self.assertRaises(SystemExit):
                mod.apply_pin_to_files(app_dir, dict(meta), "2.0.25", "not-a-date", good_url, SAMPLE_SHA256, 1024)

            changed = mod.apply_pin_to_files(
                app_dir, meta, "2.0.25-next", "2026-12-28", good_url, SAMPLE_SHA256, 4096
            )
            self.assertTrue(changed)
            self.assertIn(good_url, (app_dir / f"{meta['id']}.yml").read_text(encoding="utf-8"))
            self.assertIn('version="2.0.25-next"', (app_dir / f"{meta['id']}.metainfo.xml").read_text(encoding="utf-8"))


if __name__ == "__main__":
    unittest.main()
