#!/usr/bin/env bash
# validate_argo_dra_fallback.sh -- render-argo --dra-fallback on validation_gpu_real.yaml,
# created with kubectl, runs to Succeeded: with the GPU free the gpu-detect step gets it
# (arm "free"), with it held by another claim the step falls back to dra.cpu ("held").
# ARMS picks the arms, default "free held"; SHAPE=native adds --argo-resource-claims (Argo
# v4.1.0 or later). Needs a free GPU and dra.cpu; changes no cluster configuration.
set -uo pipefail

PYTHON_BIN="${PYTHON_BIN:-python3}"
ARMS="${ARMS:-free held}"
SHAPE="${SHAPE:-podSpecPatch}"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
PLAN="${HERE}/configs/mission_plans/validation_gpu_real.yaml"
RBAC="${HERE}/manifests/k8s/argo/00-workflow-executor-rbac.yaml"
SA=orbital-workflow-runner
STEP=step-1-gpu-detect
RUN_ID="r$(date +%s)$$"
NS="argo-dra-${RUN_ID}"
WORK="$(mktemp -d)"
WATCH_PID=""
RENDER=(--dra-fallback)
[ "${SHAPE}" = native ] && RENDER+=(--argo-resource-claims)
PASS=0
FAIL=0
CLEANED=0
CLEANUP_FAILED=0

