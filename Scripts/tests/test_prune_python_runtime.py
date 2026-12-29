import importlib.util
import marshal
import runpy
import sys
import tempfile
import unittest
from pathlib import Path

runtime = runpy.run_path(str(Path(__file__).resolve().parents[1] / "prune-python-runtime.py"))
clean = runtime["remove_compiled_copies"]
compile_startup = runtime["compile_startup"]


class StandardLibraryTests(unittest.TestCase):
    def test_release_requires_matching_startup_modules_in_each_root(self):
        verify = runtime["verify_startup"]
        with tempfile.TemporaryDirectory() as folder:
            app = Path(folder) / "Test.app"
            for module in (f"python/lib/python{sys.version_info.major}.{sys.version_info.minor}/typing.py",
                           "PythonPackages/yt_dlp/YoutubeDL.py", "PythonApp/illucet_ytdlp_extractor.py"):
                source = app / module
                source.parent.mkdir(parents=True)
                source.write_text("value = 1")
            with self.assertRaisesRegex(ValueError, "missing or stale"):
                verify(app)
            compile_startup(app, ".".join(map(str, sys.version_info[:3])))
            verify(app)
            source.write_text("value = 2")
            with self.assertRaisesRegex(ValueError, "illucet_ytdlp_extractor"):
                verify(app)

    def test_startup_caches_are_hash_checked_local_and_optional(self):
        with tempfile.TemporaryDirectory() as folder:
            app = Path(folder) / "Test.app"
            library = app / f"python/lib/python{sys.version_info.major}.{sys.version_info.minor}"
            library.mkdir(parents=True)
            module = library / "enum.py"
            module.write_text("sample = 3\n")
            unrelated = library / "other.py"
            unrelated.touch()
            compiled = Path(importlib.util.cache_from_source(str(module)))
            version = ".".join(map(str, sys.version_info[:3]))
            with self.assertRaises(ValueError):
                compile_startup(app, "0.0.0")
            self.assertFalse(compiled.exists())
            count, size = compile_startup(app, version)
            data = compiled.read_bytes()
            self.assertEqual((count, size), (1, len(data)))
            self.assertEqual(data[:4], importlib.util.MAGIC_NUMBER)
            self.assertEqual(int.from_bytes(data[4:8], "little"), 3)
            self.assertEqual(data[8:16], importlib.util.source_hash(module.read_bytes()))
            self.assertEqual(marshal.loads(data[16:]).co_filename, module.relative_to(app).as_posix())
            self.assertNotIn(str(app.resolve()).encode(), data)
            self.assertFalse(Path(importlib.util.cache_from_source(str(unrelated))).exists())
            self.assertEqual(clean(app), 1)
            self.assertFalse(compiled.exists())
            self.assertTrue(module.is_file())
            external = Path(folder) / "external"
            external.mkdir()
            compiled.parent.symlink_to(external, target_is_directory=True)
            with self.assertRaises(ValueError):
                compile_startup(app, version)
            self.assertFalse(list(external.iterdir()))

    def test_only_installed_redundant_caches(self):
        with tempfile.TemporaryDirectory() as folder:
            app = Path(folder) / "Test.app"
            lib = app / "python/lib/python3.15"
            cache = lib / "__pycache__"
            cache.mkdir(parents=True)
            (lib / "sample.py").touch()
            (lib / "only.pyc").touch()
            (cache / "only.cpython-315.pyc").touch()
            for mode in ("", ".opt-1", ".opt-2"):
                (cache / f"sample.cpython-315{mode}.pyc").touch()
            self.assertEqual(clean(app), 3)
            self.assertEqual(clean(app), 0)
            self.assertTrue((lib / "sample.py").exists())
            self.assertTrue((lib / "only.pyc").exists())
            self.assertTrue((cache / "only.cpython-315.pyc").exists())
            with self.assertRaises(ValueError):
                clean(lib)


    def test_ignore_links_and_reject_redirected_standard_library(self):
        with tempfile.TemporaryDirectory() as folder:
            app = Path(folder) / "Test.app"
            library = app / "python/lib"
            outside = Path(folder) / "external"
            outside.mkdir()
            library.mkdir(parents=True)
            untouched = outside / "sample.cpython-315.pyc"
            untouched.touch()
            (library / "sample.py").touch()
            (library / "__pycache__").symlink_to(outside, target_is_directory=True)
            self.assertEqual(clean(app), 0)
            library.rename(app / "other")
            library.symlink_to(app / "other", target_is_directory=True)
            with self.assertRaises(ValueError):
                clean(app)
            self.assertTrue(untouched.exists())


if __name__ == "__main__":
    unittest.main()
