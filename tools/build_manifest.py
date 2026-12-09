#!/usr/bin/env python3
"""Build a deterministic SHA-256 file manifest for Nexus CC:Tweaked releases."""
import argparse, hashlib, json
from pathlib import Path

EXCLUDED_PARTS = {".git", "__pycache__", "staging", "backup"}
EXCLUDED_FILES = {"startup.lua", "update.lua", "sha256.lua", "device.json", "update.json", "installed.json"}

def main():
    p = argparse.ArgumentParser()
    p.add_argument("--root", default=".")
    p.add_argument("--output", default="manifests/stable.json")
    p.add_argument("--channel", default="stable")
    p.add_argument("--include", nargs="+", default=["nexus/core", "nexus/network", "profiles", "applications"])
    a = p.parse_args()
    root = Path(a.root).resolve()
    files = {}
    for folder in a.include:
        base = (root / folder).resolve()
        if not base.exists():
            continue
        for f in sorted(base.rglob("*")):
            if not f.is_file() or any(part in EXCLUDED_PARTS for part in f.parts):
                continue
            if f.name in EXCLUDED_FILES:
                continue
            rel = f.relative_to(root).as_posix()
            data = f.read_bytes()
            files[rel] = hashlib.sha256(data).hexdigest()
    manifest = {"manifest_format": 1, "channel": a.channel, "files": dict(sorted(files.items()))}
    out = root / a.output
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(manifest, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    print(f"Wrote {len(files)} file hashes to {out}")

if __name__ == "__main__":
    main()
