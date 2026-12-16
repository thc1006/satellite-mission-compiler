#!/usr/bin/env bash
# validate_dra_quota_cascade.sh -- dra-paper-test with a verdict: two Jobs the quota fits
# one at a time are admitted in turn, the second after the first completes (REPS rounds);
# with quota for both (control), at once. JOB_SOURCE: manifest (03-jobs.yaml), compiler
# (render-kueue Jobs, GPU) or library (render_kueue_job, 3 CPUs each). Needs a free GPU
# and Kueue's dra.gpu.nvidia.com mapping; changes no cluster configuration.
set -uo pipefail

PYTHON_BIN="${PYTHON_BIN:-python3}"
REPS="${REPS:-5}"
JOB_SOURCE="${JOB_SOURCE:-manifest}"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
SRC="${HERE}/manifests/k8s/kueue/dra-paper-test"
GPU_PLAN="${HERE}/configs/mission_plans/validation_gpu_real.yaml"
CPU_PLANS=("${HERE}/manifests/k8s/kueue/priority-ordering/plan-high.yaml"
           "${HERE}/manifests/k8s/kueue/priority-ordering/plan-low.yaml")
# The quota that admits one Job at a time, the control's that admits both, the index of
# the resource in 01's queue, and the longest second-admission gap accepted (none: any).
case "${JOB_SOURCE}" in
  library) RES=cpu; CHARGE=3; RES_INDEX=0; QUOTA=4; CONTROL=6; MAX_GAP=2.0 ;;
  *) RES=dra.gpu.nvidia.com; CHARGE=1; RES_INDEX=2; QUOTA=1; CONTROL=2; MAX_GAP=none ;;
esac
RUN_ID="r$(date +%s)$$"
NS="dra-paper-${RUN_ID}"
CQ="dra-paper-cq-${RUN_ID}"
FLAVOR="dra-paper-flavor-${RUN_ID}"
WORK="$(mktemp -d)"
WATCH_PIDS=""
PASS=0
FAIL=0
CLEANED=0
CLEANUP_FAILED=0

