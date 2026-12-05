#!/usr/bin/env python3
"""Injects libbench.dylib into the Standoff 2 bundle and rewrites the load command."""
import argparse
import os
import shutil
import sys

import lief


def add_load_command(binary_path: str, dylib_path: str) -> None:
    binary = lief.parse(binary_path)
    if binary is None:
        raise SystemExit(f"lief could not parse {binary_path}")
    existing = [c.name for c in binary.libraries]
    if dylib_path in existing:
        print(f"load command already present in {binary_path}")
        return
    binary.add_library(dylib_path)
    binary.write(binary_path)
    print(f"added {dylib_path} to {binary_path}")


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", required=True, help="path to Standoff2.app")
    parser.add_argument("--dylib", required=True, help="path to libbench.dylib")
    args = parser.parse_args()

    app = os.path.abspath(args.app)
    dylib = os.path.abspath(args.dylib)
    framework_dir = os.path.join(app, "Frameworks")
    if not os.path.isdir(framework_dir):
        raise SystemExit(f"missing Frameworks directory in {app}")

    target = os.path.join(framework_dir, "UnityFramework.framework", "UnityFramework")
    if not os.path.isfile(target):
        raise SystemExit(f"missing UnityFramework binary at {target}")

    destination = os.path.join(framework_dir, "libbench.dylib")
    shutil.copy2(dylib, destination)
    os.chmod(destination, 0o755)

    add_load_command(target, "@executable_path/Frameworks/libbench.dylib")
    print(f"dylib installed at {destination}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
