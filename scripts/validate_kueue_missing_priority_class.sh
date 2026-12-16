#!/usr/bin/env bash
# validate_kueue_missing_priority_class.sh -- a CPU-only Job whose kueue.x-k8s.io/priority-class
# names a WorkloadPriorityClass that does not exist: no Workload and the Job stays suspended for
# OBSERVE s; once the class is created, a Workload within LIMIT s, then admission. REPS rounds
# (default 3) under run-specific names; deletes on exit only what this run created.
set -uo pipefail

PYTHON_BIN="${PYTHON_BIN:-python3}"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
REPS="${REPS:-3}"
OBSERVE="${OBSERVE:-90}"
# Seconds between the class's and the Workload's creationTimestamp, which have one-second
# resolution, so a pass means the Workload came less than LIMIT + 1 s after the class.
LIMIT=2
WAIT_MAX=120
RUN_ID="r$(date +%s)$$"
NS="wpc-${RUN_ID}"
FLAVOR="wpc-flavor-${RUN_ID}"
CQ="wpc-cq-${RUN_ID}"
LQ="wpc-lq"
CLASSES=""
PASS=0
FAIL=0
CLEANED=0
CLEANUP_FAILED=0
DELAYS=""

case "${REPS}${OBSERVE}" in
  *[!0-9]*) echo "REPS and OBSERVE must be positive integers" >&2; echo "RESULT: FAIL"; exit 2 ;;
esac
if [ "${REPS}" -lt 1 ] || [ "${OBSERVE}" -lt 1 ]; then
  echo "REPS and OBSERVE must be positive integers" >&2; echo "RESULT: FAIL"; exit 2
fi
# Kueue retries the classless Job with a per-item backoff (5 ms doubling, at most 1000 s a
# step): about 20, 41, 82, 164, 328 and 655 s after it is created. A retry in the seconds after
# the class could produce the Workload too, so OBSERVE must keep every retry out of them.
RETRY="$("${PYTHON_BIN}" -c 'import sys
observe, limit = int(sys.argv[1]), int(sys.argv[2])
t, d = 0.0, 0.005
while t < observe + limit + 20:
    t, d = t + d, min(d * 2, 1000.0)
    if observe - 2 <= t <= observe + limit + 15:
        print(f"{t:.0f}")
        break' "${OBSERVE}" "${LIMIT}")"
if [ -n "${RETRY}" ]; then
  echo "OBSERVE=${OBSERVE} puts Kueue's retry at about ${RETRY} s in the window after the class" >&2
  echo "RESULT: FAIL"; exit 2
fi
WORK="$(mktemp -d)"

