#!/usr/bin/env bash
# Keep the existing entrypoint; select a working interpreter across Unix and Windows MSYS/Git Bash.
set -euo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
script_path="$script_dir/check-deps.py"

# Native Windows Python cannot open MSYS/Cygwin POSIX paths (/c/...).
if command -v cygpath >/dev/null 2>&1; then
    script_path="$(cygpath -m "$script_path")"
fi

if [ -n "${JS_REVERSE_PYTHON:-}" ]; then
    py="$JS_REVERSE_PYTHON"
else
    py=""
    if [ "${OS:-}" = "Windows_NT" ]; then
        candidates=("python" "python3")
    else
        candidates=("python3" "python")
    fi
    for candidate in "${candidates[@]}"; do
        if command -v "$candidate" >/dev/null 2>&1 && "$candidate" -c "" >/dev/null 2>&1; then
            py="$candidate"
            break
        fi
    done
    if [ -z "$py" ]; then
        echo "check-deps.sh: working python3/python interpreter not found; set JS_REVERSE_PYTHON" >&2
        exit 127
    fi
fi

exec "$py" "$script_path" "$@"
