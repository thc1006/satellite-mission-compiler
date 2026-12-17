#!/usr/bin/env bash
# validate_dra_drivers.sh -- nvidia-smi in a gpu.nvidia.com claim sees the allocated GPU,
# each dra.cpu claim pins one CPU that the GPU Pod's CPU set no longer has, and a CUDA
# kernel runs on the allocated GPU. Needs a free GPU and no allocated dra.cpu claim;
# changes no cluster configuration.
set -uo pipefail

PYTHON_BIN="${PYTHON_BIN:-python3}"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
PLAN="${HERE}/configs/mission_plans/sample_gpu_cpu_fallback.yaml"
TEMPLATES="${HERE}/manifests/k8s/kueue/dra-unified/02-resourceclaimtemplates.yaml"
CUDA_IMAGE=docker.io/nvidia/cuda:13.0.0-base-ubuntu22.04
# NVIDIA's vectorAdd sample; the image's ENTRYPOINT is /cuda-samples/sample.
SAMPLE_IMAGE=nvcr.io/nvidia/k8s/cuda-sample:vectoradd-cuda12.5.0-ubuntu22.04@sha256:7c7540bdf1f942d4fb6db97069fd6c289471b54ac29e3c7fcdf914cf77af7d41
BUSYBOX_IMAGE=docker.io/library/busybox:1.37
RUN_ID="r$(date +%s)$$"
NS="dra-drivers-${RUN_ID}"
WORK="$(mktemp -d)"
PASS=0
FAIL=0
CLEANED=0
CLEANUP_FAILED=0

