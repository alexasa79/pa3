#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd -P)"
python3 - "$ROOT_DIR" <<'PY'
import base64
import hashlib
import json
import os
from pathlib import Path
import sys
import tempfile

root = Path(sys.argv[1])
host_path = root / "native" / "reedah_native_host.py"
manifest_dir = Path.home() / "Library/Application Support/Google/Chrome/NativeMessagingHosts"
manifest_path = manifest_dir / "com.reedah.sayer.json"

try:
    public_key = base64.b64decode(json.loads((root / "manifest.json").read_text())["key"], validate=True)
    if not public_key:
        raise ValueError("Chrome extension public key is empty")
    # Chrome encodes the first 128 SHA-256 bits with the alphabet a-p.
    extension_id = hashlib.sha256(public_key).hexdigest()[:32].translate(
        str.maketrans("0123456789abcdef", "abcdefghijklmnop")
    )
    if not host_path.is_file() or not os.access(host_path, os.X_OK):
        raise ValueError(f"Native host is missing or is not executable: {host_path}")

    manifest_dir.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(mode="w", dir=manifest_dir, delete=False) as staged:
        staged_path = Path(staged.name)
        try:
            json.dump({
                "name": "com.reedah.sayer",
                "description": "PA3 Chrome extension bridge",
                "path": str(host_path),
                "type": "stdio",
                "allowed_origins": [f"chrome-extension://{extension_id}/"],
            }, staged, indent=2)
            staged.write("\n")
            staged.close()
            staged_path.replace(manifest_path)
        finally:
            staged_path.unlink(missing_ok=True)
except (OSError, ValueError, KeyError) as error:
    sys.exit(f"PA3 native host registration failed: {error}")

print(f"Installed native host manifest to: {manifest_path}")
print(f"Native host path: {host_path}")
print(f"Chrome extension ID: {extension_id}")
PY
