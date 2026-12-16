#!/usr/bin/env bash
# validate_argo_resource_claims.sh -- render-argo --dra-fallback in both claim shapes (podSpecPatch,
# --argo-resource-claims): `argo lint --offline` with ARGO_BIN (v4.1+) and, if ARGO_V401 names one,
# a v4.0.1 CLI; then `kubectl create --dry-run=server --validate=strict` of both bundles, which
# must keep the claim. Creates one run-named namespace and deletes it on exit.
set -uo pipefail

PYTHON_BIN="${PYTHON_BIN:-python3}"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
PLAN="${HERE}/configs/mission_plans/sample_gpu_cpu_fallback.yaml"
ARGO_BIN="${ARGO_BIN:-argo}"
ARGO_V401="${ARGO_V401:-}"
RUN_ID="r$(date +%s)$$"
NS="argo-claims-${RUN_ID}"
WORK="$(mktemp -d)"
PASS=0
FAIL=0
CLEANED=0
CLEANUP_FAILED=0
NS_CREATED=0

report() {
  if [ "$1" = PASS ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi
  printf '%s: %s\n' "$1" "$2"
}

# Dry runs persist nothing, so the namespace is the only object to remove.
cleanup() {
  trap '' PIPE INT TERM HUP
  [ "${CLEANED}" -eq 0 ] || return 0
  CLEANED=1
  rm -rf "${WORK}"
  [ "${NS_CREATED}" -eq 1 ] || return 0
  local left
  kubectl delete namespace "${NS}" --ignore-not-found --wait=false >/dev/null 2>&1
  kubectl wait --for=delete "namespace/${NS}" --timeout=180s >/dev/null 2>&1
  if ! left="$(kubectl get "namespace/${NS}" --ignore-not-found -o name 2>/dev/null)"; then
    CLEANUP_FAILED=1
    echo "cleanup: could not check what run ${RUN_ID} left behind" >&2
  elif [ -n "${left}" ]; then
    CLEANUP_FAILED=1
    echo "cleanup: still present: ${left}" >&2
  else
    echo "  cleanup: namespace/${NS} is gone"
  fi
}
trap cleanup EXIT
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM
trap 'cleanup; exit 129' HUP

# $1 a CLI: its `version --short` line, or empty.
cli_version() { "$1" version --short 2>/dev/null | head -1; }

# $1 label, $2 CLI, $3 directory. Leaves the exit status in LINT_RC and the output in ${WORK}/lint.
lint() {
  "$2" lint --offline --no-color "$3" >"${WORK}/lint" 2>&1
  LINT_RC=$?
  echo "=== $1: exit ${LINT_RC} ==="
  sed "s|${WORK}/||g; s/\x1b\[[0-9;]*m//g; s/^/  | /" "${WORK}/lint"
}

INPUTS=("${PLAN}" "${HERE}/scripts/experiment_env.py")
echo "=== run ${RUN_ID} ==="
echo "  namespace=${NS}"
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
"${PYTHON_BIN}" "${HERE}/scripts/experiment_env.py"
V41="$(cli_version "${ARGO_BIN}")"
echo "  argo CLI       : ${V41:-unknown} ($(command -v "${ARGO_BIN}" || echo "${ARGO_BIN} not found"))"
if [ -n "${ARGO_V401}" ]; then
  V401="$(cli_version "${ARGO_V401}")"
  echo "  argo v4.0.1 CLI: ${V401:-unknown} (${ARGO_V401})"
else
  echo "  argo v4.0.1 CLI: not run (ARGO_V401 is not set)"
fi
CRD_FIELD="$(kubectl get crd workflows.argoproj.io -o json 2>/dev/null | "${PYTHON_BIN}" -c 'import json, sys
v = json.load(sys.stdin)["spec"]["versions"][0]["schema"]["openAPIV3Schema"]["properties"]
print("resourceClaims" in v["spec"]["properties"]["templates"]["items"]["properties"])' 2>/dev/null)"
echo "  workflows CRD template resourceClaims: ${CRD_FIELD:-unreadable}"
echo

echo "=== preconditions ==="
PRE_OK=1
# Template resourceClaims arrived in v4.1.0; an older ARGO_BIN would make the native lint fail.
case "${V41}" in
  *" v4."[1-9]*|*" v4."[1-9][0-9]*|*" v"[5-9]*) ;;
  *) echo "  ARGO_BIN must be an argo CLI v4.1 or later, got '${V41:-nothing}'"; PRE_OK=0 ;;
esac
command -v opa >/dev/null 2>&1 || { echo "  no opa on PATH (the policy gate needs it)"; PRE_OK=0; }
if [ -n "${ARGO_V401}" ] && [ "${V401:-}" != "argo: v4.0.1" ]; then
  echo "  ARGO_V401 must be an argo v4.0.1 CLI, got '${V401:-nothing}'"; PRE_OK=0
fi
if [ "${PRE_OK}" -ne 1 ]; then
  report FAIL "preconditions not met; nothing was run"
  echo "PASS: ${PASS}  FAIL: ${FAIL}"
  echo "RESULT: FAIL"
  exit 1
fi
echo