report() {
  if [ "$1" = PASS ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi
  printf '%s: %s\n' "$1" "$2"
}

# UTC now with microseconds; date's %N is GNU-only.
ts() {
  "${PYTHON_BIN}" -c 'from datetime import datetime, timezone
print(datetime.now(timezone.utc).isoformat(timespec="microseconds").replace("+00:00", "Z"))'
}

# Signals are ignored from here on, and every delete (cluster-scoped first) is sent before
# any wait. Kueue keeps the ClusterQueue until no Workload in it holds quota.
cleanup() {
  trap '' PIPE INT TERM HUP
  [ "${CLEANED}" -eq 0 ] || return 0
  CLEANED=1
  local c objs=() left
  for c in ${CLASSES}; do objs+=("workloadpriorityclass/${c}"); done
  objs+=("clusterqueue/${CQ}" "resourceflavor/${FLAVOR}")
  kubectl delete "${objs[@]}" --ignore-not-found --wait=false >/dev/null 2>&1
  kubectl delete namespace "${NS}" --ignore-not-found --wait=false >/dev/null 2>&1
  kubectl wait --for=delete "namespace/${NS}" --timeout=180s >/dev/null 2>&1
  kubectl wait --for=delete "${objs[@]}" --timeout=60s >/dev/null 2>&1
  rm -rf "${WORK}"
  if ! left="$(kubectl get "namespace/${NS}" "${objs[@]}" --ignore-not-found -o name 2>/dev/null)"; then
    CLEANUP_FAILED=1
    echo "cleanup: could not check what run ${RUN_ID} left behind" >&2
  elif [ -n "${left}" ]; then
    CLEANUP_FAILED=1
    echo "cleanup: still present: $(printf '%s' "${left}" | tr '\n' ' ')" >&2
  else
    echo "  cleanup: none left of namespace/${NS} ${objs[*]}"
  fi
}
trap cleanup EXIT
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM
trap 'cleanup; exit 129' HUP

# $1 a job UID: the Workload's name, empty when there is none; fails when it cannot be read.
workload_of() {
  kubectl get workloads -n "${NS}" -l "kueue.x-k8s.io/job-uid=$1" \
    -o jsonpath='{.items[*].metadata.name}' 2>/dev/null
}

# Seconds from $1 to $2, two RFC 3339 times; empty when either does not parse.
seconds_between() {
  "${PYTHON_BIN}" -c 'import sys
from datetime import datetime
a, b = (datetime.fromisoformat(t.replace("Z", "+00:00")) for t in sys.argv[1:3])
print(f"{(b - a).total_seconds():g}")' "$1" "$2" 2>/dev/null
}

loaded_gates() {
  local line
  line="$(kubectl logs -n kueue-system deploy/kueue-controller-manager 2>/dev/null \
    | grep -m1 '"Loaded feature gates"')"
  [ -n "${line}" ] || { echo "unknown (no \"Loaded feature gates\" line in the controller log)"; return; }
  printf '%s' "${line}" | "${PYTHON_BIN}" -c 'import json, sys
k = "JobsWatchWorkloadPriorityClasses"
gates = json.load(sys.stdin)["featureGates"]
print(f"{k}={gates.get(k)}")' 2>/dev/null \
    || echo "unknown (unparseable log line)"
}

INPUTS=("${HERE}/scripts/experiment_env.py")
echo "=== run ${RUN_ID} ==="
echo "  namespace=${NS} clusterQueue=${CQ} reps=${REPS} observe=${OBSERVE}s limit=${LIMIT}s"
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
echo "  kueue gates    : $(loaded_gates)"
echo

echo "=== preconditions ==="
PRE_OK=1
for crd in workloadpriorityclasses workloads clusterqueues localqueues resourceflavors; do
  kubectl get crd "${crd}.kueue.x-k8s.io" >/dev/null 2>&1 || { echo "  no CRD ${crd}.kueue.x-k8s.io"; PRE_OK=0; }
done
READY="$(kubectl get deployment -n kueue-system kueue-controller-manager -o jsonpath='{.status.availableReplicas}' 2>/dev/null)"
echo "  kueue-controller-manager available replicas: ${READY:-none}"
[ "${READY:-0}" -ge 1 ] 2>/dev/null || PRE_OK=0
if [ "${PRE_OK}" -ne 1 ]; then
  report FAIL "preconditions not met; nothing was run"
  echo "PASS: ${PASS}  FAIL: ${FAIL}"
  echo "RESULT: FAIL"
  exit 1
fi
echo

echo "=== setup $(ts) ==="
if ! kubectl create -f - >/dev/null 2>"${WORK}/setup.err" <<EOF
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
  namespaceSelector:
    matchLabels:
      kubernetes.io/metadata.name: ${NS}
  resourceGroups:
  - coveredResources: ["cpu", "memory"]
    flavors:
    - name: ${FLAVOR}
      resources:
      - name: cpu
        nominalQuota: "1"
      - name: memory
        nominalQuota: 1Gi
---
apiVersion: kueue.x-k8s.io/v1beta2
kind: LocalQueue
metadata:
  name: ${LQ}
  namespace: ${NS}
spec:
  clusterQueue: ${CQ}
EOF
then
  sed 's/^/  /' "${WORK}/setup.err"
  report FAIL "could not create the namespace and queues"
  echo "PASS: ${PASS}  FAIL: ${FAIL}"
  echo "RESULT: FAIL"
  exit 1
fi
if ! kubectl wait --for=condition=Active "clusterqueue/${CQ}" --timeout=60s >/dev/null 2>&1; then
  report FAIL "ClusterQueue ${CQ} not Active after 60s"
  echo "PASS: ${PASS}  FAIL: ${FAIL}"
  echo "RESULT: FAIL"
  exit 1
fi
echo "  created namespace/${NS} resourceflavor/${FLAVOR} clusterqueue/${CQ} localqueue/${LQ}"
echo

for round in $(seq 1 "${REPS}"); do
  JOB="wpc-job-${round}"
  CLASS="wpc-class-${RUN_ID}-${round}"
  echo "=== round ${round}/${REPS}: Job ${JOB} names ${CLASS}, which does not exist $(ts) ==="
  # A class that already exists never enters CLASSES, so cleanup cannot delete it.
  if ! before="$(kubectl get workloadpriorityclass "${CLASS}" --ignore-not-found -o name 2>&1)"; then
    report FAIL "round ${round}: could not read ${CLASS}: ${before}"; continue
  elif [ -n "${before}" ]; then
    report FAIL "round ${round}: ${CLASS} already exists"; continue
  fi
  JOB_CREATED="$(ts)"
  if ! JOB_UID="$(kubectl create -f - -o jsonpath='{.metadata.uid}' 2>"${WORK}/job.err" <<EOF
apiVersion: batch/v1
kind: Job
metadata:
  name: ${JOB}
  namespace: ${NS}
  labels:
    kueue.x-k8s.io/queue-name: ${LQ}
    kueue.x-k8s.io/priority-class: ${CLASS}
spec:
  suspend: true
  backoffLimit: 0
  template:
    spec:
      restartPolicy: Never
      containers:
      - name: c
        image: busybox:1.36
        command: ["sh", "-c", "echo ok"]
        resources:
          requests:
            cpu: 10m
            memory: 16Mi
EOF
  )" || [ -z "${JOB_UID}" ]; then
    sed 's/^/  /' "${WORK}/job.err"
    report FAIL "round ${round}: kubectl create of the Job failed"; continue
  fi
  report PASS "round ${round}: the API server accepted the Job (uid ${JOB_UID})"

  seen="" unreadable=0 unsuspended="" last=""
  end=$((SECONDS + OBSERVE))
  while [ "${SECONDS}" -lt "${end}" ]; do
    if ! wl="$(workload_of "${JOB_UID}")"; then unreadable=$((unreadable + 1)); wl="(unreadable)"; fi
    [ "${wl}" = "(unreadable)" ] || [ -z "${wl}" ] || seen="${wl}"
    suspend="$(kubectl get job "${JOB}" -n "${NS}" -o jsonpath='{.spec.suspend}' 2>/dev/null || echo unreadable)"
    [ "${suspend}" = true ] || unsuspended="${suspend:-empty}"
    if [ "${wl}/${suspend}" != "${last}" ]; then
      echo "  $(ts) workload: [${wl}] job suspend=${suspend}"
      last="${wl}/${suspend}"
    fi
    sleep 2
  done
  EVENTS="$(kubectl get events -n "${NS}" \
    --field-selector "involvedObject.name=${JOB},reason=WorkloadPriorityClassNotFound" \
    -o jsonpath='{range .items[*]}{.type} {.reason}: {.message}{"\n"}{end}' 2>/dev/null)"
  printf '%s\n' "${EVENTS:-(no WorkloadPriorityClassNotFound event)}" | sort -u | sed 's/^/  event: /'
  RETRIES="$(kubectl logs -n kueue-system deploy/kueue-controller-manager --since-time="${JOB_CREATED%.*}Z" 2>/dev/null \
    | grep -F "\"namespace\":\"${NS}\",\"name\":\"${JOB}\"" | grep -F '"msg":"Reconciler error"' \
    | grep -c 'not found')"
  echo "  kueue reconciler errors for ${JOB} while the class was missing: ${RETRIES}"
  if [ -z "${seen}" ] && [ "${unreadable}" -eq 0 ] && [ -z "${unsuspended}" ] \
     && printf '%s\n' "${EVENTS}" | grep -q "^Warning WorkloadPriorityClassNotFound: .*\"${CLASS}\""; then
    report PASS "round ${round}: no Workload for ${OBSERVE}s, Job suspended, WorkloadPriorityClassNotFound recorded"
  else
    report FAIL "round ${round}: expected no Workload, suspend=true and a WorkloadPriorityClassNotFound event for ${OBSERVE}s (workload ${seen:-none}, ${unreadable} unreadable polls, suspend ${unsuspended:-true})"
  fi

  BEFORE="$(ts)"
  echo "  ${BEFORE} creating ${CLASS}"
  CLASSES="${CLASSES} ${CLASS}"
  if ! CLASS_CREATED="$(kubectl create -f - -o jsonpath='{.metadata.creationTimestamp}' 2>"${WORK}/class.err" <<EOF
