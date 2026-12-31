#!/bin/sh
# Select the installed interpreter for the local Qwen environment. Never install Python here.
set -eu
selection=.build/qwen-asr/python-selection
requirement="PA3 needs Apple silicon CPython 3.12–3.15 with venv and ensurepip for Qwen dictation."

probe_python() {
    result=
    candidate=$1
    case "$candidate" in
        "~/"*) candidate="$HOME/${candidate#??}" ;;
        -*) return 1 ;;
    esac
    result=$("$candidate" -I -c '
import platform, sys, sysconfig
print(platform.python_version(), sys.executable)
if (sys.implementation.name != "cpython" or platform.machine() != "arm64"
        or not (3, 12) <= sys.version_info[:2] <= (3, 15)
        or sysconfig.get_config_var("Py_GIL_DISABLED")):
    sys.exit(1)
import ensurepip, venv
' 2>/dev/null) || return 1
    version=${result%% *}
    executable=${result#* }
    [ -n "$version" ] && [ -x "$executable" ]
}

report_invalid() {
    printf 'Cannot use %s' "$1" >&2
    if [ -n "$result" ]; then printf ' (detected Python %s)' "${result%% *}" >&2; fi
    printf '\n' >&2
}

find_python() {
    for name in python3 python3.14 python3.13 python3.12 python3.15; do
        if probe_python "$name"; then return 0; fi
    done
    # Finder, pyenv and older shells may expose only Apple's python3 on PATH.
    prefix=$("${BREW:-brew}" --prefix 2>/dev/null || printf /opt/homebrew)
    for version in 3.14 3.13 3.12 3.15; do
        for candidate in "$prefix/opt/python@$version/bin/python$version" \
                         "/Library/Frameworks/Python.framework/Versions/$version/bin/python$version"; do
            if probe_python "$candidate"; then return 0; fi
        done
    done
    return 1
}

remember_python() {
    if [ "$result" != "$saved" ]; then
        mkdir -p .build/qwen-asr
        printf '%s\n' "$result" > "$selection.tmp.$$"
        mv "$selection.tmp.$$" "$selection"
    fi
    printf 'Qwen build uses Python %s at %s\n' "$version" "$executable"
    exit 0
}

saved=$(cat "$selection" 2>/dev/null || true)
if [ -n "${PYTHON:-}" ]; then
    if probe_python "$PYTHON"; then remember_python; fi
    report_invalid "PYTHON=$PYTHON"
elif [ -n "$saved" ] && probe_python "${saved#* }"; then
    remember_python
elif find_python; then
    remember_python
fi

printf '%s\n' "$requirement" \
    'To install Python yourself, run brew install python@3.14 in another terminal.' \
    'You can also run make app PYTHON=/path/to/python3' >&2
[ -t 0 ] || exit 1
while true; do
    printf 'Enter the Python executable path, press Return to search again, or type q to cancel.\n> '
    IFS= read -r choice || exit 1
    case "$choice" in
        q|Q) exit 1 ;;
        '') if find_python; then remember_python; fi ;;
        *) if probe_python "$choice"; then remember_python; fi
           report_invalid "$choice" ;;
    esac
    printf 'No usable interpreter found. %s\n' "$requirement" >&2
done