for shape in podSpecPatch native; do
  flag=()
  [ "${shape}" = native ] && flag=(--argo-resource-claims)
  if ! PYTHONPATH="${HERE}/src" "${PYTHON_BIN}" -m orbital_mission_compiler.cli render-argo \
      --input "${PLAN}" --output-dir "${WORK}/${shape}" --dra-fallback "${flag[@]}" \
      --namespace "${NS}" --policy-engine opa >/dev/null 2>"${WORK}/render.err"; then
    sed 's/^/  /' "${WORK}/render.err"
    report FAIL "render-argo --dra-fallback ${flag[*]} failed; nothing was run"
    echo "PASS: ${PASS}  FAIL: ${FAIL}"
    echo "RESULT: FAIL"
    exit 1
  fi
done

for shape in podSpecPatch native; do
  lint "${V41} lint --offline, ${shape}" "${ARGO_BIN}" "${WORK}/${shape}"
  if [ "${LINT_RC}" -eq 0 ]; then
    report PASS "${V41}: the ${shape} bundle lints clean"
  else
    report FAIL "${V41}: expected the ${shape} bundle to lint clean"
  fi
done
if [ -n "${ARGO_V401}" ]; then
  lint "${V401} lint --offline, podSpecPatch" "${ARGO_V401}" "${WORK}/podSpecPatch"
  if [ "${LINT_RC}" -eq 0 ]; then
    report PASS "${V401}: the podSpecPatch bundle lints clean"
  else
    report FAIL "${V401}: expected the podSpecPatch bundle to lint clean"
  fi
  lint "${V401} lint --offline, native" "${ARGO_V401}" "${WORK}/native"
  if [ "${LINT_RC}" -ne 0 ] && grep -Eq 'unknown field "spec\.templates\[[0-9]+\]\.resourceClaims"' "${WORK}/lint"; then
    report PASS "${V401}: rejects the native bundle's resourceClaims as an unknown field"
  else
    report FAIL "${V401}: expected the native bundle rejected for an unknown resourceClaims field"
  fi
fi
echo

echo "=== server dry run ==="
if ! kubectl create namespace "${NS}" >/dev/null 2>"${WORK}/ns.err"; then
  sed 's/^/  /' "${WORK}/ns.err"
  report FAIL "could not create namespace ${NS}; no dry run was made"
else
  NS_CREATED=1
  for shape in podSpecPatch native; do
    bundle="$(ls "${WORK}/${shape}"/*.yaml)"
    kubectl create --dry-run=server --validate=strict -f "${bundle}" -o json >"${WORK}/out.json" 2>"${WORK}/dry.err"
    rc=$?
    echo "  ${shape}: kubectl create --dry-run=server --validate=strict exit ${rc}"
    sed 's/^/    | /' "${WORK}/dry.err"
    # The step template as sent and as the server returned it.
    if [ "${rc}" -eq 0 ] && "${PYTHON_BIN}" - "${shape}" "${bundle}" "${WORK}/out.json" <<'PY'
import json, sys, yaml
shape, sent_path, got_path = sys.argv[1:4]

def step(docs):
    kinds = {d.get("kind") for d in docs}
    wf = next(d for d in docs if d.get("kind") == "Workflow")
    (t,) = [t for t in wf["spec"]["templates"] if "podSpecPatch" in t or "resourceClaims" in t]
    return kinds, t

text, got, i, dec = open(got_path, encoding="utf-8").read(), [], 0, json.JSONDecoder()
while True:
    while i < len(text) and text[i].isspace():
        i += 1
    if i == len(text):
        break
    obj, i = dec.raw_decode(text, i)
    got.extend(obj["items"] if obj.get("kind") == "List" else [obj])
sent_kinds, sent = step([d for d in yaml.safe_load_all(open(sent_path, encoding="utf-8")) if d])
got_kinds, back = step(got)
for label, t in (("sent", sent), ("returned", back)):
    print(f"    {label}: container claims {t['container'].get('resources', {}).get('claims')}, "
          f"resourceClaims {t.get('resourceClaims')}, podSpecPatch {t.get('podSpecPatch')!r}")
key = "resourceClaims" if shape == "native" else "podSpecPatch"
other = "podSpecPatch" if shape == "native" else "resourceClaims"
ok = (got_kinds == sent_kinds == {"Workflow", "ResourceClaimTemplate"}
      and back.get(key) == sent[key] and other not in back
      and back["container"]["resources"]["claims"] == sent["container"]["resources"]["claims"])
sys.exit(0 if ok else 1)
PY
    then
      report PASS "${shape}: the server accepted both documents and kept the claim as sent"
    else
      report FAIL "${shape}: expected exit 0 and the claim returned as sent"
    fi
  done
fi

cleanup
echo
echo "PASS: ${PASS}  FAIL: ${FAIL}"
if [ "${FAIL}" -ne 0 ]; then echo "RESULT: FAIL"; exit 1; fi
if [ "${CLEANUP_FAILED}" -ne 0 ]; then
  echo "RESULT: PASS, CLEANUP FAILED -- objects from this run may remain"; exit 3
fi
echo "RESULT: PASS"
exit 0
