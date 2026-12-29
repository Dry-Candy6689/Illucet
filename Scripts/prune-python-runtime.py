#!/usr/bin/env python3
"""Prune upstream test payloads and keep only requested startup bytecode."""
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys


def prune(root: Path) -> int:
    root = root.resolve(strict=True)
    count = 0
    for library in root.rglob("python3.*"):
        if not library.is_dir() or not library.resolve().is_relative_to(root):
            continue
        # The app installs verified extractor generations itself; pip is unused.
        # GUI-library test suites also carry upstream sample home paths/test keys.
        for relative in ("test", "ensurepip", "idlelib/idle_test", "tkinter/test", "ctypes/test", "sqlite3/test", "unittest/test"):
            test = library / relative
            if test.is_symlink():
                raise ValueError("unexpected linked standard-library test directory")
            if test.is_dir():
                shutil.rmtree(test)
                count += 1
    return count


def remove_compiled_copies(bundle: Path) -> int:
    """Clean only the installed standard library. Keep bytecode-only modules."""
    root = bundle.resolve(strict=True)
    library = root / "python/lib"
    if (root.suffix != ".app" or bundle.is_symlink() or not library.is_dir()
            or library.resolve(strict=True) != library):
        raise ValueError("expected an app-local standard library")
    count = 0
    for cache in library.rglob("__pycache__"):
        if cache.is_symlink() or not cache.is_dir() or not cache.resolve().is_relative_to(library):
            continue
        for compiled in cache.glob("*.cpython-*.pyc"):
            source = cache.parent / (compiled.name.split(".cpython-")[0] + ".py")
            if compiled.is_file() and not compiled.is_symlink() and source.is_file() and not source.is_symlink():
                compiled.unlink()
                count += 1
        if not any(cache.iterdir()):
            cache.rmdir()
    return count


# The startup profile is limited to the more expensive imports on a cold
# bridge launch. Don't include other extractors or compile downloaded updates.
def compile_startup(bundle: Path, expected: str) -> tuple[int, int]:
    import importlib.util
    import py_compile
    root = bundle.resolve(strict=True)
    if root.suffix != ".app" or bundle.is_symlink() or not root.is_dir():
        raise ValueError("expected a built application")
    if (sys.implementation.name != "cpython" or sys.pycache_prefix is not None or sys.flags.optimize or
            expected != ".".join(map(str, sys.version_info[:3]))):
        raise ValueError("use the matching, unoptimized CPython build interpreter")
    standard = root / "python/lib" / f"python{sys.version_info.major}.{sys.version_info.minor}"
    if not standard.is_dir() or standard.resolve() != standard:
        raise ValueError("expected the matching bundled standard library")
    profile = {
        standard: """enum re/_parser re/_compiler collections/__init__ functools platform typing ipaddress
            threading uuid annotationlib dataclasses _py_warnings urllib/parse shutil random tempfile dis
            inspect pathlib/__init__ locale optparse traceback email/message socket ssl http/client urllib/request
            calendar http/cookiejar subprocess zipfile/__init__ xml/etree/ElementTree html/entities logging/__init__
            asyncio/tasks asyncio/base_events asyncio/selector_events asyncio/unix_events""",
        root / "PythonPackages/yt_dlp": """__init__ utils/_utils cookies postprocessor/ffmpeg downloader/external
            extractor/common options YoutubeDL extractor/youtube/_base extractor/youtube/_video extractor/youtube/_tab""",
        root / "PythonApp": "illucet_ytdlp_extractor illucet_watch_channel",
    }
    size = count = 0
    for folder, names in profile.items():
        for module in names.split():
            source = folder / (module + ".py")
            if not source.is_file():
                continue
            output = Path(importlib.util.cache_from_source(str(source)))
            if source.resolve() != source or output.resolve() != output:
                raise ValueError("unexpected linked module or cache")
            py_compile.compile(str(source), str(output), dfile=source.relative_to(root).as_posix(),
                               doraise=True, invalidation_mode=py_compile.PycInvalidationMode.CHECKED_HASH)
            size += output.stat().st_size
            count += 1
    return count, size


def verify_startup(bundle: Path) -> None:
    """A missing setting or stale build must not silently undo launch preparation."""
    import importlib.util
    root = bundle.resolve(strict=True)
    for module in (f"python/lib/python{sys.version_info.major}.{sys.version_info.minor}/typing.py",
                   "PythonPackages/yt_dlp/YoutubeDL.py", "PythonApp/illucet_ytdlp_extractor.py"):
        source = root / module
        cache = Path(importlib.util.cache_from_source(str(source)))
        if source.resolve() != source or cache.resolve() != cache:
            raise ValueError("linked startup source or cache")
        header = importlib.util.MAGIC_NUMBER + (3).to_bytes(4, "little") + importlib.util.source_hash(source.read_bytes())
        if not cache.is_file() or cache.stat().st_size <= len(header) or not cache.read_bytes().startswith(header):
            raise ValueError(f"missing or stale startup cache for {module}")


if __name__ == "__main__":
    if sys.argv[1] == "--app":
        print(f"Removed {remove_compiled_copies(Path(sys.argv[2]))} redundant Python caches.")
        compiler = os.environ.get("ILLUCET_STARTUP_PYTHON")
        if compiler:
            if not Path(compiler).is_absolute():
                raise ValueError("supply an absolute path to the build interpreter")
            subprocess.run([compiler, "-ISB", __file__, "--startup", sys.argv[2]], check=True)
    elif sys.argv[1] == "--verify-startup":
        verify_startup(Path(sys.argv[2]))
    elif sys.argv[1] == "--startup":
        config = Path(__file__).resolve().parents[1] / "Config/Dependencies.sh"
        version = re.search(r'^CPYTHON_VERSION="([0-9.]+)"$', config.read_text(), re.MULTILINE)
        if not version:
            raise ValueError("missing pinned Python version")
        count, size = compile_startup(Path(sys.argv[2]), version[1])
        print(f"Prepared {count} verified-source startup modules ({size} bytes).")
    else:
        print(f"Removed {prune(Path(sys.argv[1]))} upstream standard-library test directories.")
