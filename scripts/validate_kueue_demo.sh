#!/usr/bin/env bash
# validate_kueue_demo.sh -- the README's Kueue demo path: kueue_demo_apply.sh, then
# kueue_integration_smoke.sh, then the sample Jobs 05 (CPU) and 06 (nvidia.com/gpu), each
# admitted by orbital-demo-cq. Demo objects that existed before are left as they are;
# those this run creates are deleted on exit. Needs a free GPU.
set -uo pipefail

PYTHON_BIN="${PYTHON_BIN:-python3}"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
KUEUE="${HERE}/manifests/k8s/kueue"
NS=orbital-demo
DEMO_FILES=("${KUEUE}"/0[0-4]-*.yaml "${HERE}/manifests/k8s/argo/00-workflow-executor-rbac.yaml")
WORK="$(mktemp -d)"
JOBS=""
LAST_APPLIED='{.metadata.annotations.kubectl\.kubernetes\.io/last-applied-configuration}'
PASS=0
FAIL=0
CLEANED=0
CLEANUP_FAILED=0

report() {
  if [ "$1" = PASS ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi
  printf '%s: %s\n' "$1" "$2"
}

# Deletes the sample Jobs, then the demo objects this run created, in reverse order, and
# leaves the ones that existed as they were. Signals are ignored from here on.
cleanup() {
  trap '' INT TERM HUP
  [ "${CLEANED}" -eq 0 ] || return 0
  CLEANED=1
  local obj left=""
  for obj in ${JOBS}; do
    kubectl delete job "${obj}" -n "${NS}" --cascade=foreground --wait=true --timeout=120s >/dev/null 2>&1
    left="${left}$(kubectl get job "${obj}" -n "${NS}" --ignore-not-found -o name 2>/dev/null) "
  done
  # kubectl apply adds its last-applied annotation to an object that lacks it.
  while read -r obj; do
    # shellcheck disable=SC2086  # "kind/name" and, if namespaced, "-n ns"
    kubectl annotate ${obj} kubectl.kubernetes.io/last-applied-configuration- >/dev/null 2>&1 \
      && echo "  removed the last-applied annotation kubectl apply added to ${obj}"
    # shellcheck disable=SC2086
    [ -z "$(kubectl get ${obj} -o "jsonpath=${LAST_APPLIED}" 2>/dev/null)" ] || left="${left}${obj}(annotation) "
  done < <(cat "${WORK}/unannotated" 2>/dev/null)
  while read -r obj; do
    # shellcheck disable=SC2086  # "kind/name" and, if namespaced, "-n ns"
    kubectl delete ${obj} --ignore-not-found --wait=true --timeout=120s >/dev/null 2>&1 \
      && echo "  deleted ${obj}, which this run created"
    # shellcheck disable=SC2086
    left="${left}$(kubectl get ${obj} --ignore-not-found -o name 2>/dev/null) "
  done < <(tac "${WORK}/created" 2>/dev/null)
  rm -rf "${WORK}"
  if [ -n "${left// /}" ]; then
    CLEANUP_FAILED=1
    echo "cleanup: still present: ${left}" >&2
  fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

# $1 a Job name: the Workload's Admitted status and resource usage, by job UID.
admission() {
  local uid adm=""
  uid="$(kubectl get job "$1" -n "${NS}" -o jsonpath='{.metadata.uid}')"
  for _ in $(seq 1 30); do
    adm="$(kubectl get workloads -n "${NS}" -l "kueue.x-k8s.io/job-uid=${uid}" \
      -o jsonpath='{.items[0].status.conditions[?(@.type=="Admitted")].status}' 2>/dev/null)"
    [ "${adm}" = True ] && break
    sleep 2
  done
  echo "Admitted=${adm:-none} $(kubectl get workloads -n "${NS}" -l "kueue.x-k8s.io/job-uid=${uid}" \
    -o jsonpath='{.items[0].status.admission.podSetAssignments[0].resourceUsage}' 2>/dev/null)"
  [ "${adm}" = True ] || kubectl get workloads -n "${NS}" -l "kueue.x-k8s.io/job-uid=${uid}" \
    -o jsonpath='{range .items[*].status.conditions[*]}  {.type}={.status} {.reason}: {.message}{"\n"}{end}' 2>/dev/null
}

INPUTS=("${DEMO_FILES[@]}" "${KUEUE}/05-sample-job-cpu.yaml" "${KUEUE}/06-sample-job-gpu.yaml"
        "${HERE}/scripts/kueue_demo_apply.sh" "${HERE}/scripts/kueue_integration_smoke.sh"
        "${HERE}/configs/mission_plans/sample_gpu_cpu_fallback.yaml" "${HERE}/scripts/experiment_env.py")
echo "=== run ==="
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
echo

echo "=== preconditions ==="
PRE_OK=1
HELD="$(kubectl get resourceclaims -A -o jsonpath='{range .items[*]}{range .status.allocation.devices.results[*]}{.driver}{"\n"}{end}{end}' 2>/dev/null)"
for driver in gpu.nvidia.com dra.cpu; do
  n="$(printf '%s\n' "${HELD}" | grep -c "^${driver}\$")"
  echo "  ${driver} claims already allocated: ${n}"
  [ "${n}" -eq 0 ] || PRE_OK=0
done
command -v opa >/dev/null 2>&1 || { echo "  no opa on PATH (the smoke's render needs it)"; PRE_OK=0; }
if grep -q 'kueue.x-k8s.io/job-uid' "${HERE}/scripts/kueue_integration_smoke.sh"; then
  echo "  kueue_integration_smoke.sh finds its Workload by job UID"
else
  echo "  kueue_integration_smoke.sh does not find its Workload by job UID"; PRE_OK=0
fi
if [ "${PRE_OK}" -ne 1 ]; then
  report FAIL "preconditions not met; nothing was run"
  echo "PASS: ${PASS}  FAIL: ${FAIL}"
  echo "RESULT: FAIL"
  exit 1
fi
echo

echo "=== kueue_demo_apply.sh ==="
: >"${WORK}/created"
: >"${WORK}/unannotated"
for f in "${DEMO_FILES[@]}"; do
  "${PYTHON_BIN}" - "${f}" <<'PY' | while read -r obj ns; do
import sys, yaml
for d in yaml.safe_load_all(open(sys.argv[1], encoding="utf-8")):
    if d:
        print(f"{d['kind'].lower()}/{d['metadata']['name']}", d["metadata"].get("namespace", "-"))
PY
    if [ "${ns}" = - ]; then nsflag=(); else nsflag=(-n "${ns}"); fi
    if ! kubectl get "${obj}" "${nsflag[@]}" >/dev/null 2>&1; then
      echo "${obj} ${nsflag[*]}" >>"${WORK}/created"
    elif [ -z "$(kubectl get "${obj}" "${nsflag[@]}" -o jsonpath="${LAST_APPLIED}" 2>/dev/null)" ]; then
      echo "  present before, without kubectl apply's annotation: ${obj}"
      echo "${obj} ${nsflag[*]}" >>"${WORK}/unannotated"
    else
      echo "  present before: ${obj}"
    fi
  done
done
echo "  kubectl diff before applying:"
for f in "${DEMO_FILES[@]}"; do
  kubectl diff -f "${f}" 2>&1 | sed 's/^/    | /'
done
echo "    (end of diff)"
if (cd "${HERE}" && bash scripts/kueue_demo_apply.sh) 2>&1 | sed 's/^/  | /'; [ "${PIPESTATUS[0]}" -eq 0 ]; then
  report PASS "kueue_demo_apply.sh exited 0; created: $(awk '{print $1}' "${WORK}/created" | tr '\n' ' ')"
else
  report FAIL "kueue_demo_apply.sh failed"
fi

echo "=== kueue_integration_smoke.sh (default plan) ==="
(cd "${HERE}" && PYTHONPATH="${HERE}/src" bash scripts/kueue_integration_smoke.sh) >"${WORK}/smoke.txt" 2>&1
SMOKE_RC=$?
sed 's/^/  | /' "${WORK}/smoke.txt"
if [ "${SMOKE_RC}" -eq 0 ] && grep -q '^\[smoke\] Workload .* admitted\.$' "${WORK}/smoke.txt"; then
  report PASS "kueue_integration_smoke.sh exited 0 with its Workload admitted"
else
  report FAIL "kueue_integration_smoke.sh exited ${SMOKE_RC}"
fi
# Its Job's Pod holds the GPU until it is gone, and 06 needs the GPU.
SMOKE_JOB="$(sed -n 's/^\[smoke\] Created Job: //p' "${WORK}/smoke.txt")"
kubectl wait --for=delete pods -n "${NS}" -l "batch.kubernetes.io/job-name=${SMOKE_JOB:-none}" --timeout=120s >/dev/null 2>&1
for _ in $(seq 1 30); do
  kubectl get resourceclaims -n "${NS}" -o name 2>/dev/null | grep -q . || break
  sleep 2
done

for sample in 05-sample-job-cpu 06-sample-job-gpu; do
  echo "=== ${sample} ==="
  job="$(kubectl create -f "${KUEUE}/${sample}.yaml" -o jsonpath='{.metadata.name}' 2>&1)" \
    || { echo "  ${job}"; report FAIL "${sample}: could not create the Job"; continue; }
  JOBS="${JOBS} ${job}"
  adm="$(admission "${job}")"
  echo "  ${job}: ${adm}"
  if kubectl wait --for=condition=complete "job/${job}" -n "${NS}" --timeout=120s >/dev/null 2>&1; then
    done_="Complete"
  else
    done_="not complete after 120s"
  fi
  pod="$(kubectl get pods -n "${NS}" -l "batch.kubernetes.io/job-name=${job}" -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)"
  echo "  Job ${done_}; Pod ${pod:-none}: $(kubectl get pod "${pod:-none}" -n "${NS}" -o jsonpath='{.status.phase} {.status.extendedResourceClaimStatus}' 2>/dev/null)"
  echo "  log: $(kubectl logs -n "${NS}" "${pod:-none}" 2>/dev/null | head -3 | tr '\n' ' ')"
  case "${sample}" in
    05-*)
      if [[ "${adm}" == "Admitted=True "*'"cpu":"1"'* ]] && [ "${done_}" = Complete ]; then
        report PASS "${sample}: admitted, charged cpu=1, Complete"
      else
        report FAIL "${sample}: expected admitted, cpu=1 and Complete"
      fi ;;
    06-*)
      # The DeviceClass serves nvidia.com/gpu through DRA, and Kueue charges that
      # under the class's mapped name.
      if [[ "${adm}" == "Admitted=True "*'"dra.gpu.nvidia.com":"1"'* ]] \
         && [[ "${adm}" != *'"nvidia.com/gpu"'* ]]; then
        report PASS "${sample}: admitted, charged dra.gpu.nvidia.com=1 (Job ${done_})"
      else
        report FAIL "${sample}: expected admitted and charged dra.gpu.nvidia.com=1"
      fi ;;
  esac
  kubectl delete job "${job}" -n "${NS}" --cascade=foreground --wait=true --timeout=120s >/dev/null 2>&1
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