report() {
  if [ "$1" = PASS ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi
  printf '%s: %s\n' "$1" "$2"
}

stop_watchers() {
  # shellcheck disable=SC2086  # a list of PIDs
  [ -n "${WATCH_PIDS}" ] && kill ${WATCH_PIDS} 2>/dev/null
  WATCH_PIDS=""
}

# Signals are ignored from here on, and the cluster-scoped deletes go out before
# the namespace wait, so a later signal or the runner's SIGKILL cannot skip them.
cleanup() {
  trap '' INT TERM HUP
  [ "${CLEANED}" -eq 0 ] || return 0
  CLEANED=1
  stop_watchers
  kubectl delete clusterqueue "${CQ}" --ignore-not-found --wait=false >/dev/null 2>&1
  kubectl delete resourceflavor "${FLAVOR}" --ignore-not-found --wait=false >/dev/null 2>&1
  kubectl delete namespace "${NS}" --ignore-not-found --wait=true --timeout=180s >/dev/null 2>&1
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
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

render() {
  sed -E \
    -e "s/^([[:space:]]*)(name|namespace): dra-paper-test\$/\1\2: ${NS}/" \
    -e "s/dra-paper-cq\$/${CQ}/" \
    -e "s/dra-paper-flavor\$/${FLAVOR}/" \
    "${SRC}/$1"
}

# Prefix each line with the local time it arrived. The API's timestamps are whole
# seconds, which is the size of the gap being measured.
stamp() {
  "${PYTHON_BIN}" -u -c 'import sys, time
for line in iter(sys.stdin.readline, ""):
    sys.stdout.write("%.3f|%s" % (time.time(), line))'
}

WL_FIELDS='{.metadata.ownerReferences[0].name}|{.status.conditions[?(@.type=="QuotaReserved")].status}|{.status.conditions[?(@.type=="Admitted")].status}|{.status.conditions[?(@.type=="Finished")].status}{"\n"}'
JOB_FIELDS='{.metadata.name}|{.status.conditions[?(@.type=="Complete")].status}|{.spec.suspend}{"\n"}'

# $1 is the round's directory. $! is kubectl, so killing it also ends the stamp.
start_watchers() {
  kubectl get workloads -n "${NS}" --watch -o jsonpath="${WL_FIELDS}" 2>/dev/null > >(stamp >"$1/wl.log") &
  WATCH_PIDS="${WATCH_PIDS} $!"
  kubectl get jobs -n "${NS}" --watch -o jsonpath="${JOB_FIELDS}" 2>/dev/null > >(stamp >"$1/job.log") &
  WATCH_PIDS="${WATCH_PIDS} $!"
  sleep 2
}

# Per Job: charge, admission and completion, from the API and from the watch.
# $1 is cascade or control, $2 the round's directory. Last line is the verdict.
analyse() {
  "${PYTHON_BIN}" - "$1" "$2" "${WORK}/gaps.txt" "${RES}" "${CHARGE}" "${MAX_GAP}" <<'PY'
import datetime, json, sys
mode, d, gaps, res, charge, max_gap = sys.argv[1:7]

def api(ts):
    return datetime.datetime.strptime(ts, "%Y-%m-%dT%H:%M:%SZ").replace(
        tzinfo=datetime.timezone.utc).timestamp() if ts else None

def events(name):
    out = []
    for line in open(f"{d}/{name}", encoding="utf-8"):
        t, *fields = line.rstrip("\n").split("|")
        if len(fields) == (4 if name == "wl.log" else 3):
            out.append((float(t), fields))
    return out

jobs = {}
for w in json.load(open(f"{d}/workloads.json"))["items"]:
    job = w["metadata"]["ownerReferences"][0]["name"]
    adm = next((c["lastTransitionTime"] for c in w["status"].get("conditions", [])
                if c["type"] == "Admitted" and c["status"] == "True"), None)
    use = ((w["status"].get("admission") or {}).get("podSetAssignments") or [{}])[0]
    jobs[job] = {"admitted": adm, "charge": use.get("resourceUsage", {}).get(res),
                 "priority": w["spec"].get("priority"),
                 "class": w["spec"].get("priorityClassName") or "none"}
for j in json.load(open(f"{d}/jobs.json"))["items"]:
    jobs.setdefault(j["metadata"]["name"], {})["completed"] = j["status"].get("completionTime")

wl, jb = events("wl.log"), events("job.log")
t0 = min([t for t, _ in wl + jb] or [0])
holding, most = {}, 0
for t, (job, qr, adm, fin) in wl:
    holding[job] = qr == "True" and fin != "True"
    most = max(most, sum(holding.values()))
    if adm == "True":
        jobs.setdefault(job, {}).setdefault("seen_admitted", t - t0)
for t, (job, complete, suspend) in jb:
    if complete == "True":
        jobs.setdefault(job, {}).setdefault("seen_completed", t - t0)
    if suspend == "false":
        jobs.setdefault(job, {}).setdefault("seen_unsuspended", t - t0)

def fmt(x):
    return "never" if x is None else f"+{x:.3f}s"

for job in sorted(jobs):
    v = jobs[job]
    print(f"  {job}: {res}={v.get('charge')}, priority {v.get('priority')}, class {v.get('class')}, "
          f"admitted {v.get('admitted')}, completed {v.get('completed')} (watch: admitted "
          f"{fmt(v.get('seen_admitted'))}, unsuspended {fmt(v.get('seen_unsuspended'))}, "
          f"completed {fmt(v.get('seen_completed'))})")
print(f"  most Workloads holding quota at once (watch): {most}")

bad = []
order = sorted(jobs, key=lambda j: (api(jobs[j].get("admitted")) or 1e18,
                                     jobs[j].get("seen_admitted") or 1e18))
for job in order:
    v = jobs[job]
    if v.get("charge") != charge:
        bad.append(f"{job} charged {v.get('charge')}")
    if None in (v.get("admitted"), v.get("completed"), v.get("seen_admitted"), v.get("seen_completed")):
        bad.append(f"{job} has no admission or completion")
if len(order) != 2:
    bad.append(f"{len(order)} Jobs, expected 2")
if not bad:
    first, second = jobs[order[0]], jobs[order[1]]
    gap_api = api(second["admitted"]) - api(first["completed"])
    gap_seen = second["seen_admitted"] - first["seen_completed"]
    print(f"  second admission minus first completion: API {gap_api:.0f}s, watch {gap_seen:.3f}s")
    if mode == "cascade":
        if most != 1:
            bad.append(f"{most} Workloads held quota at once")
        if gap_api < 0 or gap_seen <= 0:
            bad.append("the second Job was admitted before the first completed")
        if max_gap != "none" and gap_seen > float(max_gap):
            bad.append(f"the second Job was admitted {gap_seen:.3f}s after, over {max_gap}s")
        if (second.get("seen_unsuspended") or -1) <= first["seen_completed"]:
            bad.append("the second Job was not suspended until the first completed")
        with open(gaps, "a", encoding="utf-8") as f:
            f.write(f"{gap_api:.0f} {gap_seen:.3f}\n")
    else:
        if most != 2:
            bad.append(f"{most} Workloads held quota at once, expected 2")
        if gap_api >= 0 or gap_seen >= 0:
            bad.append("the second Job was not admitted before the first completed")
print("VERDICT " + ("ok" if not bad else "bad: " + "; ".join(bad)))
PY
}

# $1 is cascade or control, $2 a label.
round() {
  local dir="${WORK}/$2" verdict
  mkdir -p "${dir}"
  start_watchers "${dir}"
  create_jobs || echo "  could not create the Jobs"
  kubectl wait --for=condition=complete jobs --all -n "${NS}" --timeout=300s >/dev/null 2>&1 \
    || echo "  not every Job completed within 300s"
  sleep 3  # for the Finished events to reach the watch
  stop_watchers
  if [ "${JOB_SOURCE}" = compiler ]; then
    for j in $(kubectl get jobs -n "${NS}" -o jsonpath='{.items[*].metadata.name}'); do
      if kubectl logs -n "${NS}" "job/${j}" 2>/dev/null | grep -qx '\[gpu-detect\] PATH=GPU'; then
        echo "  ${j} log: [gpu-detect] PATH=GPU"
      else
        echo "  ${j} log has no PATH=GPU line" | tee -a "${dir}/log-problems"
      fi
    done
  fi
  kubectl get workloads -n "${NS}" -o json >"${dir}/workloads.json"
  kubectl get jobs -n "${NS}" -o json >"${dir}/jobs.json"
  kubectl delete jobs --all -n "${NS}" --cascade=foreground --wait=true --timeout=120s >/dev/null 2>&1
  kubectl wait --for=delete resourceclaims --all -n "${NS}" --timeout=120s >/dev/null 2>&1
  analyse "$1" "${dir}" >"${dir}/analysis.txt" 2>&1
  grep -v '^VERDICT ' "${dir}/analysis.txt"
  verdict="$(sed -n 's/^VERDICT //p' "${dir}/analysis.txt")"
  [ -s "${dir}/log-problems" ] && verdict="bad: a Job log has no PATH=GPU line (${verdict})"
  if [ "${verdict}" = ok ]; then
    if [ "$1" = cascade ]; then
      report PASS "$2: admitted one at a time, the second after the first completed"
    else
      report PASS "$2: both admitted before the first completed"
    fi
  else
    report FAIL "$2: ${verdict:-no verdict}"
  fi
}

# Writes the two Jobs a round creates, once, into ${WORK}/jobs.
prepare_jobs() {
  mkdir -p "${WORK}/jobs"
  case "${JOB_SOURCE}" in
    manifest) render 03-jobs.yaml >"${WORK}/jobs/both.yaml" ;;
    compiler)
      PYTHONPATH="${HERE}/src" "${PYTHON_BIN}" -m orbital_mission_compiler.cli render-kueue \
        --input "${GPU_PLAN}" --output-dir "${WORK}/render" --namespace "${NS}" \
        --queue dra-paper-lq --policy-engine opa >/dev/null 2>"${WORK}/render.err" || return 1
      "${PYTHON_BIN}" - "$(ls "${WORK}"/render/*-kueue.yaml)" "${WORK}/jobs" <<'PY'
import sys, yaml
docs = [d for d in yaml.safe_load_all(open(sys.argv[1], encoding="utf-8")) if d]
(job,) = [d for d in docs if d["kind"] == "Job"]
open(f"{sys.argv[2]}/claims.yaml", "w").write(yaml.safe_dump_all([d for d in docs if d is not job]))
# The rendered Job has a generateName, so creating it twice gives the two contenders.
for i in (1, 2):
    open(f"{sys.argv[2]}/job-{i}.yaml", "w").write(yaml.safe_dump(job, sort_keys=False))
PY
      kubectl apply -f "${WORK}/jobs/claims.yaml" >/dev/null ;;
    library)
      PYTHONPATH="${HERE}/src" "${PYTHON_BIN}" - "${NS}" "${WORK}/jobs" "${CPU_PLANS[@]}" <<'PY'
