#!/usr/bin/env bash
# validate_dra_unified.sh -- the dra-unified demos as one run with a verdict: a
# dra.cpu quota cascade (demo 1), firstAvailable falling back to CPU under the
# scheduler (2) and refused by Kueue (3), then the same for the compiler's
# --dra-fallback output. Needs a free GPU, dra-driver-cpu (grouped) and Kueue
# deviceClassMappings for both classes; changes no cluster configuration.
set -uo pipefail

PYTHON_BIN="${PYTHON_BIN:-python3}"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
SRC="${HERE}/manifests/k8s/kueue/dra-unified"
PLAN="${HERE}/configs/mission_plans/demo_gpu_fallback_fixed.yaml"
RUN_ID="r$(date +%s)$$"
NS="dra-unified-${RUN_ID}"
CQ="dra-unified-cq-${RUN_ID}"
FLAVOR="dra-unified-flavor-${RUN_ID}"
WORK="$(mktemp -d)"
PASS=0
FAIL=0
CLEANED=0
CLEANUP_FAILED=0

report() {
  if [ "$1" = PASS ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi
  printf '%s: %s\n' "$1" "$2"
}

# Signals are ignored from here on, and every delete is sent before any wait, so
# neither a second Ctrl-C nor the runner's SIGKILL can leave an object unrequested.
# Kueue keeps the ClusterQueue until no Workload in it holds quota.
cleanup() {
  trap '' INT TERM HUP
  [ "${CLEANED}" -eq 0 ] || return 0
  CLEANED=1
  kubectl delete clusterqueue "${CQ}" --ignore-not-found --wait=false >/dev/null 2>&1
  kubectl delete resourceflavor "${FLAVOR}" --ignore-not-found --wait=false >/dev/null 2>&1
  kubectl delete namespace "${NS}" --ignore-not-found --timeout=180s >/dev/null 2>&1
  kubectl wait --for=delete "clusterqueue/${CQ}" "resourceflavor/${FLAVOR}" --timeout=60s >/dev/null 2>&1
  rm -rf "${WORK}"
  local left
  if ! left="$(kubectl get "namespace/${NS}" "clusterqueue/${CQ}" "resourceflavor/${FLAVOR}" \
      --ignore-not-found -o name 2>/dev/null)"; then
    CLEANUP_FAILED=1
    echo "cleanup: could not check what run ${RUN_ID} left behind" >&2
  elif [ -n "${left}" ]; then
    CLEANUP_FAILED=1
    echo "cleanup: still present: $(printf '%s' "${left}" | tr '\n' ' ')" >&2
  fi
}
trap cleanup EXIT
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM
trap 'cleanup; exit 129' HUP

# The manifests with this run's names. Only whole values are replaced, so the
# Job and template names that merely start with "dra-unified" keep theirs.
render() {
  sed -E \
    -e "s/^([[:space:]]*)namespace: dra-unified\$/\1namespace: ${NS}/" \
    -e "s/^([[:space:]]*)name: dra-unified\$/\1name: ${NS}/" \
    -e "s/dra-unified-cq\$/${CQ}/" \
    -e "s/dra-unified-flavor\$/${FLAVOR}/" \
    "${SRC}/$1"
}

# One file per document, named kind-name.yaml, so objects can be created in turn.
split_docs() {
  "${PYTHON_BIN}" - "$1" "$2" <<'PY'
import sys, pathlib, yaml
out = pathlib.Path(sys.argv[2]); out.mkdir(parents=True, exist_ok=True)
for d in yaml.safe_load_all(open(sys.argv[1], encoding="utf-8")):
    if d:
        name = d["metadata"].get("name") or d["metadata"]["generateName"].rstrip("-")
        (out / f"{d['kind'].lower()}-{name}.yaml").write_text(yaml.safe_dump(d, sort_keys=False))
PY
}

# Driver, request and device a Pod's claim was allocated, as driver request device.
pod_allocation() {
  local claim
  claim="$(kubectl get pod "$1" -n "${NS}" -o jsonpath='{.status.resourceClaimStatuses[0].resourceClaimName}' 2>/dev/null)"
  kubectl get resourceclaim "${claim}" -n "${NS}" \
    -o jsonpath='{range .status.allocation.devices.results[*]}{.driver} {.request} {.device}{end}' 2>/dev/null
}

# Demo 2's check, for any template: pod a gets a GPU, then pod b a dra.cpu device.
fallback_pair() {
  local label="$1" template="$2" a="$3" b="$4" pod got_a got_b
  for pod in "${a}" "${b}"; do
    kubectl create -n "${NS}" -f - >/dev/null <<EOF
apiVersion: v1
kind: Pod
metadata:
  name: ${pod}
spec:
  restartPolicy: Never
  containers:
  - name: c
    image: registry.k8s.io/e2e-test-images/agnhost:2.53
    command: ["sleep", "600"]
    resources:
      claims:
      - name: compute
  resourceClaims:
  - name: compute
    resourceClaimTemplateName: ${template}
EOF
    kubectl wait --for=condition=Ready "pod/${pod}" -n "${NS}" --timeout=180s >/dev/null 2>&1 \
      || echo "  ${pod} not Ready: $(kubectl get pod "${pod}" -n "${NS}" -o jsonpath='{.status.conditions[?(@.type=="PodScheduled")].message}' 2>/dev/null)"
  done
  got_a="$(pod_allocation "${a}")"
  got_b="$(pod_allocation "${b}")"
  echo "  ${a}: ${got_a:-not allocated}"
  echo "  ${b}: ${got_b:-not allocated}"
  if [ "${got_a%% *}" = gpu.nvidia.com ] && [ "${got_b%% *}" = dra.cpu ]; then
    report PASS "${label}: first Pod on the GPU, second fell back to dra.cpu"
  else
    report FAIL "${label}: expected the GPU then dra.cpu"
  fi
  kubectl delete pod "${a}" "${b}" -n "${NS}" --wait=true --timeout=120s >/dev/null 2>&1
}

INPUTS=("${SRC}"/0[1235]-*.yaml "${PLAN}" "${HERE}/scripts/experiment_env.py")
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
echo "  kube-apiserver : $(kubectl version -o json 2>/dev/null | "${PYTHON_BIN}" -c 'import json,sys; print(json.load(sys.stdin)["serverVersion"]["gitVersion"])' 2>/dev/null || echo unknown)"
echo "  nodes          : $(kubectl get nodes -o jsonpath='{range .items[*]}{.metadata.name}={.status.nodeInfo.kubeletVersion} {end}' 2>/dev/null || echo unknown)"
echo "  kueue image    : $(kubectl get deployment -n kueue-system kueue-controller-manager -o jsonpath='{.spec.template.spec.containers[?(@.name=="manager")].image}' 2>/dev/null || echo unknown)"
echo "  gpu driver     : $(kubectl get pods -A -l app.kubernetes.io/name=dra-driver-nvidia-gpu -o jsonpath='{.items[0].spec.containers[0].image}' 2>/dev/null || echo unknown)"
echo "  cpu driver     : $(kubectl get pods -A -l app.kubernetes.io/name=dra-driver-cpu -o jsonpath='{.items[0].spec.containers[0].image}' 2>/dev/null || echo unknown)"
echo "  devices        : $(kubectl get resourceslices -o jsonpath='{range .items[*]}{.spec.driver}:{range .spec.devices[*]}{.name},{end} {end}' 2>/dev/null || echo unknown)"
"${PYTHON_BIN}" "${HERE}/scripts/experiment_env.py" opa
echo

echo "=== preconditions ==="
PRE_OK=1
for class in gpu.nvidia.com dra.cpu; do
  if ! kubectl get deviceclass "${class}" >/dev/null 2>&1; then
    echo "  no DeviceClass ${class}"; PRE_OK=0
  fi
done
MAPPED="$(kubectl get configmap -n kueue-system kueue-manager-config \
  -o jsonpath='{.data.controller_manager_config\.yaml}' 2>/dev/null \
  | "${PYTHON_BIN}" -c 'import sys, yaml
c = yaml.safe_load(sys.stdin) or {}
m = (c.get("resources") or {}).get("deviceClassMappings") or []
print(" ".join(x["name"] + "=" + ",".join(x["deviceClassNames"]) for x in m))' 2>/dev/null)"
echo "  deviceClassMappings: ${MAPPED:-none read}"
case " ${MAPPED} " in *" dra.gpu.nvidia.com=gpu.nvidia.com "*) ;; *) PRE_OK=0 ;; esac
case " ${MAPPED} " in *" dra.cpu=dra.cpu "*) ;; *) PRE_OK=0 ;; esac
GPU_HELD="$(kubectl get resourceclaims -A -o jsonpath='{range .items[*]}{range .status.allocation.devices.results[*]}{.driver}{"\n"}{end}{end}' 2>/dev/null | grep -c '^gpu.nvidia.com$')"
echo "  GPU claims already allocated: ${GPU_HELD}"
[ "${GPU_HELD}" -eq 0 ] || PRE_OK=0
command -v opa >/dev/null 2>&1 || { echo "  no opa on PATH (the compiler needs it)"; PRE_OK=0; }
if [ "${PRE_OK}" -ne 1 ]; then
  report FAIL "preconditions not met; nothing was run"
  echo "PASS: ${PASS}  FAIL: ${FAIL}"
  echo "RESULT: FAIL"
  exit 1
