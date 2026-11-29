#!/bin/bash
# Isolated Mac developer launch. No production index/settings or upstream updates.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ "$(uname -s)" == Darwin ]] || { echo "This launcher requires macOS."; exit 1; }
PY="$(printenv PYTHON || true)"
if [[ -z "$PY" ]]; then
  for name in python3.12 python3.11 python3; do
    if command -v "$name" >/dev/null && "$name" -c 'import sys; assert (3,11) <= sys.version_info[:2] <= (3,12)' 2>/dev/null; then
      PY="$(command -v "$name")"; break
    fi
  done
fi
[[ -n "$PY" ]] || { echo "Install Python 3.12 (brew install python@3.12) or set PYTHON."; exit 1; }
"$PY" -c 'import sys; assert (3,11) <= sys.version_info[:2] <= (3,12)'
command -v cmake >/dev/null || { echo "Install CMake: brew install cmake"; exit 1; }
INDEX="$PWD/.dev/people-index"
MODELS="$PWD/.dev/models"
VENV="$PWD/.dev/people-venv"
mkdir -p "$INDEX" "$MODELS"
chmod 700 "$INDEX"
"$PY" -m venv "$VENV"
"$VENV/bin/python" -m pip install --disable-pip-version-check -r scripts/people/requirements.txt
"$VENV/bin/python" scripts/people/setup.py "$INDEX"
BUNDLE_ID=com.debchik.MindSearch.people bash build.sh
# No -roots override: onboarding and folder picker persist the user's selections.
open -n "$PWD/build.noindex/DigUp.app" --args -indexDir "$INDEX" -modelsDir "$MODELS" -defaultsSuite com.debchik.MindSearch.people "$@"