import sys, yaml
from orbital_mission_compiler.compiler import (
    compile_plan_to_intents, enforce_policy_or_raise, load_mission_plan, render_kueue_job)
ns, out, plans = sys.argv[1], sys.argv[2], sys.argv[3:]
for i, path in enumerate(plans, 1):
    plan = load_mission_plan(path)
    enforce_policy_or_raise(plan, engine="opa")
    (intent,) = compile_plan_to_intents(plan)
    job = render_kueue_job(intent, queue_name="dra-paper-lq", namespace=ns, cpu_request="3")
    open(f"{out}/job-{i}.yaml", "w").write(yaml.safe_dump(job, sort_keys=False))
PY
      ;;
  esac
}

create_jobs() {
  local f
  for f in "${WORK}"/jobs/job-*.yaml "${WORK}"/jobs/both.yaml; do
    [ -f "$f" ] || continue
    kubectl create -f "$f" >/dev/null || return 1
  done
}

case "${JOB_SOURCE}" in
  manifest) INPUTS=("${SRC}"/0[1-3]-*.yaml) ;;
  compiler) INPUTS=("${SRC}/01-namespace-and-queue.yaml" "${GPU_PLAN}") ;;
  *) INPUTS=("${SRC}/01-namespace-and-queue.yaml" "${CPU_PLANS[@]}") ;;