fi
echo

for f in 01-namespace-and-queue.yaml 02-resourceclaimtemplates.yaml; do
  render "$f" | kubectl apply -f - >/dev/null || { report FAIL "applying $f"; exit 1; }
done

echo "=== demo 1: dra.cpu quota cascade ==="
render 03-jobs-exactly-cpu.yaml | kubectl create -f - >/dev/null
for j in dra-unified-cpu-job-1 dra-unified-cpu-job-2; do
  kubectl wait --for=condition=complete "job/${j}" -n "${NS}" --timeout=300s >/dev/null 2>&1 \
    || echo "  ${j} did not complete within 300s"
done
kubectl get workloads -n "${NS}" -o json | "${PYTHON_BIN}" -c '
import json, sys
jobs = {}
for w in json.load(sys.stdin)["items"]:
    job = w["metadata"]["ownerReferences"][0]["name"]
    adm = next((c["lastTransitionTime"] for c in w["status"].get("conditions", [])
                if c["type"] == "Admitted" and c["status"] == "True"), None)
    # An admitted Workload records what it was charged here, not in resourceRequests.
    use = (w["status"].get("admission") or {}).get("podSetAssignments", [{}])[0]
    jobs[job] = (adm, use.get("resourceUsage", {}).get("dra.cpu"))
