#!/bin/sh
# Use the Mac's installed Python. Keep Qwen packages outside the signed app.
set -eu
selection=.build/qwen-asr/python-selection
selected=$(cat "$selection")
interpreter=${selected#* }
root="$HOME/Library/Application Support/PA3/qwen-asr"
envdir="$root/env-$(cksum < "$selection" | cut -d ' ' -f 1)"
python="$envdir/bin/python"
if [ ! -x "$python" ]; then
    "$interpreter" -I -m venv --symlinks "$envdir"
fi
"$python" -I -m pip install --disable-pip-version-check -r Tools/qwen-asr-requirements.txt
"$python" -I -c 'from mlx_qwen3_asr import Session, ForcedAligner'
ln -sfn "$envdir" "$root/current"