report() {
  if [ "$1" = PASS ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi
  printf '%s: %s\n' "$1" "$2"
}

stop_watch() {
  [ -n "${WATCH_PID}" ] && kill "${WATCH_PID}" 2>/dev/null
  WATCH_PID=""
}

# Signals are ignored from here on, so a later one cannot cut the namespace delete short.
cleanup() {
  trap '' INT TERM HUP
  [ "${CLEANED}" -eq 0 ] || return 0
  CLEANED=1
  stop_watch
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

# Driver, device and consumed capacity of the claim, as last seen allocated. A claim
# generated for a step Pod can be gone by the time the Workflow finishes, so the
# allocation is taken from a watch started before the bundle is created.
claim_allocation() {
  awk -F'|' -v c="$1" '$1 == c && $2 != "" {last = $2} END {print last}' "${WORK}/claims.log"
}

# $1 is free or held.
arm() {
  local label="arm $1" wf phase pod claim alloc driver device logs nodes
  echo "=== ${label} ==="
  if [ "$1" = held ]; then
    kubectl create -n "${NS}" -f - >/dev/null <<'EOF'
apiVersion: resource.k8s.io/v1
kind: ResourceClaimTemplate
metadata:
  name: holder-gpu
spec:
  spec:
    devices:
      requests:
      - name: gpu
        exactly:
          deviceClassName: gpu.nvidia.com
---
apiVersion: v1
kind: Pod
metadata:
  name: gpu-holder
spec:
  restartPolicy: Never
  containers:
  - name: c
    image: registry.k8s.io/e2e-test-images/agnhost:2.53
    command: ["sleep", "600"]
    resources:
      claims:
      - name: gpu
  resourceClaims:
  - name: gpu
    resourceClaimTemplateName: holder-gpu
EOF
    kubectl wait --for=condition=Ready pod/gpu-holder -n "${NS}" --timeout=180s >/dev/null 2>&1
    claim="$(kubectl get pod gpu-holder -n "${NS}" -o jsonpath='{.status.resourceClaimStatuses[0].resourceClaimName}' 2>/dev/null)"
    alloc="$(kubectl get resourceclaim "${claim:-none}" -n "${NS}" -o jsonpath='{.status.allocation.devices.results[0].driver} {.status.allocation.devices.results[0].device}' 2>/dev/null)"
    echo "  holder Pod claim: ${alloc:-not allocated}"
    if [ "${alloc%% *}" != gpu.nvidia.com ]; then
      report FAIL "${label}: the holder Pod did not get the GPU, so the arm was not run"
      kubectl delete pod gpu-holder -n "${NS}" --wait=true --timeout=120s >/dev/null 2>&1
      return
    fi
  fi

  : >"${WORK}/claims.log"
  kubectl get resourceclaims -n "${NS}" --watch -o jsonpath='{.metadata.name}|{range .status.allocation.devices.results[*]}{.driver} {.device} {.consumedCapacity}{end}{"\n"}' \
    >"${WORK}/claims.log" 2>/dev/null &
  WATCH_PID=$!
  sleep 2
  wf="$(kubectl create -f "${BUNDLE}" -o jsonpath='{.metadata.name}{"\n"}' 2>"${WORK}/create.err" | tail -1)"
  [ -n "${wf}" ] || sed 's/^/  /' "${WORK}/create.err"
  phase=""
  for _ in $(seq 1 150); do
    phase="$(kubectl get workflow "${wf:-none}" -n "${NS}" -o jsonpath='{.status.phase}' 2>/dev/null)"
    case "${phase}" in Succeeded|Failed|Error) break ;; esac
    sleep 2
  done
  sleep 2
  stop_watch

  kubectl get workflow "${wf:-none}" -n "${NS}" -o json >"${WORK}/wf.json" 2>/dev/null
  nodes="$("${PYTHON_BIN}" -c '
import json, sys
wf = json.load(open(sys.argv[1]))
tasks = next(t for t in wf["spec"]["templates"] if t["name"] == wf["spec"]["entrypoint"])["dag"]["tasks"]
pods = [n for n in wf.get("status", {}).get("nodes", {}).values() if n.get("type") == "Pod"]
ok = sum(n.get("phase") == "Succeeded" for n in pods)
print(f"{ok}/{len(tasks)} {len(pods)}")' "${WORK}/wf.json" 2>/dev/null)"
  pod="$(kubectl get pods -n "${NS}" -l "workflows.argoproj.io/workflow=${wf:-none}" \
    -o jsonpath="{range .items[?(@.metadata.annotations.workflows\.argoproj\.io/node-name==\"${wf}.${STEP}\")]}{.metadata.name}{end}" 2>/dev/null)"
  claim="$(kubectl get pod "${pod:-none}" -n "${NS}" -o jsonpath='{.status.resourceClaimStatuses[0].resourceClaimName}' 2>/dev/null)"
  alloc="$(claim_allocation "${claim:-none}")"
  read -r driver device _ <<<"${alloc}"
  logs="$(kubectl logs -n "${NS}" "${pod:-none}" -c main 2>/dev/null)"
  echo "  workflow ${wf:-not created}: ${phase:-unknown}, Pod nodes Succeeded ${nodes%% *}" \
    "(serviceAccountName $(kubectl get workflow "${wf:-none}" -n "${NS}" -o jsonpath='{.spec.serviceAccountName}' 2>/dev/null))"
  echo "  ${STEP} Pod ${pod:-not found}, claim ${claim:-none}: ${alloc:-no allocation seen}"
  printf '%s\n' "${logs:-no log}" | sed 's/^/  log | /'

  local nodes_ok=0
  [ "${phase}" = Succeeded ] && [ "${nodes%% *}" = 3/3 ] && [ "${nodes##* }" = 3 ] && nodes_ok=1
  if [ "$(kubectl get workflow "${wf:-none}" -n "${NS}" -o jsonpath='{.spec.serviceAccountName}' 2>/dev/null)" != "${SA}" ]; then
    nodes_ok=0
  fi
  if [ "${nodes_ok}" -eq 1 ]; then
    report PASS "${label}: Workflow Succeeded, 3/3 Pod nodes Succeeded, serviceAccountName ${SA}"
  else
    report FAIL "${label}: expected Succeeded, 3/3 Pod nodes and serviceAccountName ${SA}"
  fi
  if [ "$1" = free ]; then
    local product bus
    product="$(slice_attr "${driver}" "${device}" productName)"
    bus="$(slice_attr "${driver}" "${device}" resource.kubernetes.io/pciBusID)"
    echo "  ResourceSlice for ${device:-none}: productName ${product:-none}, pciBusID ${bus:-none}"
    if [ "${driver}" = gpu.nvidia.com ] && printf '%s\n' "${logs}" | grep -qx '\[gpu-detect\] PATH=GPU' \
       && printf '%s\n' "${logs}" | smi_shows "${product}" "${bus}"; then
      report PASS "${label}: claim on gpu.nvidia.com, PATH=GPU, nvidia-smi shows that device"
    else
      report FAIL "${label}: expected gpu.nvidia.com, PATH=GPU and nvidia-smi naming the device"
    fi
  else
    if [ "${driver}" = dra.cpu ] && [ "${alloc##* }" = '{"dra.cpu/cpu":"1"}' ] \
       && printf '%s\n' "${logs}" | grep -qx '\[gpu-detect\] PATH=CPU-FALLBACK (no GPU device)'; then
      report PASS "${label}: claim on dra.cpu consuming dra.cpu/cpu=1, PATH=CPU-FALLBACK"
    else
      report FAIL "${label}: expected dra.cpu consuming dra.cpu/cpu=1 and PATH=CPU-FALLBACK"
    fi
  fi
  if [ "${SHAPE}" = native ]; then
    kubectl get pod "${pod:-none}" -n "${NS}" -o json >"${WORK}/pod.json" 2>/dev/null
    if claim_from_template "${claim}"; then
      report PASS "${label}: the Pod's claim is the template's resourceClaims, no podSpecPatch"
    else
      report FAIL "${label}: expected the Pod's claim from the template's resourceClaims alone"
    fi
  fi

  kubectl delete -f "${BUNDLE}" --wait=true --timeout=120s >/dev/null 2>&1
  kubectl wait --for=delete pods -n "${NS}" -l "workflows.argoproj.io/workflow=${wf:-none}" --timeout=120s >/dev/null 2>&1
  if [ "$1" = held ]; then
    kubectl delete pod gpu-holder -n "${NS}" --wait=true --timeout=120s >/dev/null 2>&1
    kubectl delete resourceclaimtemplate holder-gpu -n "${NS}" --ignore-not-found >/dev/null 2>&1
  fi
}

# Whether the step Pod got claim $1 through the step template's resourceClaims, judged from
# the Workflow read back after it finished (wf.json) and the Pod (pod.json): neither the
# Workflow nor the ARGO_TEMPLATE the controller built the Pod from has a podSpecPatch.
claim_from_template() {
  "${PYTHON_BIN}" - "${BUNDLE}" "${WORK}/wf.json" "${WORK}/pod.json" "${STEP}" "$1" <<'PY'
import json, sys, yaml
bundle, wf_path, pod_path, step, claim = sys.argv[1:6]

def step_template(wf):
    spec = wf["spec"]
    tasks = next(t for t in spec["templates"] if t["name"] == spec["entrypoint"])["dag"]["tasks"]
    name = next(t["template"] for t in tasks if t["name"] == step)
    return next(t for t in spec["templates"] if t["name"] == name)

def patches(obj, path=""):
    items = obj.items() if isinstance(obj, dict) else enumerate(obj) if isinstance(obj, list) else []
    found = []
    for k, v in items:
        at = f"{path}.{k}" if isinstance(k, str) else f"{path}[{k}]"
        found += [at] if k == "podSpecPatch" else patches(v, at)
    return found

def show(value):
    return json.dumps(value, separators=(",", ":"))

try:
    docs = [d for d in yaml.safe_load_all(open(bundle)) if d]
    sent = step_template(next(d for d in docs if d["kind"] == "Workflow"))
    sent_claims = sent["container"]["resources"]["claims"]
    wf = json.load(open(wf_path))
    stored = step_template(wf)
    pod = json.load(open(pod_path))
    spec = pod["spec"]
except (OSError, ValueError, KeyError, StopIteration) as exc:
    print(f"  could not read the created objects: {exc!r}")
    sys.exit(1)
containers = spec.get("initContainers", []) + spec.get("containers", [])
env = [e.get("value", "") for c in containers for e in c.get("env", [])
       if e.get("name") == "ARGO_TEMPLATE"]
try:
    built = json.loads(env[0])
except (IndexError, ValueError):
    built = {}
main = next((c for c in spec.get("containers", []) if c.get("name") == "main"), {})
statuses = pod.get("status", {}).get("resourceClaimStatuses", [])
by_name = {s.get("name"): s.get("resourceClaimName") for s in statuses}
want = sent.get("resourceClaims")
print(f"  Workflow read back: {step} resourceClaims {show(stored.get('resourceClaims'))}, "
      f"podSpecPatch at {show(patches(wf))}")
print(f"  Pod ARGO_TEMPLATE: resourceClaims {show(built.get('resourceClaims'))}, "
      f"podSpecPatch at {show(patches(built))}")
print(f"  Pod spec.resourceClaims {show(spec.get('resourceClaims'))}, main container claims "
      f"{show(main.get('resources', {}).get('claims'))}, claim statuses {show(by_name)}")
ok = (bool(want)
      and want == stored.get("resourceClaims") == built.get("resourceClaims")
      and want == spec.get("resourceClaims")
      and not patches(wf) and not patches(built)
      and main.get("resources", {}).get("claims") == sent_claims
      and by_name.get(want[0]["name"]) == claim)
sys.exit(0 if ok else 1)
PY
}

# Whether the nvidia-smi table on stdin lists a GPU with productName $1 on PCI bus $2.
# nvidia-smi cuts long names to "NVIDIA RTX PRO 2000 Blac...", so the name is a prefix.
smi_shows() {
  "${PYTHON_BIN}" -c '
import re, sys
product, bus = sys.argv[1], sys.argv[2].lower()
for name, smi_bus in re.findall(r"^\|\s+\d+\s+(\S.*?)\s{2,}\S+\s+\|\s+([0-9A-Fa-f]+:[0-9A-Fa-f:.]+)", sys.stdin.read(), re.M):
    if product and bus and product.startswith(name.removesuffix("...")) and smi_bus.lower().endswith(":" + bus.split(":", 1)[1]):
        sys.exit(0)
sys.exit(1)' "${1:-}" "${2:-}"
}

# $1 driver, $2 device, $3 attribute: the device's attribute from its ResourceSlice.
slice_attr() {
  kubectl get resourceslices -o json 2>/dev/null | "${PYTHON_BIN}" -c '
import json, sys
for s in json.load(sys.stdin)["items"]:
    for d in s["spec"].get("devices", []):
        if s["spec"]["driver"] == sys.argv[1] and d["name"] == sys.argv[2]:
            print(d.get("attributes", {}).get(sys.argv[3], {}).get("string", ""))
' "${1:-none}" "${2:-none}" "$3" 2>/dev/null
}

INPUTS=("${PLAN}" "${RBAC}" "${HERE}/scripts/experiment_env.py")
echo "=== run ${RUN_ID} ==="
echo "  namespace=${NS} arms=${ARMS} shape=${SHAPE}"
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
echo "  argo CLI       : $(argo version --short 2>/dev/null | head -1 || echo unknown)"
echo

echo "=== preconditions ==="
PRE_OK=1
for a in ${ARMS}; do
  case "${a}" in free|held) ;; *) echo "  unknown arm '${a}' (free, held)"; PRE_OK=0 ;; esac
done
case "${SHAPE}" in podSpecPatch|native) ;; *) echo "  unknown shape '${SHAPE}' (podSpecPatch, native)"; PRE_OK=0 ;; esac
if [ "${SHAPE}" = native ]; then
  # Template resourceClaims arrived in v4.1.0; an older controller ignores the field.
  CONTROLLERS="$(kubectl get pods -A -o jsonpath='{range .items[*]}{range .spec.containers[*]}{.image}{"\n"}{end}{end}' 2>/dev/null \
    | grep -E '(^|/)workflow-controller[:@]' | sort -u)"
  echo "  workflow-controller images: $(printf '%s' "${CONTROLLERS:-none}" | tr '\n' ' ')"
  if ! printf '%s\n' "${CONTROLLERS}" | "${PYTHON_BIN}" -c '
