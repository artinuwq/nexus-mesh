#!/usr/bin/env python3
"""Run the offline tests with `pip install lupa` when no system Lua 5.2 is available.
Usage: run_with_lupa.py [script]   (default run.lua; e.g. install_test.lua)"""
import pathlib, sys
from lupa.lua52 import LuaRuntime

root = pathlib.Path(__file__).resolve().parents[2]
lua = LuaRuntime(unpack_returned_tuples=True)
lua.globals().NEXUS_ROOT = str(root)
script = (root / "tests/offline" / (sys.argv[1] if len(sys.argv) > 1 else "run.lua")).read_text()
try:
    lua.execute(script)
except Exception as exc:  # the Lua script raises when a test fails
    print(exc)
    sys.exit(1)