for job, (adm, cpu) in sorted(jobs.items()):
    print(f"  {job}: admitted {adm}, dra.cpu request {cpu}")
' > "${WORK}/demo1.txt"
cat "${WORK}/demo1.txt"
FIRST_DONE="$(kubectl get jobs -n "${NS}" -o jsonpath='{range .items[*]}{.status.completionTime}{"\n"}{end}' | sort | head -1)"
SECOND_ADMITTED="$(sed -n 's/.*admitted \([^,]*\),.*/\1/p' "${WORK}/demo1.txt" | sort | tail -1)"
echo "  first completion ${FIRST_DONE:-none}; second admission ${SECOND_ADMITTED:-none}"
if [ "$(grep -c 'dra.cpu request 1$' "${WORK}/demo1.txt")" -eq 2 ] \
   && [ -n "${FIRST_DONE}" ] && [ -n "${SECOND_ADMITTED}" ] && [ "${SECOND_ADMITTED}" != None ] \
   && ! [[ "${SECOND_ADMITTED}" < "${FIRST_DONE}" ]]; then
  report PASS "demo 1: both Jobs counted dra.cpu=1 and the second was admitted after the first completed"
else
  report FAIL "demo 1: expected two dra.cpu=1 Workloads admitted one after the other"
fi
kubectl delete jobs --all -n "${NS}" --cascade=foreground --wait=true --timeout=120s >/dev/null 2>&1

echo "=== demo 2: firstAvailable under the scheduler ==="
fallback_pair "demo 2" accel-first-available accel-demo-1 accel-demo-2