import re, sys
images = sys.stdin.read().split()
old = []
for image in images:
    name = image.split("@")[0]
    tag = name.rsplit(":", 1)[1] if ":" in name.rsplit("/", 1)[-1] else ""
    m = re.fullmatch(r"v(\d+)\.(\d+)\.(\d+)", tag)
    if not m or tuple(map(int, m.groups())) < (4, 1, 0):
        old.append(image + " (" + (tag or "digest only, no version tag") + ")")
for image in old:
    print(f"  not v4.1.0 or later: {image}")
sys.exit(0 if images and not old else 1)'; then
    echo "  SHAPE=native needs every workflow-controller at v4.1.0 or later"; PRE_OK=0
  fi
fi
for class in gpu.nvidia.com dra.cpu; do
  kubectl get deviceclass "${class}" >/dev/null 2>&1 || { echo "  no DeviceClass ${class}"; PRE_OK=0; }
done
HELD="$(kubectl get resourceclaims -A -o jsonpath='{range .items[*]}{range .status.allocation.devices.results[*]}{.driver}{"\n"}{end}{end}' 2>/dev/null)"
for driver in gpu.nvidia.com dra.cpu; do
  n="$(printf '%s\n' "${HELD}" | grep -c "^${driver}\$")"
  echo "  ${driver} claims already allocated: ${n}"
  [ "${n}" -eq 0 ] || PRE_OK=0
