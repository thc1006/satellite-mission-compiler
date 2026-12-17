#!/usr/bin/env bash
# record_offline_checks.sh -- the offline checks with a verdict each: pytest on every Python in
# PYTHONS (default 3.12-3.15) that uv can find, under umask 0002 and 0022; make demo-phase2,
# render-samples and compile-sample; the OPA and Argo smokes over every plan in
# configs/mission_plans. Needs uv, opa, argo and make. Touches no cluster except that the
# kubectl parity tests read one when kubectl can reach it.
set -uo pipefail

PYTHON_BIN="${PYTHON_BIN:-python3}"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
PYTHONS="${PYTHONS:-3.12 3.13 3.14 3.15}"
DENIED_PLAN=demo_gpu_no_fallback
DENIED_RULE=OMP-004
WORK="$(mktemp -d)"
PASS=0
FAIL=0
trap 'rm -rf "${WORK}"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

report() {
  if [ "$1" = PASS ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi
  printf '%s: %s\n' "$1" "$2"
}

# $1 a junit XML file: "N passed, N skipped, ...; kubectl parity: N ran / N skipped (reason)".
junit_summary() {
  "${PYTHON_BIN}" - "$1" <<'PY' 2>/dev/null || echo "junit report unreadable"
import collections, sys, xml.etree.ElementTree as ET
counts, parity, reasons = collections.Counter(), collections.Counter(), set()
for case in ET.parse(sys.argv[1]).iter("testcase"):
    outcome = next((c.tag for c in case if c.tag in ("failure", "error", "skipped")), "passed")
    counts[outcome] += 1
    if case.get("classname", "").startswith("tests.test_kubectl_parity"):
        parity["skipped" if outcome == "skipped" else "ran"] += 1
        if outcome == "skipped":
            reasons.add(next(c for c in case if c.tag == "skipped").get("message", ""))
detail = ", ".join(f"{n} {k}" for k, n in sorted(counts.items())) or "no tests"
why = f" ({'; '.join(sorted(reasons))})" if reasons else ""
print(f"{detail}; kubectl parity: {parity['ran']} ran, {parity['skipped']} skipped{why}")
PY
}

# $1 a junit XML file: "node id (reason)" for each skipped or xfailed test, sorted. Node ids
# are rebuilt from the .py files under the working directory: run from the repository root.
junit_skipped() {
  "${PYTHON_BIN}" - "$1" <<'PY' 2>/dev/null
import ast, os, sys, xml.etree.ElementTree as ET
# Dotted name -> path, so a directory with a dot in its name still maps to its file.
files = {}
for root, dirs, names in os.walk("."):
    dirs[:] = sorted(d for d in dirs if not d.startswith(".") and d != "__pycache__")
    for name in sorted(names):
        if name.endswith(".py"):
            path = os.path.relpath(os.path.join(root, name))
            files.setdefault(path[:-3].replace(os.sep, "."), path)
lines = []
for case in ET.parse(sys.argv[1]).iter("testcase"):
    skip = next((c for c in case if c.tag == "skipped"), None)
    if skip is None:
        continue
    # junitxml writes tests/a.py::C::t as classname "tests.a.C", name "t", and a
    # module skipped at collection as classname "", name "tests.a".
    dotted, rest = case.get("classname"), [case.get("name", "")]
    if not dotted:
        dotted, rest = rest[0], []
    parts = dotted.split(".")
    node = "::".join([dotted, *rest])
    for k in range(len(parts), 0, -1):
        if ".".join(parts[:k]) in files:
            node = "::".join([files[".".join(parts[:k])], *parts[k:], *rest])
            break
    reason = skip.get("message", "")
    if reason == "collection skipped":
        # The text is repr((path, line, "Skipped: reason")).
        try:
            reason = ast.literal_eval(skip.text)[2].removeprefix("Skipped: ")
        except (ValueError, SyntaxError, TypeError, IndexError, AttributeError):
            pass
    if skip.get("type") == "pytest.xfail":
        reason = f"xfail: {reason}"
    lines.append(f"{node} ({' '.join(reason.split())})")
for line in sorted(lines):
    print(line)
PY
}

# $1 a file of smoke output: the distinct rule_id values in it, space-separated.
rule_ids() { grep -o '"rule_id": *"OMP-[0-9]*"' "$1" | grep -o 'OMP-[0-9]*' | sort -u | tr '\n' ' '; }

cd "${HERE}" || exit 1
STATUS_BEFORE="$(git status --porcelain 2>&1)"
PLANS=(configs/mission_plans/*.yaml)
INPUTS=(Makefile scripts/demo_phase2.sh scripts/render_demo_samples.sh scripts/opa_smoke.sh
        scripts/argo_smoke.sh pyproject.toml uv.lock "${PLANS[@]}" configs/policies/*.rego)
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
echo "  uv             : $(uv --version 2>/dev/null || echo 'not on PATH')"
echo "  opa            : $(opa version 2>/dev/null | sed -n 's/^Version: //p' || true) ($(command -v opa || echo 'not on PATH'))"
echo "  argo CLI       : $(argo version --short 2>/dev/null | head -1 || true) ($(command -v argo || echo 'not on PATH'))"
echo "  make           : $(make --version 2>/dev/null | head -1 || echo 'not on PATH')"
echo "  kubectl client : $(kubectl version --client -o json 2>/dev/null | "${PYTHON_BIN}" -c 'import json, sys; print(json.load(sys.stdin)["clientVersion"]["gitVersion"])' 2>/dev/null || echo 'not on PATH')"
echo "  platform       : $(uname -srm)"
FOUND=()
for v in ${PYTHONS}; do
  # Managed interpreters only, as the README's uv sync uses; --system skips the project's .venv.
  if py="$(UV_PYTHON_PREFERENCE=only-managed uv python find --system --no-python-downloads "${v}" 2>/dev/null)" \
     && [ "$("${py}" -c 'import sys; print("%d.%d" % sys.version_info[:2])' 2>/dev/null)" = "${v}" ]; then
    echo "  python ${v}    : ${py} ($("${py}" -c 'import platform; print(platform.python_version())'))"
    FOUND+=("${v}=${py}")
  else
    echo "  python ${v}    : not available through uv"
  fi
done
echo

echo "=== preconditions ==="
PRE_OK=1
for tool in uv opa argo make; do
  command -v "${tool}" >/dev/null 2>&1 || { echo "  no ${tool} on PATH"; PRE_OK=0; }
done
[ "${#FOUND[@]}" -gt 0 ] || { echo "  none of ${PYTHONS} is available through uv"; PRE_OK=0; }
if [ "${PRE_OK}" -ne 1 ]; then
  report FAIL "preconditions not met; nothing was run"
  echo "PASS: ${PASS}  FAIL: ${FAIL}"
  echo "RESULT: FAIL"
  exit 1
fi
echo

# uv writes a .gitignore of "*" into each environment, so .venv-3.N leaves the tree clean.
for found in "${FOUND[@]}"; do
  v="${found%%=*}"
  venv="${HERE}/.venv-${v}"
  echo "=== python ${v}: uv sync --locked into .venv-${v} ==="
  if ! UV_PYTHON_PREFERENCE=only-managed UV_PROJECT_ENVIRONMENT="${venv}" \
      uv sync --locked --extra dev --extra mcp --python "${found#*=}" --quiet >"${WORK}/sync" 2>&1; then
    sed 's/^/  | /' "${WORK}/sync"
    report FAIL "python ${v}: uv sync --locked failed; its tests were not run"
    continue
  fi
  for mask in 0002 0022; do
    (umask "${mask}" && echo "  umask $(umask)" \
      && "${venv}/bin/python" -m pytest -q -p no:cacheprovider --junitxml="${WORK}/junit.xml" \
         >"${WORK}/pytest" 2>&1)
    rc=$?
    tail -n 3 "${WORK}/pytest" | sed 's/^/  | /'
    summary="$(junit_summary "${WORK}/junit.xml")"
    junit_skipped "${WORK}/junit.xml" | sed 's/^/  skipped: /'
    rm -f "${WORK}/junit.xml"
    if [ "${rc}" -eq 0 ]; then
      report PASS "python ${v}, umask ${mask}: pytest exit 0; ${summary}"
    else
      report FAIL "python ${v}, umask ${mask}: pytest exit ${rc}; ${summary}"
    fi
  done
done
echo

for target in demo-phase2 render-samples compile-sample; do
  echo "=== make ${target} ==="
  make -C "${HERE}" "${target}" PYTHON="${PYTHON_BIN}" PYTHON_BIN="${PYTHON_BIN}" REQUIRE_ARGO_LINT=1 \
    >"${WORK}/make" 2>&1
  rc=$?
  sed 's/\x1b\[[0-9;]*m//g; s/^/  | /' "${WORK}/make"
  if [ "${rc}" -eq 0 ]; then
    report PASS "make ${target}: exit 0"
  else
    report FAIL "make ${target}: exit ${rc}"
  fi
done
echo

echo "=== OPA smoke, every plan (${DENIED_PLAN} must be denied for ${DENIED_RULE} alone) ==="
for plan in "${PLANS[@]}"; do
  name="$(basename "${plan}" .yaml)"
  PYTHON="${PYTHON_BIN}" bash scripts/opa_smoke.sh "${plan}" >"${WORK}/opa" 2>&1
  rc=$?
  rules="$(rule_ids "${WORK}/opa")"
  if [ "${name}" = "${DENIED_PLAN}" ]; then
    if [ "${rc}" -eq 1 ] && grep -q '^POLICY DENIED: ' "${WORK}/opa" && [ "${rules}" = "${DENIED_RULE} " ]; then
      report PASS "opa_smoke ${name}: exit 1, denied for ${rules% }"
    else
      report FAIL "opa_smoke ${name}: exit ${rc}, rules '${rules% }'; expected exit 1 and ${DENIED_RULE} alone"
    fi
  elif [ "${rc}" -eq 0 ] && grep -q '^POLICY PASS: ' "${WORK}/opa"; then
    report PASS "opa_smoke ${name}: exit 0, allowed"
  else
    tail -n 3 "${WORK}/opa" | sed 's/^/  | /'
    report FAIL "opa_smoke ${name}: exit ${rc}; expected exit 0 and POLICY PASS"
  fi
done
echo

echo "=== Argo smoke, every plan, argo lint required ==="
for plan in "${PLANS[@]}"; do
  name="$(basename "${plan}" .yaml)"
  PYTHON_BIN="${PYTHON_BIN}" REQUIRE_ARGO_LINT=1 bash scripts/argo_smoke.sh "${plan}" "${WORK}/argo/${name}" \
    >"${WORK}/argo.out" 2>&1
  rc=$?
  rules="$(rule_ids "${WORK}/argo.out")"
  if [ "${name}" = "${DENIED_PLAN}" ]; then
    if [ "${rc}" -eq 1 ] && grep -q '"status": "denied"' "${WORK}/argo.out" && [ "${rules}" = "${DENIED_RULE} " ]; then
      report PASS "argo_smoke ${name}: exit 1, render denied for ${rules% }"
    else
      report FAIL "argo_smoke ${name}: exit ${rc}, rules '${rules% }'; expected a denied render for ${DENIED_RULE} alone"
    fi
  elif [ "${rc}" -eq 0 ] && grep -q 'no linting errors found' "${WORK}/argo.out"; then
    report PASS "argo_smoke ${name}: exit 0, argo lint clean"
  else
    tail -n 3 "${WORK}/argo.out" | sed 's/\x1b\[[0-9;]*m//g; s/^/  | /'
    report FAIL "argo_smoke ${name}: exit ${rc}; expected exit 0 and a clean argo lint"
  fi
done
echo

STATUS_AFTER="$(git status --porcelain 2>&1)"
if [ "${STATUS_AFTER}" = "${STATUS_BEFORE}" ]; then
  report PASS "git status --porcelain is what it was before the run"
else
  diff <(printf '%s\n' "${STATUS_BEFORE}") <(printf '%s\n' "${STATUS_AFTER}") | sed 's/^/  | /'
  report FAIL "the run changed the working tree"
fi

echo
echo "PASS: ${PASS}  FAIL: ${FAIL}"
if [ "${FAIL}" -ne 0 ]; then echo "RESULT: FAIL"; exit 1; fi
echo "RESULT: PASS"
exit 0
