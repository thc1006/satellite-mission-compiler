#!/usr/bin/env bash
# validate_server_dry_run.sh -- every document the renderers write, for every plan the
# policy accepts and every render mode, is accepted by kubectl create --dry-run=server.
# Also prints what that needs on the cluster: the namespace, the CRDs and Kueue's webhook.
# Creates only a namespace; changes no cluster configuration.
set -uo pipefail

PYTHON_BIN="${PYTHON_BIN:-python3}"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
PLANS="${HERE}/configs/mission_plans"
DENIED_PLAN=demo_gpu_no_fallback.yaml
RUN_ID="r$(date +%s)$$"
NS="dry-run-${RUN_ID}"
WORK="$(mktemp -d)"
PASS=0
FAIL=0
CLEANED=0
CLEANUP_FAILED=0
MODES="argo argo-dra argo-dra-claims kueue kueue-dra kueue-priority"

report() {
  if [ "$1" = PASS ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi
  printf '%s: %s\n' "$1" "$2"
}

# Signals are ignored from here on, so a later one cannot cut the namespace delete short.
cleanup() {
  trap '' INT TERM HUP
  [ "${CLEANED}" -eq 0 ] || return 0
  CLEANED=1
  kubectl delete namespace "${NS}" --ignore-not-found --wait=true --timeout=180s >/dev/null 2>&1
  rm -rf "${WORK}"
  local left
  if ! left="$(kubectl get "namespace/${NS}" --ignore-not-found -o name 2>/dev/null)"; then
    CLEANUP_FAILED=1
    echo "cleanup: could not check what run ${RUN_ID} left behind" >&2
  elif [ -n "${left}" ]; then
    CLEANUP_FAILED=1
    echo "cleanup: still present: $(printf '%s' "${left}" | tr '\n' ' ')" >&2
  fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

# $1 mode, $2 plan, $3 output directory.
render() {
  local cmd=render-argo
  local -a flags=()
  case "$1" in
    argo) ;;
    argo-dra) flags=(--dra-fallback --namespace "${NS}" --service-account orbital-workflow-runner) ;;
    argo-dra-claims) flags=(--dra-fallback --argo-resource-claims --namespace "${NS}") ;;
    kueue) cmd=render-kueue; flags=(--namespace "${NS}" --queue dry-run-lq) ;;
    kueue-dra) cmd=render-kueue; flags=(--dra-fallback --namespace "${NS}" --queue dry-run-lq) ;;
    kueue-priority) cmd=render-kueue
      flags=(--priority-class --emit-priority-classes --namespace "${NS}" --queue dry-run-lq) ;;
  esac
  PYTHONPATH="${HERE}/src" "${PYTHON_BIN}" -m orbital_mission_compiler.cli "${cmd}" \
    --input "$2" --output-dir "$3" "${flags[@]}" --policy-engine opa >/dev/null 2>"$3.err"
}

# Whether the CLI's report on stderr ($1) is a policy denial with at least one violation.
denied_by_policy() {
  "${PYTHON_BIN}" -c '
import json, sys
for line in open(sys.argv[1], encoding="utf-8"):
    try:
        r = json.loads(line)
    except ValueError:
        continue
    # The plan exists to trip rule 4 (a GPU step with no fallback) and nothing else.
    rules = {v.get("rule_id") for v in r.get("violations") or []} if isinstance(r, dict) else set()
    if isinstance(r, dict) and r.get("status") == "denied" and rules == {"OMP-004"}:
        sys.exit(0)
sys.exit(1)' "$1"
}

# One file per document under $2, named NNN-kind.yaml.
split_docs() {
  "${PYTHON_BIN}" - "$1" "$2" <<'PY'
import pathlib, sys, yaml
out = pathlib.Path(sys.argv[2]); out.mkdir(parents=True, exist_ok=True)
n = len(list(out.iterdir()))
for f in sorted(pathlib.Path(sys.argv[1]).glob("*.yaml")):
    for d in yaml.safe_load_all(f.read_text(encoding="utf-8")):
        if d:
            (out / f"{n:03d}-{d['kind']}.yaml").write_text(yaml.safe_dump(d, sort_keys=False))
            n += 1
PY
}

