#!/usr/bin/env python3
"""Builds the zip to upload in AYON: python3 create_package.py"""

import json
import runpy
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).parent
CONFIG = ROOT.parent / "Config" / "Local.xcconfig"


def app_settings() -> dict[str, str]:
    """The Apple team, app ID and push key ID that the addon's settings start with."""
    if not CONFIG.exists():
        print("Config/Local.xcconfig is missing, so enter the team ID and the app bundle ID in the addon's settings.")
        return {}
    lines = (line.split("//")[0].partition("=") for line in CONFIG.read_text().splitlines())
    values = {name.strip(): value.strip() for name, _, value in lines}
    return {name: values.get(name, "") for name in ("DEVELOPMENT_TEAM", "APP_BUNDLE_ID", "PUSH_KEY_ID")}


def main() -> None:
    package = runpy.run_path(str(ROOT / "package.py"))
    target = ROOT / "dist" / f"{package['name']}-{package['version']}"
    with tempfile.TemporaryDirectory() as folder:
        build = Path(folder)
        shutil.copy(ROOT / "package.py", build)
        shutil.copytree(ROOT / "server", build / "server", ignore=shutil.ignore_patterns("__pycache__"))
        (build / "server" / "app.json").write_text(json.dumps(app_settings()))
        subprocess.run(
            [sys.executable, "-m", "pip", "install", "--quiet", "--no-deps", "--no-compile",
             "--only-binary", ":all:", "--platform", "any", "--target", str(build / "server" / "vendor"),
             "-r", str(ROOT / "requirements.txt")],
            check=True,
        )
        target.parent.mkdir(exist_ok=True)
        print(shutil.make_archive(str(target), "zip", build))


if __name__ == "__main__":
    main()