esac
INPUTS+=("${HERE}/scripts/experiment_env.py")
echo "=== run ${RUN_ID} ==="
echo "  namespace=${NS} clusterQueue=${CQ} rounds=${REPS}+1 control"
echo "  JOB_SOURCE=${JOB_SOURCE}: ${RES} quota ${QUOTA} (control ${CONTROL}), each Job charged ${CHARGE}, gap limit ${MAX_GAP}"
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
case "${REPS}" in ''|*[!0-9]*|0) echo "  REPS must be a positive integer, got '${REPS}'"; PRE_OK=0 ;; esac
case "${JOB_SOURCE}" in manifest|compiler|library) ;; *) echo "  unknown JOB_SOURCE '${JOB_SOURCE}'"; PRE_OK=0 ;; esac
kubectl get deviceclass gpu.nvidia.com >/dev/null 2>&1 || { echo "  no DeviceClass gpu.nvidia.com"; PRE_OK=0; }
MAPPED="$(kubectl get configmap -n kueue-system kueue-manager-config \
  -o jsonpath='{.data.controller_manager_config\.yaml}' 2>/dev/null \
  | "${PYTHON_BIN}" -c 'import sys, yaml
c = yaml.safe_load(sys.stdin) or {}
m = (c.get("resources") or {}).get("deviceClassMappings") or []
print(" ".join(x["name"] + "=" + ",".join(x["deviceClassNames"]) for x in m))' 2>/dev/null)"
echo "  deviceClassMappings: ${MAPPED:-none read}"
case " ${MAPPED} " in *" dra.gpu.nvidia.com=gpu.nvidia.com "*) ;; *) PRE_OK=0 ;; esac
HELD="$(kubectl get resourceclaims -A -o jsonpath='{range .items[*]}{range .status.allocation.devices.results[*]}{.driver}{"\n"}{end}{end}' 2>/dev/null)"
for driver in gpu.nvidia.com dra.cpu; do
  n="$(printf '%s\n' "${HELD}" | grep -c "^${driver}\$")"
  echo "  ${driver} claims already allocated: ${n}"
  [ "${n}" -eq 0 ] || PRE_OK=0
