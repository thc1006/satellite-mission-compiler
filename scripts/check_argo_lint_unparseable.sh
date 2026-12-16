#!/usr/bin/env bash
# check_argo_lint_unparseable.sh -- what `argo lint --offline` does with a file that is not
# valid YAML, alone and beside a valid Workflow, and that render-argo --argo-lint rejects
# such a directory. No cluster. Uses the argo on PATH; its version is printed.
set -uo pipefail

PYTHON_BIN="${PYTHON_BIN:-python3}"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
PLAN="${HERE}/configs/mission_plans/validation_live_cluster.yaml"
WORK="$(mktemp -d)"
PASS=0
FAIL=0
trap 'rm -rf "${WORK}"' EXIT

report() {
  if [ "$1" = PASS ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi
  printf '%s: %s\n' "$1" "$2"
}

# $1 a label, then the argo lint arguments. Prints the exit code and the output.
lint() {
  local label="$1" rc
  shift
  argo lint --offline "$@" >"${WORK}/out" 2>&1
  rc=$?
  echo "=== ${label}: exit ${rc} ==="
  sed "s|${WORK}/||g; s/\x1b\[[0-9;]*m//g; s/^/  | /" "${WORK}/out"
}

INPUTS=("${PLAN}" "${HERE}/scripts/experiment_env.py")
echo "=== run ==="
echo "  compiler commit: $(git -C "$HERE" rev-parse HEAD 2>/dev/null || echo unknown)"
echo "  working tree   : $( [ -n "$(git -C "$HERE" status --porcelain 2>/dev/null)" ] && echo 'DIRTY -- this capture cannot be rebuilt from a commit' || echo 'clean' )"
echo "  harness sha256 : $(sha256sum "$0" 2>/dev/null | cut -d' ' -f1 || echo unknown)"
echo "  inputs sha256  : $( { sha256sum "${INPUTS[@]}" 2>/dev/null \
  | while read -r _h _p; do printf '%s  %s\n' "$_h" "$(basename "$_p")"; done \
  | sort | sha256sum | cut -d' ' -f1; } || echo unknown)"
echo "  harness inputs : $(for _f in "${INPUTS[@]}"; do printf '%s ' "$(basename "$_f")"; done)"
echo "  interpreter    : $("${PYTHON_BIN}" -c 'import sys; print(sys.executable)' 2>/dev/null || echo unknown)"
echo "  compiler module: $(PYTHONPATH="${HERE}/src" "${PYTHON_BIN}" -c 'import orbital_mission_compiler.compiler as m; print(m.__file__)' 2>/dev/null || echo unresolved)"
echo "=== environment ==="
echo "  argo CLI       : $(argo version --short 2>/dev/null | head -1 || echo unknown)"
echo "  argo binary    : $(command -v argo || echo 'not on PATH') sha256 $(sha256sum "$(command -v argo)" 2>/dev/null | cut -d' ' -f1)"
"${PYTHON_BIN}" "${HERE}/scripts/experiment_env.py" opa
command -v argo >/dev/null 2>&1 || { report FAIL "no argo on PATH"; echo "RESULT: FAIL"; exit 1; }
command -v opa >/dev/null 2>&1 || { report FAIL "no opa on PATH (the policy gate needs it)"; echo "RESULT: FAIL"; exit 1; }
echo

BROKEN='apiVersion: argoproj.io/v1alpha1
kind: Workflow
metadata:
  name: [unclosed
'
mkdir -p "${WORK}/alone" "${WORK}/beside"
printf '%s' "${BROKEN}" >"${WORK}/alone/zz-unparseable.yaml"
printf '%s' "${BROKEN}" >"${WORK}/beside/zz-unparseable.yaml"
PYTHONPATH="${HERE}/src" "${PYTHON_BIN}" -m orbital_mission_compiler.cli render-argo \
  --input "${PLAN}" --output-dir "${WORK}/valid" --policy-engine opa >/dev/null 2>&1
cp "${WORK}"/valid/*.yaml "${WORK}/beside/"
echo "  the file: $(printf '%s' "${BROKEN}" | tr '\n' '~')"
echo

lint "(a) directory holding only the file" "${WORK}/alone"
lint "(b) the file beside a valid Workflow" "${WORK}/beside"
lint "(c) the file named alone" "${WORK}/alone/zz-unparseable.yaml"
argo lint --offline "${WORK}/beside" >/dev/null 2>&1
B_RC=$?
if [ "${B_RC}" -eq 0 ]; then
  echo "  (b) exits 0: the CHANGELOG line holds for this CLI"
else
  echo "  (b) exits ${B_RC}: the CHANGELOG line does not hold for this CLI"
fi
echo

echo "=== render-argo --argo-lint into a directory holding the file ==="
mkdir -p "${WORK}/gate"
printf '%s' "${BROKEN}" >"${WORK}/gate/zz-unparseable.yaml"
PYTHONPATH="${HERE}/src" "${PYTHON_BIN}" -m orbital_mission_compiler.cli render-argo \
  --input "${PLAN}" --output-dir "${WORK}/gate" --argo-lint --policy-engine opa \
  >"${WORK}/gate.json" 2>"${WORK}/gate.err"
GATE_RC=$?
sed "s|${WORK}/||g; s/^/  | /" "${WORK}/gate.json"
STATUS="$("${PYTHON_BIN}" -c 'import json,sys; print(json.load(open(sys.argv[1])).get("status"))' "${WORK}/gate.json" 2>/dev/null)"
LEFT="$(cd "${WORK}/gate" && ls)"
echo "  exit ${GATE_RC}, status ${STATUS:-none}, directory holds: ${LEFT}"
if [ "${GATE_RC}" -eq 1 ] && [ "${STATUS}" = lint-failed ] && [ "${LEFT}" = zz-unparseable.yaml ]; then
  report PASS "the gate rejects the directory (exit 1, lint-failed) and publishes nothing"
else
  report FAIL "expected exit 1, lint-failed and nothing published"
fi

echo
echo "PASS: ${PASS}  FAIL: ${FAIL}"
if [ "${FAIL}" -eq 0 ]; then echo "RESULT: PASS"; exit 0; fi
echo "RESULT: FAIL"
exit 1
