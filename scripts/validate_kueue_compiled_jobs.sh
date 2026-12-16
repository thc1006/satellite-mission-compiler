#!/usr/bin/env bash
# validate_kueue_compiled_jobs.sh -- every plan's render-kueue Jobs, created one at a time,
# are admitted by Kueue and charged what they request; the plan the policy denies renders
# nothing. Needs Kueue's dra.gpu.nvidia.com mapping and a free GPU; changes no cluster
# configuration. The sample images do not exist, so admission is what is checked.
set -uo pipefail

PYTHON_BIN="${PYTHON_BIN:-python3}"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
PLANS="${HERE}/configs/mission_plans"
DENIED_PLAN=demo_gpu_no_fallback.yaml
RUN_ID="r$(date +%s)$$"
NS="compiled-jobs-${RUN_ID}"
CQ="compiled-jobs-cq-${RUN_ID}"
FLAVOR="compiled-jobs-flavor-${RUN_ID}"
LQ=compiled-jobs-lq
WORK="$(mktemp -d)"
PASS=0
FAIL=0
CLEANED=0
CLEANUP_FAILED=0

report() {
  if [ "$1" = PASS ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi
  printf '%s: %s\n' "$1" "$2"
}

# Signals are ignored from here on, and the cluster-scoped deletes go out before
# the namespace wait, so a later signal or the runner's SIGKILL cannot skip them.
cleanup() {
  trap '' INT TERM HUP
  [ "${CLEANED}" -eq 0 ] || return 0
  CLEANED=1
  kubectl delete clusterqueue "${CQ}" --ignore-not-found --wait=false >/dev/null 2>&1
  kubectl delete resourceflavor "${FLAVOR}" --ignore-not-found --wait=false >/dev/null 2>&1
  kubectl delete namespace "${NS}" --ignore-not-found --wait=true --timeout=180s >/dev/null 2>&1
  kubectl wait --for=delete "clusterqueue/${CQ}" "resourceflavor/${FLAVOR}" --timeout=60s >/dev/null 2>&1
  rm -rf "${WORK}"
  local left
  if ! left="$(kubectl get "namespace/${NS}" "clusterqueue/${CQ}" "resourceflavor/${FLAVOR}" --ignore-not-found -o name 2>/dev/null)"; then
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
        print("names " + str(r["engine"]) if r.get("engine") else "does not name an engine")
        sys.exit(0)
sys.exit(1)' "$1"
}

# Splits a rendered file into $2/claims.yaml and one $2/job-N.yaml per Job.
split_render() {
  "${PYTHON_BIN}" - "$1" "$2" <<'PY'
import pathlib, sys, yaml
out = pathlib.Path(sys.argv[2]); out.mkdir(parents=True, exist_ok=True)
docs = [d for d in yaml.safe_load_all(open(sys.argv[1], encoding="utf-8")) if d]
claims = [d for d in docs if d["kind"] != "Job"]
(out / "claims.yaml").write_text(yaml.safe_dump_all(claims, sort_keys=False) if claims else "")
for i, job in enumerate(d for d in docs if d["kind"] == "Job"):
    (out / f"job-{i}.yaml").write_text(yaml.safe_dump(job, sort_keys=False))
PY
}

# What the Workload should be charged, from the Job, against what it was: one line,
# "ok ..." or "bad ...". $1 the Job file, $2 the Workload JSON.
compare_charge() {
  "${PYTHON_BIN}" - "$1" "$2" <<'PY'
import json, sys, yaml
job = yaml.safe_load(open(sys.argv[1], encoding="utf-8"))
pod = job["spec"]["template"]["spec"]
want = {}
for c in pod["containers"]:
    for name, value in (c.get("resources", {}).get("requests") or {}).items():
        want[name] = str(value)
if pod.get("resourceClaims"):
    want["dra.gpu.nvidia.com"] = "1"
wl = json.load(open(sys.argv[2], encoding="utf-8"))
psa = ((wl.get("status", {}).get("admission") or {}).get("podSetAssignments") or [{}])[0]
got = {k: str(v) for k, v in (psa.get("resourceUsage") or {}).items()}
text = " ".join(f"{k}={got[k]}" for k in sorted(got)) or "nothing"
print(("ok " if got == want else "bad ") + text +
      ("" if got == want else " (expected " + " ".join(f"{k}={want[k]}" for k in sorted(want)) + ")"))
PY
}

# The Pod's phase and, if a container is waiting, why. Polled briefly: the Pod is
# created only after admission.
pod_state() {
  local state=""
  for _ in $(seq 1 15); do
    state="$(kubectl get pods -n "${NS}" -l "batch.kubernetes.io/job-name=$1" -o jsonpath='{.items[0].status.phase} {.items[0].status.containerStatuses[0].state.waiting.reason}{.items[0].status.conditions[?(@.type=="PodScheduled")].reason}' 2>/dev/null)"
    case "${state}" in *ErrImagePull*|*ImagePullBackOff*|Running*|Succeeded*|Failed*|*Unschedulable*) break ;; esac
    sleep 2
  done
  echo "${state:-no pod}"
}