report() {
  if [ "$1" = PASS ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi
  printf '%s: %s\n' "$1" "$2"
}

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

# $1 pod, $2 image, $3 claim template, $4 shell command. Waits for Ready.
make_pod() {
  kubectl create -n "${NS}" -f - >/dev/null <<EOF
apiVersion: v1
kind: Pod
metadata:
  name: $1
spec:
  restartPolicy: Never
  containers:
  - name: c
    image: $2
    command: ["sh", "-c", "$4"]
    resources:
      claims:
      - name: dev
  resourceClaims:
  - name: dev
    resourceClaimTemplateName: $3
EOF
  kubectl wait --for=condition=Ready "pod/$1" -n "${NS}" --timeout=300s >/dev/null 2>&1 \
    || echo "  $1 not Ready: $(kubectl get pod "$1" -n "${NS}" -o jsonpath='{.status.conditions[?(@.type=="PodScheduled")].message}' 2>/dev/null)"
}

# Driver, device and consumed capacity of a Pod's claim, as "driver device {json}".
allocation() {
  local claim
  claim="$(kubectl get pod "$1" -n "${NS}" -o jsonpath='{.status.resourceClaimStatuses[0].resourceClaimName}' 2>/dev/null)"
  kubectl get resourceclaim "${claim}" -n "${NS}" \
    -o jsonpath='{range .status.allocation.devices.results[*]}{.driver} {.device} {.consumedCapacity}{end}' 2>/dev/null
}

# The CPU list of the container's main process now, and as it printed it at start.
cpus_now() {
  kubectl exec -n "${NS}" "$1" -- grep Cpus_allowed_list /proc/1/status 2>/dev/null | awk '{print $2}'
}
cpus_at_start() {
  kubectl logs -n "${NS}" "$1" 2>/dev/null | awk '/^Cpus_allowed_list/ {print $2; exit}'
}

# One file per document, named kind-name.yaml.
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

INPUTS=("${PLAN}" "${TEMPLATES}" "${HERE}/scripts/experiment_env.py")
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
"${PYTHON_BIN}" "${HERE}/scripts/experiment_env.py" opa
echo "  kube-apiserver : $(kubectl version -o json 2>/dev/null | "${PYTHON_BIN}" -c 'import json,sys; print(json.load(sys.stdin)["serverVersion"]["gitVersion"])' 2>/dev/null || echo unknown)"
echo "  nodes          : $(kubectl get nodes -o jsonpath='{range .items[*]}{.metadata.name}={.status.nodeInfo.kubeletVersion},{.status.nodeInfo.containerRuntimeVersion},kernel {.status.nodeInfo.kernelVersion},cpu {.status.capacity.cpu} {end}' 2>/dev/null || echo unknown)"
echo "  gpu driver     : $(kubectl get pods -A -l app.kubernetes.io/name=dra-driver-nvidia-gpu -o jsonpath='{.items[0].spec.containers[0].image}' 2>/dev/null || echo unknown)"
echo "  cpu driver     : $(kubectl get pods -A -l app.kubernetes.io/name=dra-driver-cpu -o jsonpath='{.items[0].spec.containers[0].image}' 2>/dev/null || echo unknown)"
echo "  cpu driver chart: $(kubectl get daemonsets -A -l app.kubernetes.io/name=dra-driver-cpu -o jsonpath='{.items[0].metadata.labels.helm\.sh/chart}' 2>/dev/null || echo unknown)"
echo "  cpu driver config: $(kubectl get configmaps -A -l app.kubernetes.io/name=dra-driver-cpu -o jsonpath='{.items[0].data.config\.yaml}' 2>/dev/null | tr '\n' ' ' || echo unknown)"
echo "  devices        : $(kubectl get resourceslices -o jsonpath='{range .items[*]}{.spec.driver}:{range .spec.devices[*]}{.name}{.capacity},{end} {end}' 2>/dev/null || echo unknown)"
if command -v nvidia-smi >/dev/null 2>&1; then
  echo "  host GPU       : $(nvidia-smi --query-gpu=name,uuid,driver_version --format=csv,noheader 2>/dev/null)"
  echo "  host GPU clocks (nvidia-smi -q -d CLOCK, read-only):"
  nvidia-smi -q -d CLOCK 2>/dev/null | sed -n '/^GPU /,$p' | sed 's/^/    | /'
else
  echo "  host GPU       : no nvidia-smi on this host"
fi
echo

echo "=== preconditions ==="
PRE_OK=1
for class in gpu.nvidia.com dra.cpu; do
  kubectl get deviceclass "${class}" >/dev/null 2>&1 || { echo "  no DeviceClass ${class}"; PRE_OK=0; }
done
HELD="$(kubectl get resourceclaims -A -o jsonpath='{range .items[*]}{range .status.allocation.devices.results[*]}{.driver}{"\n"}{end}{end}' 2>/dev/null)"
for driver in gpu.nvidia.com dra.cpu; do
  n="$(printf '%s\n' "${HELD}" | grep -c "^${driver}\$")"
  echo "  ${driver} claims already allocated: ${n}"
  [ "${n}" -eq 0 ] || PRE_OK=0
done
command -v opa >/dev/null 2>&1 || { echo "  no opa on PATH (the compiler needs it)"; PRE_OK=0; }
if [ "${PRE_OK}" -ne 1 ]; then
  report FAIL "preconditions not met; nothing was run"
  echo "PASS: ${PASS}  FAIL: ${FAIL}"
  echo "RESULT: FAIL"
  exit 1
fi
echo

kubectl create namespace "${NS}" >/dev/null || { report FAIL "creating ${NS}"; echo "RESULT: FAIL"; exit 1; }

echo "=== check 1: nvidia-smi in a gpu.nvidia.com claim ==="
kubectl create -n "${NS}" -f - >/dev/null <<'EOF'
apiVersion: resource.k8s.io/v1
kind: ResourceClaimTemplate
metadata:
  name: single-gpu
spec:
  spec:
    devices:
      requests:
      - name: gpu
        exactly:
          deviceClassName: gpu.nvidia.com
EOF
make_pod gpu-check "${CUDA_IMAGE}" single-gpu "nvidia-smi -L; sleep 600"
read -r DRIVER DEVICE _ <<<"$(allocation gpu-check)"
echo "  claim: ${DRIVER:-not allocated} ${DEVICE:-}"
UUID="$(kubectl get resourceslices -o json 2>/dev/null | "${PYTHON_BIN}" -c '
import json, sys
for s in json.load(sys.stdin)["items"]:
    for d in s["spec"].get("devices", []):
        if s["spec"]["driver"] == sys.argv[1] and d["name"] == sys.argv[2]:
            print(d.get("attributes", {}).get("uuid", {}).get("string", ""))
' "${DRIVER:-none}" "${DEVICE:-none}" 2>/dev/null)"
echo "  ResourceSlice uuid of that device: ${UUID:-none}"
SMI=""
for _ in $(seq 1 30); do
  SMI="$(kubectl logs -n "${NS}" gpu-check 2>/dev/null)"
  [ -n "${SMI}" ] && break
  sleep 2
done
printf '%s\n' "${SMI:-no output}" | sed 's/^/  nvidia-smi: /'
if [ "${DRIVER}" = gpu.nvidia.com ] && [ -n "${UUID}" ] && printf '%s\n' "${SMI}" | grep -q "^GPU 0: .*(UUID: ${UUID})\$"; then
  report PASS "check 1: nvidia-smi sees the GPU the claim was allocated"
else
  report FAIL "check 1: expected nvidia-smi to list the allocated gpu.nvidia.com device"
fi
kubectl delete pod gpu-check -n "${NS}" --wait=true --timeout=120s >/dev/null 2>&1

echo "=== check 2: CPU pinning by dra.cpu claims ==="
if ! PYTHONPATH="${HERE}/src" "${PYTHON_BIN}" -m orbital_mission_compiler.cli render-kueue \
    --input "${PLAN}" --output-dir "${WORK}/render" --dra-fallback \
    --namespace "${NS}" --queue none --policy-engine opa >/dev/null 2>"${WORK}/render.err"; then
  sed 's/^/  /' "${WORK}/render.err"
  report FAIL "check 2: render-kueue failed"
else
  split_docs "$(ls "${WORK}"/render/*-scheduler-fallback.yaml)" "${WORK}/fallback"
  kubectl apply -n "${NS}" -f "${WORK}"/fallback/resourceclaimtemplate-*.yaml >/dev/null
  FALLBACK="$(basename "$(ls "${WORK}"/fallback/resourceclaimtemplate-*.yaml)" .yaml)"
  FALLBACK="${FALLBACK#resourceclaimtemplate-}"
  sed -E "s/^([[:space:]]*)namespace: dra-unified\$/\1namespace: ${NS}/" "${TEMPLATES}" \
    | kubectl apply -f - >/dev/null
  SHOW='grep Cpus_allowed_list /proc/self/status; sleep 600'
  make_pod fallback-1 "${BUSYBOX_IMAGE}" "${FALLBACK}" "${SHOW}"
  make_pod fallback-2 "${BUSYBOX_IMAGE}" "${FALLBACK}" "${SHOW}"
  make_pod exactly-cpu "${BUSYBOX_IMAGE}" single-cpu "${SHOW}"
  : >"${WORK}/pods.txt"
  for pod in fallback-1 fallback-2 exactly-cpu; do
    line="${pod} $(allocation "${pod}") | start $(cpus_at_start "${pod}") | now $(cpus_now "${pod}")"
    echo "  ${line}"
    echo "${line}" >>"${WORK}/pods.txt"
  done
  PREPARE_FAILED="$(kubectl get events -n "${NS}" --field-selector reason=FailedPrepareDynamicResources -o name 2>/dev/null | wc -l | tr -d ' ')"
  echo "  FailedPrepareDynamicResources events: ${PREPARE_FAILED}"
  "${PYTHON_BIN}" - "${WORK}/pods.txt" >"${WORK}/verdict.txt" <<'PY'
import json, sys

def cpuset(text):
    out = set()
    for part in filter(None, text.split(",")):
        lo, _, hi = part.partition("-")
        out.update(range(int(lo), int(hi or lo) + 1))
    return out

pods = {}
for line in open(sys.argv[1], encoding="utf-8"):
    alloc, start, now = (x.strip() for x in line.split("|"))
    name, *rest = alloc.split(" ", 3)
    driver = rest[0] if rest else ""
    consumed = json.loads(rest[2]) if len(rest) > 2 and rest[2] else {}
    pods[name] = (driver, consumed, cpuset(now.split(" ", 1)[1]) if " " in now else set())
gpu, fb, ex = pods["fallback-1"], pods["fallback-2"], pods["exactly-cpu"]
one = {"dra.cpu/cpu": "1"}
print("arms", "ok" if gpu[0] == "gpu.nvidia.com" and not gpu[1]
      and fb[0] == "dra.cpu" and fb[1] == one else "bad")
print("pinned", "ok" if ex[0] == "dra.cpu" and ex[1] == one and len(fb[2]) == 1
      and len(ex[2]) == 1 and fb[2] != ex[2] else "bad")
print("shared", "ok" if gpu[2] and not gpu[2] & (fb[2] | ex[2]) else "bad")
PY
  if grep -q '^arms ok$' "${WORK}/verdict.txt"; then
    report PASS "check 2: the fallback template gave the GPU, then dra.cpu with dra.cpu/cpu=1"
  else
    report FAIL "check 2: expected gpu.nvidia.com, then dra.cpu consuming dra.cpu/cpu=1"
  fi
  if grep -q '^pinned ok$' "${WORK}/verdict.txt"; then
    report PASS "check 2: each dra.cpu Pod is pinned to one CPU of its own, consuming dra.cpu/cpu=1"
  else
    report FAIL "check 2: expected each dra.cpu Pod on one CPU of its own, consuming dra.cpu/cpu=1"
  fi
  if grep -q '^shared ok$' "${WORK}/verdict.txt"; then
    report PASS "check 2: the GPU Pod's CPU set no longer has either pinned CPU"
  else
    report FAIL "check 2: expected the GPU Pod's CPU set to exclude the pinned CPUs"
  fi
  if [ "${PREPARE_FAILED}" = 0 ]; then
    report PASS "check 2: no FailedPrepareDynamicResources"
  else
    report FAIL "check 2: ${PREPARE_FAILED} FailedPrepareDynamicResources event(s)"
  fi
fi

echo "=== check 3: a CUDA kernel in a gpu.nvidia.com claim ==="
# fallback-1 holds the GPU from check 2.
kubectl delete pod fallback-1 -n "${NS}" --ignore-not-found --wait=true --timeout=120s >/dev/null 2>&1
# A claim made from a template is deleted once its Pod is done; the sleep keeps it readable.
make_pod cuda-check "${SAMPLE_IMAGE}" single-gpu '/cuda-samples/sample; rc=$?; sleep 30; exit $rc'
read -r SAMPLE_DRIVER SAMPLE_DEVICE _ <<<"$(allocation cuda-check)"
echo "  claim: ${SAMPLE_DRIVER:-not allocated} ${SAMPLE_DEVICE:-}"
PHASE=""
for _ in $(seq 1 60); do
  PHASE="$(kubectl get pod cuda-check -n "${NS}" -o jsonpath='{.status.phase}' 2>/dev/null)"
  case "${PHASE}" in Succeeded | Failed) break ;; esac
  sleep 2
done
echo "  pod phase: ${PHASE:-unknown}"
SAMPLE="$(kubectl logs -n "${NS}" cuda-check 2>/dev/null)"
printf '%s\n' "${SAMPLE:-no output}" | sed 's/^/  vectorAdd: /'
if [ "${PHASE}" = Succeeded ] && printf '%s\n' "${SAMPLE}" | grep -qx 'Test PASSED' \
    && ! printf '%s\n' "${SAMPLE}" | grep -qiE 'no kernel image|error|fail' \
    && [ "${SAMPLE_DRIVER}" = gpu.nvidia.com ] && [ -n "${UUID}" ] \
    && [ "${SAMPLE_DRIVER} ${SAMPLE_DEVICE}" = "${DRIVER} ${DEVICE}" ]; then
  report PASS "check 3: vectorAdd passed on the device check 1 found in the ResourceSlice"
else
  report FAIL "check 3: expected vectorAdd to pass on the gpu.nvidia.com device of check 1"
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
