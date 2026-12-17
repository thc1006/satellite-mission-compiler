#!/usr/bin/env bash
# validate_kueue_demo.sh -- the Kueue demo path in docs/12_phase2_local_demo.md:
# kueue_demo_apply.sh, then kueue_integration_smoke.sh, then the sample Jobs 05 (CPU) and
# 06 (nvidia.com/gpu), each admitted by orbital-demo-cq. Refuses to start if a demo object
# exists and differs from its manifest; deletes on exit only what this run created.
# Needs a free GPU.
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

# Every delete and annotation removal goes out before anything is printed or awaited (Jobs,
# then cluster-scoped objects, then namespaced ones), so a closed stdout, a second signal or
# a SIGKILL during the wait cannot skip one. Only what ${WORK}/created lists is deleted.
cleanup() {
  trap '' PIPE INT TERM HUP
  [ "${CLEANED}" -eq 0 ] || return 0
  CLEANED=1
  local obj names=() cluster=() spaced=() left
  for obj in ${JOBS}; do names+=("job/${obj}"); done
  [ "${#names[@]}" -eq 0 ] || kubectl delete -n "${NS}" "${names[@]}" --ignore-not-found --wait=false >/dev/null 2>&1
  while read -r obj ns; do
    if [ -z "${ns}" ]; then cluster+=("${obj}"); else spaced+=("${obj}"); fi
  done < <(cat "${WORK}/created" 2>/dev/null)
  [ "${#cluster[@]}" -eq 0 ] || kubectl delete "${cluster[@]}" --ignore-not-found --wait=false >/dev/null 2>&1
  [ "${#spaced[@]}" -eq 0 ] || kubectl delete -n "${NS}" "${spaced[@]}" --ignore-not-found --wait=false >/dev/null 2>&1
  # kubectl apply adds its last-applied annotation to an object that lacks it.
  local unremoved=""
  while read -r obj ns; do
    kubectl annotate "${obj}" ${ns:+-n "${ns}"} kubectl.kubernetes.io/last-applied-configuration- \
      >/dev/null 2>&1 || unremoved="${unremoved}${obj} "
  done < <(cat "${WORK}/unannotated" 2>/dev/null)

  [ "${#names[@]}" -eq 0 ] || kubectl wait -n "${NS}" --for=delete "${names[@]}" --timeout=120s >/dev/null 2>&1
  [ "${#cluster[@]}" -eq 0 ] || kubectl wait --for=delete "${cluster[@]}" --timeout=120s >/dev/null 2>&1
  [ "${#spaced[@]}" -eq 0 ] || kubectl wait -n "${NS}" --for=delete "${spaced[@]}" --timeout=60s >/dev/null 2>&1
  left=""
  if [ "${#names[@]}" -gt 0 ] || [ "${#spaced[@]}" -gt 0 ]; then
    left="${left}$(kubectl get -n "${NS}" "${names[@]}" "${spaced[@]}" --ignore-not-found -o name 2>/dev/null || echo unreadable) "
  fi
  [ "${#cluster[@]}" -eq 0 ] || left="${left}$(kubectl get "${cluster[@]}" --ignore-not-found -o name 2>/dev/null || echo unreadable) "
  local annotation
  while read -r obj ns; do
    if ! annotation="$(kubectl get "${obj}" ${ns:+-n "${ns}"} -o "jsonpath=${LAST_APPLIED}" 2>/dev/null)"; then
      left="${left}${obj}(annotation unreadable) "
    elif [ -n "${annotation}" ]; then
      left="${left}${obj}(last-applied annotation) "
    fi
  done < <(cat "${WORK}/unannotated" 2>/dev/null)
  local done_="${names[*]} ${cluster[*]} ${spaced[*]}" ann
  ann="$(awk '{print $1}' "${WORK}/unannotated" 2>/dev/null | tr '\n' ' ')"
  for obj in ${unremoved}; do ann="${ann/${obj} /}"; done
  [ -z "${done_// /}" ] || echo "  cleanup: deleted ${done_}"
  [ -z "${ann// /}" ] || echo "  cleanup: removed kubectl apply's annotation from ${ann}"
  rm -rf "${WORK}"
  if [ -n "${left// /}" ]; then
    CLEANUP_FAILED=1
    echo "cleanup: still present: $(printf '%s' "${left}" | tr '\n' ' ')" >&2
  fi
}
trap cleanup EXIT
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM
trap 'cleanup; exit 129' HUP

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
# One file per document, listed as "kind/name namespace-or-empty file".
if ! "${PYTHON_BIN}" - "${WORK}/docs" "${DEMO_FILES[@]}" >"${WORK}/objects" <<'PY'
import pathlib, sys, yaml
out = pathlib.Path(sys.argv[1]); out.mkdir()
for path in sys.argv[2:]:
    for d in yaml.safe_load_all(open(path, encoding="utf-8")):
        if d:
            f = out / f"{len(list(out.iterdir())):02d}.yaml"
            f.write_text(yaml.safe_dump(d))
            print(f"{d['kind'].lower()}/{d['metadata']['name']}", d["metadata"].get("namespace", "-"), f)
PY
then
  : >"${WORK}/created"
  report FAIL "could not list the demo objects from their manifests; nothing was applied"
  echo "PASS: ${PASS}  FAIL: ${FAIL}"
  echo "RESULT: FAIL"
  exit 1
fi
# Absent means the API said so. Any other failure, or a pre-existing object that differs
# from its manifest, stops the run before kueue_demo_apply.sh changes anything.
STOP=""
while read -r obj ns doc; do
  [ "${ns}" = - ] && ns=""
  if ! found="$(kubectl get "${obj}" ${ns:+-n "${ns}"} --ignore-not-found -o name 2>"${WORK}/get.err")"; then
    STOP="${STOP}  could not read ${obj}: $(tr '\n' ' ' <"${WORK}/get.err")\n"
  elif [ -z "${found}" ]; then
    echo "  absent before: ${obj}"
    echo "${obj} ${ns}" >>"${WORK}/created"
  else
    kubectl diff -f "${doc}" >"${WORK}/diff.out" 2>&1
    case $? in
      0) ;;
      1) STOP="${STOP}  ${obj} differs from its manifest:\n$(sed 's/^/    | /' "${WORK}/diff.out")\n" ;;
      *) STOP="${STOP}  kubectl diff failed for ${obj}: $(tr '\n' ' ' <"${WORK}/diff.out")\n" ;;
    esac
    if ! annotation="$(kubectl get "${obj}" ${ns:+-n "${ns}"} -o "jsonpath=${LAST_APPLIED}" 2>"${WORK}/get.err")"; then
      STOP="${STOP}  could not read ${obj}: $(tr '\n' ' ' <"${WORK}/get.err")\n"
    elif [ -z "${annotation}" ]; then
      echo "  present before, same as its manifest, without kubectl apply's annotation: ${obj}"
      echo "${obj} ${ns}" >>"${WORK}/unannotated"
    else
      echo "  present before, same as its manifest: ${obj}"
    fi
  fi
done <"${WORK}/objects"
if [ -n "${STOP}" ]; then
  printf '%b' "${STOP}"
  : >"${WORK}/created"
  : >"${WORK}/unannotated"
  report FAIL "demo objects could not be checked or differ from the manifests; nothing was applied"
  echo "PASS: ${PASS}  FAIL: ${FAIL}"
  echo "RESULT: FAIL"
  exit 1
fi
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