INPUTS=("${PLANS}"/*.yaml "${HERE}/scripts/experiment_env.py")
echo "=== run ${RUN_ID} ==="
echo "  namespace=${NS} clusterQueue=${CQ}"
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

echo "=== preconditions ==="
PRE_OK=1
kubectl get deviceclass gpu.nvidia.com >/dev/null 2>&1 || { echo "  no DeviceClass gpu.nvidia.com"; PRE_OK=0; }
MAPPED="$(kubectl get configmap -n kueue-system kueue-manager-config \
  -o jsonpath='{.data.controller_manager_config\.yaml}' 2>/dev/null \
  | "${PYTHON_BIN}" -c 'import sys, yaml
c = yaml.safe_load(sys.stdin) or {}
m = (c.get("resources") or {}).get("deviceClassMappings") or []
print(" ".join(x["name"] + "=" + ",".join(x["deviceClassNames"]) for x in m))' 2>/dev/null)"
case " ${MAPPED} " in *" dra.gpu.nvidia.com=gpu.nvidia.com "*) ;; *) echo "  no dra.gpu.nvidia.com mapping"; PRE_OK=0 ;; esac
HELD="$(kubectl get resourceclaims -A -o jsonpath='{range .items[*]}{range .status.allocation.devices.results[*]}{.driver}{"\n"}{end}{end}' 2>/dev/null)"
for driver in gpu.nvidia.com dra.cpu; do
  n="$(printf '%s\n' "${HELD}" | grep -c "^${driver}\$")"
  echo "  ${driver} claims already allocated: ${n}"
  [ "${n}" -eq 0 ] || PRE_OK=0
done
command -v opa >/dev/null 2>&1 || { echo "  no opa on PATH (the policy gate needs it)"; PRE_OK=0; }
if [ "${PRE_OK}" -ne 1 ]; then
  report FAIL "preconditions not met; nothing was run"
  echo "PASS: ${PASS}  FAIL: ${FAIL}"
  echo "RESULT: FAIL"
  exit 1
fi
echo

kubectl apply -f - >/dev/null <<EOF || { report FAIL "creating the queue"; echo "RESULT: FAIL"; exit 1; }
apiVersion: v1
kind: Namespace
metadata:
  name: ${NS}
---
apiVersion: kueue.x-k8s.io/v1beta2
kind: ResourceFlavor
metadata:
  name: ${FLAVOR}
---
apiVersion: kueue.x-k8s.io/v1beta2
kind: ClusterQueue
metadata:
  name: ${CQ}
spec:
  namespaceSelector: {}
  resourceGroups:
  - coveredResources: ["cpu", "memory", "dra.gpu.nvidia.com", "xilinx.com/fpga"]
    flavors:
    - name: ${FLAVOR}
      resources:
      - {name: cpu, nominalQuota: "8"}
      - {name: memory, nominalQuota: 16Gi}
      - {name: dra.gpu.nvidia.com, nominalQuota: "1"}
      - {name: xilinx.com/fpga, nominalQuota: "1"}
---
apiVersion: kueue.x-k8s.io/v1beta2
kind: LocalQueue
metadata:
  name: ${LQ}
  namespace: ${NS}
spec:
  clusterQueue: ${CQ}
EOF

for plan in "${PLANS}"/*.yaml; do
  name="$(basename "${plan}")"
  echo "=== ${name} ==="
  out="${WORK}/${name%.yaml}"
  if ! PYTHONPATH="${HERE}/src" "${PYTHON_BIN}" -m orbital_mission_compiler.cli render-kueue \
      --input "${plan}" --output-dir "${out}/render" --namespace "${NS}" --queue "${LQ}" \
      --policy-engine opa >/dev/null 2>"${out}.err"; then
    if [ "${name}" = "${DENIED_PLAN}" ] && named="$(denied_by_policy "${out}.err")" \
       && ! ls "${out}"/render/*.yaml >/dev/null 2>&1; then
      echo "  engine: opa (--policy-engine opa); the denial report ${named}"
      report PASS "${name}: denied by the policy gate, nothing rendered"
    else
      sed 's/^/  /' "${out}.err"
      report FAIL "${name}: render-kueue failed"
    fi
    continue
  fi
  if [ "${name}" = "${DENIED_PLAN}" ]; then
    report FAIL "${name}: rendered, but the policy gate should deny it"
    continue
  fi
  for rendered in "${out}"/render/*.yaml; do
    parts="${out}/$(basename "${rendered}" .yaml)"
    split_render "${rendered}" "${parts}"
    [ -s "${parts}/claims.yaml" ] && kubectl apply -n "${NS}" -f "${parts}/claims.yaml" >/dev/null
    for jobfile in "${parts}"/job-*.yaml; do
      job="$(kubectl create -n "${NS}" -f "${jobfile}" -o jsonpath='{.metadata.name}' 2>"${WORK}/create.err")"
      if [ -z "${job}" ]; then
        sed 's/^/  /' "${WORK}/create.err"
        report FAIL "${name}: could not create the Job in $(basename "${rendered}")"
        continue
      fi
      uid="$(kubectl get job "${job}" -n "${NS}" -o jsonpath='{.metadata.uid}')"
      admitted=""
      for _ in $(seq 1 30); do
        admitted="$(kubectl get workloads -n "${NS}" -l "kueue.x-k8s.io/job-uid=${uid}" \
          -o jsonpath='{.items[0].status.conditions[?(@.type=="Admitted")].status}' 2>/dev/null)"
        [ "${admitted}" = True ] && break
        sleep 2
      done
      kubectl get workloads -n "${NS}" -l "kueue.x-k8s.io/job-uid=${uid}" -o jsonpath='{.items[0]}' \
        >"${WORK}/wl.json" 2>/dev/null
      charge="$(compare_charge "${jobfile}" "${WORK}/wl.json")"
      image="$(kubectl get job "${job}" -n "${NS}" -o jsonpath='{.spec.template.spec.containers[0].image}')"
      echo "  ${job}: Admitted=${admitted:-unknown}, charged ${charge#* }"
      echo "    image ${image}; pod: $(pod_state "${job}")"
      if [ "${admitted}" = True ] && [ "${charge%% *}" = ok ]; then
        report PASS "${name}: ${job} admitted and charged what it requests"
      else
        kubectl get workloads -n "${NS}" -l "kueue.x-k8s.io/job-uid=${uid}" \
          -o jsonpath='{range .items[*].status.conditions[*]}    {.type}={.status} {.reason}: {.message}{"\n"}{end}' 2>/dev/null
        report FAIL "${name}: ${job} expected Admitted and charged what it requests"
      fi
      kubectl delete job "${job}" -n "${NS}" --cascade=foreground --wait=true --timeout=120s >/dev/null 2>&1
      kubectl wait --for=delete pods -n "${NS}" -l "batch.kubernetes.io/job-name=${job}" --timeout=120s >/dev/null 2>&1
    done
    [ -s "${parts}/claims.yaml" ] && kubectl delete -n "${NS}" -f "${parts}/claims.yaml" --ignore-not-found >/dev/null
  done
done

cleanup
echo
echo "PASS: ${PASS}  FAIL: ${FAIL}"
if [ "${FAIL}" -ne 0 ]; then echo "RESULT: FAIL"; exit 1; fi
if [ "${CLEANUP_FAILED}" -ne 0 ]; then
  echo "RESULT: PASS, CLEANUP FAILED -- objects from this run may remain"; exit 3
fi
echo "RESULT: PASS"
exit 0