echo "=== demo 3: firstAvailable under a Kueue queue ==="
D3_UID="$(render 05-firstavailable-job-kueue.yaml | kubectl create -f - -o jsonpath='{.metadata.uid}')"
sleep 30
D3="$(kubectl get workloads -n "${NS}" -l "kueue.x-k8s.io/job-uid=${D3_UID}" -o jsonpath='{range .items[*].status.conditions[*]}{.type}={.status} {.reason}: {.message}{"\n"}{end}' 2>/dev/null)"
printf '%s\n' "${D3}" | sed 's/^/  /'
# With KueueDRAIntegrationPrioritizedList Kueue names the alternative; without, "FirstAvailable".
if printf '%s\n' "${D3}" | grep -Eq '^QuotaReserved=False .*(alternative|FirstAvailable)' \
    && ! printf '%s\n' "${D3}" | grep -q '^Admitted=True'; then
  report PASS "demo 3: Kueue did not admit the firstAvailable Job after 30s"
else
  report FAIL "demo 3: expected QuotaReserved=False over the firstAvailable claim, and no admission"
fi
kubectl delete job dra-unified-firstavailable-job -n "${NS}" --cascade=foreground --wait=true --timeout=120s >/dev/null 2>&1

echo "=== compiler: render-kueue --dra-fallback on $(basename "${PLAN}") ==="
if PYTHONPATH="${HERE}/src" "${PYTHON_BIN}" -m orbital_mission_compiler.cli render-kueue \
    --input "${PLAN}" --output-dir "${WORK}/render" --dra-fallback \
    --namespace "${NS}" --queue dra-unified-lq --policy-engine opa >/dev/null 2>"${WORK}/render.err"; then
  split_docs "$(ls "${WORK}"/render/*-kueue.yaml)" "${WORK}/kueue"
  split_docs "$(ls "${WORK}"/render/*-scheduler-fallback.yaml)" "${WORK}/fallback"
  kubectl apply -n "${NS}" -f "${WORK}"/kueue/resourceclaimtemplate-*.yaml >/dev/null
  JOB="$(kubectl create -n "${NS}" -f "${WORK}"/kueue/job-*.yaml -o jsonpath='{.metadata.name}')"
  UID_="$(kubectl get job "${JOB}" -n "${NS}" -o jsonpath='{.metadata.uid}')"
  ADMITTED=""
  for _ in $(seq 1 30); do
    ADMITTED="$(kubectl get workloads -n "${NS}" -l "kueue.x-k8s.io/job-uid=${UID_}" \
      -o jsonpath='{.items[0].status.conditions[?(@.type=="Admitted")].status}' 2>/dev/null)"
    [ "${ADMITTED}" = True ] && break
    sleep 2
  done
  GPU_REQ="$(kubectl get workloads -n "${NS}" -l "kueue.x-k8s.io/job-uid=${UID_}" \
    -o jsonpath='{.items[0].status.admission.podSetAssignments[0].resourceUsage.dra\.gpu\.nvidia\.com}' 2>/dev/null)"
  echo "  Job ${JOB}: Admitted=${ADMITTED:-unknown}, dra.gpu.nvidia.com=${GPU_REQ:-none}"
  if [ "${ADMITTED}" = True ] && [ "${GPU_REQ}" = 1 ]; then
    report PASS "compiler: the Kueue Job was admitted on dra.gpu.nvidia.com=1"
  else
    report FAIL "compiler: expected the Kueue Job admitted on dra.gpu.nvidia.com=1"
  fi
  # Its image is a placeholder; the Job is removed so its pod releases the GPU.
  kubectl delete job "${JOB}" -n "${NS}" --cascade=foreground --wait=true --timeout=120s >/dev/null 2>&1
  kubectl apply -n "${NS}" -f "${WORK}"/fallback/resourceclaimtemplate-*.yaml >/dev/null
  TEMPLATE="$(basename "$(ls "${WORK}"/fallback/resourceclaimtemplate-*.yaml)" .yaml)"
  fallback_pair "compiler" "${TEMPLATE#resourceclaimtemplate-}" compiled-1 compiled-2
else
  sed 's/^/  /' "${WORK}/render.err"
  report FAIL "compiler: render-kueue failed"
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