done
command -v opa >/dev/null 2>&1 || { echo "  no opa on PATH (the policy gate needs it)"; PRE_OK=0; }
command -v argo >/dev/null 2>&1 || { echo "  no argo on PATH (--argo-lint needs it)"; PRE_OK=0; }
if [ "${PRE_OK}" -ne 1 ]; then
  report FAIL "preconditions not met; nothing was run"
  echo "PASS: ${PASS}  FAIL: ${FAIL}"
  echo "RESULT: FAIL"
  exit 1
fi
echo

kubectl create namespace "${NS}" >/dev/null || { report FAIL "creating ${NS}"; echo "RESULT: FAIL"; exit 1; }
sed -E "s/^([[:space:]]*namespace:) orbital-demo\$/\1 ${NS}/" "${RBAC}" | kubectl apply -f - >/dev/null \
  || { report FAIL "applying the executor RBAC"; echo "RESULT: FAIL"; exit 1; }

echo "=== render-argo ${RENDER[*]} --service-account ${SA} --argo-lint ==="
if ! PYTHONPATH="${HERE}/src" "${PYTHON_BIN}" -m orbital_mission_compiler.cli render-argo \
    --input "${PLAN}" --output-dir "${WORK}/render" "${RENDER[@]}" --namespace "${NS}" \
    --service-account "${SA}" --argo-lint --policy-engine opa \
    >"${WORK}/render.json" 2>"${WORK}/render.err"; then
  sed 's/^/  /' "${WORK}/render.json" "${WORK}/render.err"
  report FAIL "render-argo failed"
  echo "PASS: ${PASS}  FAIL: ${FAIL}"
  echo "RESULT: FAIL"
  exit 1
fi
BUNDLE="$(ls "${WORK}"/render/*.yaml)"
echo "  $(basename "${BUNDLE}"): $("${PYTHON_BIN}" -c '
import sys, yaml
docs = [d for d in yaml.safe_load_all(open(sys.argv[1])) if d]
print(", ".join(d["kind"] + " " + d["metadata"]["name"] for d in docs))' "${BUNDLE}")"
echo "  lint: $("${PYTHON_BIN}" -c 'import json,sys; print(json.load(open(sys.argv[1]))["lint"])' "${WORK}/render.json")"

for a in ${ARMS}; do
  arm "${a}"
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
