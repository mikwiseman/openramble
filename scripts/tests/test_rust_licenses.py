"""Which papers of a library go into the app."""
import importlib.util
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("rust_licenses", ROOT / "scripts/rust-licenses.py")
rust_licenses = importlib.util.module_from_spec(spec)
spec.loader.exec_module(rust_licenses)


class Papers(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name)

    def library(self, name, license, **papers):
        (self.folder / name).mkdir()
        for paper, text in papers.items():
            (self.folder / name / paper.replace("_", "-")).write_text(text)
        return {"name": name, "version": "1.0.0", "license": license, "repository": None,
                "manifest_path": str(self.folder / name / "Cargo.toml")}

    def test_of_two_licences_the_mit_one(self):
        one = self.library("one", "MIT OR Apache-2.0", LICENSE_MIT="By A", LICENSE_APACHE="Apache", LICENSE_UNICODE="By Unicode")
        self.assertEqual(rust_licenses.text_of(self.folder / "one", one["license"]), "By A\n\nBy Unicode")

    def test_the_same_text_stands_once(self):
        text = rust_licenses.file_for([self.library("one", "MIT", LICENSE="By A"), self.library("two", "MIT", LICENSE="By A\n"),
                                       self.library("three", "BSD-3-Clause", LICENSE="By B")])
        self.assertEqual(text.count("By A"), 1)
        self.assertIn("one 1.0.0 (MIT)  https://crates.io/crates/one\ntwo 1.0.0 (MIT)", text)
        self.assertIn("By B", text)

    def test_no_library_goes_without(self):
        self.library("one", "Zlib")
        with self.assertRaisesRegex(SystemExit, "No licence in one"):
            rust_licenses.text_of(self.folder / "one", "Zlib")
        self.library("uniffi", "MPL-2.0")
        self.assertIn("Mozilla Public License", rust_licenses.text_of(self.folder / "uniffi", "MPL-2.0"))


if __name__ == "__main__":
    unittest.main()