apiVersion: kueue.x-k8s.io/v1beta2
kind: WorkloadPriorityClass
metadata:
  name: ${CLASS}
value: 100
EOF
  )" || [ -z "${CLASS_CREATED}" ]; then
    sed 's/^/  /' "${WORK}/class.err"
    report FAIL "round ${round}: could not create ${CLASS}"; continue
  fi
  wl="" admitted="" polled=""
  end=$((SECONDS + WAIT_MAX))
  while [ "${SECONDS}" -lt "${end}" ]; do
    wl="$(workload_of "${JOB_UID}")" || wl=""
    if [ -n "${wl}" ]; then
      [ -n "${polled}" ] || polled="$(seconds_between "${BEFORE}" "$(ts)")"
      admitted="$(kubectl get workload "${wl}" -n "${NS}" -o jsonpath='{.status.conditions[?(@.type=="Admitted")].status}' 2>/dev/null)"
      [ "${admitted}" = True ] && break
    fi
    sleep 0.2
  done
  if [ -z "${wl}" ]; then
    report FAIL "round ${round}: no Workload within ${WAIT_MAX}s of creating ${CLASS}"; continue
  fi
  WL="$(kubectl get workload "${wl}" -n "${NS}" -o jsonpath='{.metadata.creationTimestamp} {.spec.priority} {.spec.priorityClassRef.name}' 2>/dev/null)"
  read -r WL_CREATED WL_PRIORITY WL_CLASS <<<"${WL}"
  DELAY="$(seconds_between "${CLASS_CREATED}" "${WL_CREATED:-}")"
  # Kueue's events carry a microsecond eventTime, read by the controller's clock.
  EVENT="$(kubectl get events -n "${NS}" --field-selector "involvedObject.name=${JOB},reason=CreatedWorkload" \
    -o jsonpath='{.items[0].eventTime}' 2>/dev/null)"
  echo "  class created ${CLASS_CREATED}, Workload ${wl} created ${WL_CREATED:-unknown} (${DELAY:-?} s, server clock)"
  echo "  CreatedWorkload event ${EVENT:-not found} by the controller's clock," \
    "$(seconds_between "${BEFORE}" "${EVENT:-}" || echo ?) s after this host's clock read before the create;" \
    "Workload first listed ${polled:-?} s after that read"
  echo "  priority ${WL_PRIORITY:-none} from ${WL_CLASS:-none}, Admitted=${admitted:-none}"
  DELAYS="${DELAYS} ${DELAY:-?}"
  if [ -n "${DELAY}" ] && "${PYTHON_BIN}" -c "import sys; sys.exit(not 0 <= ${DELAY} <= ${LIMIT})" \
     && [ "${admitted}" = True ] && [ "${WL_CLASS:-}" = "${CLASS}" ] && [ "${WL_PRIORITY:-}" = 100 ]; then
    report PASS "round ${round}: Workload ${DELAY}s after the class, priority 100 from it, admitted"
  else
    report FAIL "round ${round}: expected a Workload within ${LIMIT}s of the class, priority 100 from ${CLASS}, admitted"
  fi
  kubectl delete job "${JOB}" -n "${NS}" --cascade=foreground --wait=true --timeout=120s >/dev/null 2>&1
  echo
done

echo "=== summary ==="
echo "  Workload after the class, server clock (s):${DELAYS:- none}"
cleanup
echo
echo "PASS: ${PASS}  FAIL: ${FAIL}"
if [ "${FAIL}" -ne 0 ]; then echo "RESULT: FAIL"; exit 1; fi
if [ "${CLEANUP_FAILED}" -ne 0 ]; then
  echo "RESULT: PASS, CLEANUP FAILED -- objects from this run may remain"; exit 3
fi
echo "RESULT: PASS"
exit 0