done
[ "${JOB_SOURCE}" = manifest ] || command -v opa >/dev/null 2>&1 || { echo "  no opa on PATH (the policy gate needs it)"; PRE_OK=0; }
if [ "${PRE_OK}" -ne 1 ]; then
  report FAIL "preconditions not met; nothing was run"
  echo "PASS: ${PASS}  FAIL: ${FAIL}"
  echo "RESULT: FAIL"
  exit 1
fi
echo

for f in 01-namespace-and-queue.yaml 02-resourceclaimtemplate.yaml; do
  [ "$f" = 01-namespace-and-queue.yaml ] || [ "${JOB_SOURCE}" = manifest ] || continue
  render "$f" | kubectl apply -f - >/dev/null || { report FAIL "applying $f"; echo "RESULT: FAIL"; exit 1; }
done
if ! prepare_jobs; then
  sed 's/^/  /' "${WORK}/render.err" 2>/dev/null
  report FAIL "could not prepare the ${JOB_SOURCE} Jobs"
  echo "RESULT: FAIL"
  exit 1
fi

for i in $(seq 1 "${REPS}"); do
  echo "=== round ${i}/${REPS}: ${RES} quota ${QUOTA} ==="
  round cascade "round ${i}"
done

echo "=== control: ${RES} quota ${CONTROL} ==="
# The test op makes the patch fail rather than raise some other resource's quota.
if kubectl patch clusterqueue "${CQ}" --type=json -p "[
  {\"op\": \"test\", \"path\": \"/spec/resourceGroups/0/flavors/0/resources/${RES_INDEX}/name\", \"value\": \"${RES}\"},
  {\"op\": \"replace\", \"path\": \"/spec/resourceGroups/0/flavors/0/resources/${RES_INDEX}/nominalQuota\", \"value\": \"${CONTROL}\"}]" >/dev/null; then
  round control "control"
else
  report FAIL "control: could not raise the quota to ${CONTROL}"
fi

echo
echo "=== gaps over ${REPS} rounds (second admission minus first completion) ==="
if [ -s "${WORK}/gaps.txt" ]; then
  "${PYTHON_BIN}" - "${WORK}/gaps.txt" <<'PY'
import statistics, sys
rows = [line.split() for line in open(sys.argv[1], encoding="utf-8")]
for i, label in ((0, "API, s  "), (1, "watch, s")):
    xs = sorted(float(r[i]) for r in rows)
    print(f"  {label}: n={len(xs)} min={xs[0]:g} median={statistics.median(xs):g} "
          f"max={xs[-1]:g}  [{' '.join(r[i] for r in rows)}]")
PY
else
  echo "  none recorded"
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
