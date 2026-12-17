#!/usr/bin/env bash
# PostToolUse hook for Write and Edit, run async: verify.py on every edit, then
# pytest for src/, tests/ and scripts/, or the golden evals for configs/ and evals/.
set -euo pipefail

INPUT="$(cat)"

PROJECT_DIR="${CLAUDE_PROJECT_DIR:?CLAUDE_PROJECT_DIR is not set}"
cd "$PROJECT_DIR"

# The system python3 may not have the project's dependencies; opa and argo live in
# .venv/bin on the dev host.
export PATH="$PROJECT_DIR/.venv/bin:$PATH"
PY="$PROJECT_DIR/.venv/bin/python"
[ -x "$PY" ] || PY=python3

FILE_PATH="$(printf '%s' "$INPUT" | \
  "$PY" -c 'import sys, json; d = json.load(sys.stdin); print(d.get("tool_input", {}).get("file_path", ""))')" || true

if [ -z "$FILE_PATH" ]; then
  echo "SKIP: could not determine file path from hook input" >&2
  exit 0
fi

# Check only files inside the project; a relative path is taken from its root.
case "$FILE_PATH" in
  /*) ;;
  *)  FILE_PATH="$PROJECT_DIR/$FILE_PATH" ;;
esac

REAL_PROJECT="$(realpath "$PROJECT_DIR")"
REAL_FILE="$(realpath "$FILE_PATH" 2>/dev/null || echo "")"

if [ -z "$REAL_FILE" ]; then
  echo "SKIP: file does not exist (may have been deleted)" >&2
  exit 0
fi

case "$REAL_FILE" in
  "$REAL_PROJECT"/*) ;;
  *)
    echo "SKIP: file outside project directory" >&2
    exit 0
    ;;
esac

REL_PATH="${REAL_FILE#"$REAL_PROJECT"/}"

echo "[hook] Running verify.py ..."
"$PY" scripts/verify.py

export PYTHONPATH="${PROJECT_DIR}/src:${PROJECT_DIR}${PYTHONPATH:+:$PYTHONPATH}"

case "$REL_PATH" in
  src/*|tests/*|scripts/*)
    echo "[hook] Change in ${REL_PATH%%/*}/, running pytest ..."
    "$PY" -m pytest -q --tb=short -n 4 --dist loadgroup tests/ 2>&1
    ;;
  configs/*|evals/*)
    echo "[hook] Change in ${REL_PATH%%/*}/, running eval_runner ..."
    "$PY" -m orbital_mission_compiler.eval_runner 2>&1
    ;;
esac

echo "[hook] Verification complete."
