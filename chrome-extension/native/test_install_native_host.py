import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


class InstallNativeHostTests(unittest.TestCase):
    def test_registers_stable_origin_and_updates_moved_checkout(self):
        source = Path(__file__).resolve().parents[1]
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            checkout = root / 'checkout "with spaces"'
            moved_checkout = root / "moved checkout"
            home = root / "home"
            home.mkdir()
            registered = home / (
                "Library/Application Support/Google/Chrome/"
                "NativeMessagingHosts/com.reedah.sayer.json"
            )
            for relative in (
                "manifest.json",
                "scripts/install_native_host.sh",
                "native/reedah_native_host.py",
            ):
                destination = checkout / relative
                destination.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(source / relative, destination)

            for location in (checkout, moved_checkout):
                if location == moved_checkout:
                    checkout.rename(location)
                subprocess.run(
                    [str(location / "scripts/install_native_host.sh")],
                    env={**os.environ, "HOME": str(home)},
                    check=True,
                    capture_output=True,
                    text=True,
                )
                with registered.open() as manifest:
                    self.assertEqual(json.load(manifest), {
                        "name": "com.reedah.sayer",
                        "description": "PA3 Chrome extension bridge",
                        "path": str(location.resolve() / "native/reedah_native_host.py"),
                        "type": "stdio",
                        "allowed_origins": ["chrome-extension://adclmekmkmjgfehdflpgiafnldldoghe/"],
                    })
