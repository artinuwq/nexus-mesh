#!/usr/bin/env python3
"""Build deterministic SHA-256 manifests for Nexus CC:Tweaked releases.

Writes two files:
  manifests/stable.json   - what the updater (nexus/updater/update.lua) may replace
  manifests/install.json  - everything bootstrap/install.lua puts on a fresh computer

Text files are hashed with CRLF normalised to LF, because the repository (and
raw.githubusercontent.com) serve LF. This keeps hashes correct when you run the
script from a Windows working copy that was checked out with CRLF.
"""
import argparse, hashlib, json
from pathlib import Path

EXCLUDED_PARTS = {".git", "__pycache__", "staging", "backup"}
# Never published by the updater manifest (updater protects its own recovery path).
EXCLUDED_FILES = {"startup.lua", "update.lua", "sha256.lua", "device.json", "update.json", "installed.json"}
TEXT_SUFFIXES = {".lua", ".json", ".md", ".txt", ".py", ".yml", ".yaml", ".toml"}

# --- install manifest layout -------------------------------------------------
INSTALL_ROOT_FILES = ["startup.lua"]
INSTALL_DIRS = ["nexus", "profiles", "applications"]
INSTALL_SKIP_DIRS = {"nexus/system"}                 # local identity / config / state
INSTALL_CONFIG = ["nexus/system/device.json", "nexus/system/update.json"]  # created only if missing
INSTALL_TESTS_DIR = "tests"                          # optional (--tests); top level only


def file_hash(path: Path) -> str:
    data = path.read_bytes()
    if path.suffix.lower() in TEXT_SUFFIXES:
        data = data.replace(b"\r\n", b"\n")
    return hashlib.sha256(data).hexdigest()


def walk(root: Path, folder: str):
    base = (root / folder).resolve()
    if not base.exists():
        return
    for f in sorted(base.rglob("*")):
        if f.is_file() and not any(part in EXCLUDED_PARTS for part in f.relative_to(root).parts):
            yield f


def build_stable(root: Path, include):
    files = {}
    for folder in include:
        for f in walk(root, folder):
            if f.name in EXCLUDED_FILES:
                continue
            files[f.relative_to(root).as_posix()] = file_hash(f)
    return dict(sorted(files.items()))


def build_install(root: Path):
    files, config, tests = {}, {}, {}
    for name in INSTALL_ROOT_FILES:
        p = root / name
        if p.is_file():
            files[name] = file_hash(p)
    for folder in INSTALL_DIRS:
        for f in walk(root, folder):
            rel = f.relative_to(root).as_posix()
            if any(rel == s or rel.startswith(s + "/") for s in INSTALL_SKIP_DIRS):
                continue
            files[rel] = file_hash(f)
    for rel in INSTALL_CONFIG:
        p = root / rel
        if p.is_file():
            config[rel] = file_hash(p)
    tdir = root / INSTALL_TESTS_DIR
    if tdir.is_dir():
        for f in sorted(tdir.glob("*.lua")):
            tests[f.relative_to(root).as_posix()] = file_hash(f)
    return dict(sorted(files.items())), dict(sorted(config.items())), dict(sorted(tests.items()))


def write_json(path: Path, obj):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(obj, indent=2, sort_keys=True) + "\n", encoding="utf-8", newline="\n")


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--root", default=".")
    p.add_argument("--output", default="manifests/stable.json")
    p.add_argument("--install-output", default="manifests/install.json")
    p.add_argument("--no-install", action="store_true", help="do not write the install manifest")
    p.add_argument("--channel", default="stable")
    p.add_argument("--include", nargs="+", default=["nexus/core", "nexus/network", "nexus/security", "nexus/provisioning", "nexus/bin", "profiles", "applications"])
    a = p.parse_args()
    root = Path(a.root).resolve()

    files = build_stable(root, a.include)
    write_json(root / a.output, {"manifest_format": 1, "channel": a.channel, "files": files})
    print(f"Wrote {len(files)} file hashes to {root / a.output}")

    if not a.no_install:
        f, c, t = build_install(root)
        write_json(root / a.install_output, {"manifest_format": 1, "channel": a.channel, "files": f, "config": c, "tests": t})
        print(f"Wrote install manifest ({len(f)} files, {len(c)} config, {len(t)} tests) to {root / a.install_output}")


if __name__ == "__main__":
    main()