INPUTS=("${PLANS}"/*.yaml "${HERE}/scripts/experiment_env.py")
echo "=== run ${RUN_ID} ==="
echo "  namespace=${NS} modes=${MODES}"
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
echo

echo "=== prerequisites on this cluster ==="
for crd in workflows.argoproj.io workloadpriorityclasses.kueue.x-k8s.io; do
  echo "  CRD ${crd}: served $(kubectl get crd "${crd}" -o jsonpath='{.spec.versions[?(@.served==true)].name}' 2>/dev/null || echo 'not installed')"
done
echo "  Workflow CRD schema: $(kubectl get crd workflows.argoproj.io -o json 2>/dev/null | "${PYTHON_BIN}" -c '
import json, sys
v = json.load(sys.stdin)["spec"]["versions"][0]["schema"]["openAPIV3Schema"]["properties"]["spec"]
n = len(v.get("properties", {}))
print("preserve-unknown-fields" if v.get("x-kubernetes-preserve-unknown-fields") else
      "full (%d spec properties)" % n)' 2>/dev/null || echo unknown)"
echo "  resource.k8s.io/v1 served: $(kubectl api-versions 2>/dev/null | grep -qx resource.k8s.io/v1 && echo yes || echo no)"
echo "  Kueue Job webhooks: $(kubectl get mutatingwebhookconfigurations,validatingwebhookconfigurations -o jsonpath='{range .items[*].webhooks[*]}{.name}{"\n"}{end}' 2>/dev/null | grep -E '^[mv]job\.kb\.io$' | tr '\n' ' ')"
command -v opa >/dev/null 2>&1 || { report FAIL "no opa on PATH (the policy gate needs it)"; echo "RESULT: FAIL"; exit 1; }
kubectl create namespace "${NS}" >/dev/null || { report FAIL "creating ${NS}"; echo "RESULT: FAIL"; exit 1; }

PROBE="${WORK}/probe"
render argo "${PLANS}/validation_live_cluster.yaml" "${PROBE}"
PROBE_DOC="$(ls "${PROBE}"/*.yaml | head -1)"
if OUT="$(kubectl create --dry-run=server -n "absent-${RUN_ID}" -f "${PROBE_DOC}" 2>&1)"; then
  report FAIL "a Workflow sent to a namespace that does not exist was accepted"
else
  echo "  missing namespace: ${OUT}"
  case "${OUT}" in *NotFound*|*"not found"*)
    report PASS "the namespace is a prerequisite: a dry run into a missing one is rejected" ;;
  *) report FAIL "a dry run into a missing namespace failed, but not as NotFound" ;; esac
fi
# The Workflow CRD's schema is what the dry run checks a Workflow against.
"${PYTHON_BIN}" - "${PROBE_DOC}" "${WORK}/bogus.yaml" <<'PY'
import sys, yaml
wf = yaml.safe_load(open(sys.argv[1], encoding="utf-8"))
wf["spec"]["templates"][0]["notAField"] = True
open(sys.argv[2], "w").write(yaml.safe_dump(wf))
PY
OUT="$(kubectl create --dry-run=server -n "${NS}" -f "${WORK}/bogus.yaml" 2>&1)"
echo "  unknown field: ${OUT}"
if [[ "${OUT}" == *'unknown field "spec.templates[0].notAField"'* ]]; then
  report PASS "the dry run checks Workflow fields against the CRD schema"
else
  report FAIL "expected the dry run to reject spec.templates[0].notAField as an unknown field"
fi
echo

: >"${WORK}/tally"
for plan in "${PLANS}"/*.yaml; do
  name="$(basename "${plan}")"
  for mode in ${MODES}; do
    out="${WORK}/${name%.yaml}/${mode}"
    mkdir -p "$(dirname "${out}")"
    if ! render "${mode}" "${plan}" "${out}"; then
      if [ "${name}" = "${DENIED_PLAN}" ] && denied_by_policy "${out}.err"; then
        echo "${mode} denied-by-policy" >>"${WORK}/tally"
      else
        sed 's/^/  /' "${out}.err"
        report FAIL "${name} ${mode}: render failed"
      fi
      continue
    fi
    [ "${name}" = "${DENIED_PLAN}" ] && report FAIL "${name} ${mode}: rendered, but the policy gate should deny it"
    split_docs "${out}" "${out}.docs"
    for doc in "${out}.docs"/*.yaml; do
      [ -f "${doc}" ] || continue
      kind="$(basename "${doc}" .yaml)"; kind="${kind#*-}"
      if OUT="$(kubectl create --dry-run=server -n "${NS}" -f "${doc}" -o name 2>&1)"; then
        echo "${mode} ${kind} accepted" >>"${WORK}/tally"
      else
        echo "${mode} ${kind} rejected" >>"${WORK}/tally"
        report FAIL "${name} ${mode} ${kind}: ${OUT}"
      fi
    done
  done
done

echo "=== documents per render mode and kind ==="
sort "${WORK}/tally" | uniq -c | sed 's/^ */  /'
ACCEPTED="$(grep -c ' accepted$' "${WORK}/tally")"
REJECTED="$(grep -c ' rejected$' "${WORK}/tally")"
if [ "${REJECTED}" -eq 0 ] && [ "${ACCEPTED}" -gt 0 ]; then
  report PASS "all ${ACCEPTED} rendered documents accepted by the API server (dry run)"
else
  report FAIL "${REJECTED} of $((ACCEPTED + REJECTED)) rendered documents rejected"
fi
DENIED="$(grep -c ' denied-by-policy$' "${WORK}/tally")"
if [ "${DENIED}" -eq "$(echo ${MODES} | wc -w)" ]; then
  report PASS "${DENIED_PLAN}: denied by the policy gate in every mode, nothing to send"
else
  report FAIL "${DENIED_PLAN}: denied in ${DENIED} modes, expected all"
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
