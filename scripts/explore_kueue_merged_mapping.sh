#!/usr/bin/env bash
# explore_kueue_merged_mapping.sh -- what Kueue does with a firstAvailable claim whose
# gpu.nvidia.com and dra.cpu alternatives map to one logical resource. Rewrites Kueue's
# deviceClassMappings and restarts its controller, then restores both from backups in
# KUEUE_BACKUP_DIR (an empty directory) and fails unless they match. Usage is in
# manifests/k8s/kueue/dra-unified/README.md.
set -uo pipefail

PYTHON_BIN="${PYTHON_BIN:-python3}"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
SRC="${HERE}/manifests/k8s/kueue/dra-unified"
BACKUP="${KUEUE_BACKUP_DIR:-}"
MERGED=dra.accelerator
KNS=kueue-system
CM=kueue-manager-config
DEPLOY=kueue-controller-manager
RUN_ID="r$(date +%s)$$"
NS="merged-${RUN_ID}"
CQ="merged-cq-${RUN_ID}"
FLAVOR="merged-flavor-${RUN_ID}"
WORK="$(mktemp -d)"
CHANGED=0
RESTORED=0
FINISHED=0
PASS=0
FAIL=0

report() {
  if [ "$1" = PASS ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi
  printf '%s: %s\n' "$1" "$2"
}

summary() {
  FINISHED=1
  echo
  echo "PASS: ${PASS}  FAIL: ${FAIL}"
  if [ "${FAIL}" -eq 0 ]; then echo "RESULT: PASS"; return 0; fi
  echo "RESULT: FAIL"
  return 1
}

request_deletes() {
  kubectl delete clusterqueue "${CQ}" --ignore-not-found --wait=false >/dev/null 2>&1
  kubectl delete resourceflavor "${FLAVOR}" --ignore-not-found --wait=false >/dev/null 2>&1
  kubectl delete namespace "${NS}" --ignore-not-found --wait=false >/dev/null 2>&1
}

delete_test_objects() {
  request_deletes
  kubectl wait --for=delete "namespace/${NS}" --timeout=180s >/dev/null 2>&1
}

# Ready means the rollout finished and the webhook answers a server-side dry run.
wait_ready() {
  kubectl -n "${KNS}" rollout status "deployment/${DEPLOY}" --timeout=300s >/dev/null 2>&1 || return 1
  for _ in $(seq 1 60); do
    kubectl create --dry-run=server -f - >/dev/null 2>&1 <<EOF && return 0
apiVersion: kueue.x-k8s.io/v1beta2
kind: ResourceFlavor
metadata:
  name: ${FLAVOR}-probe
EOF
    sleep 2
  done
  return 1
}

restore() {
  [ "${CHANGED}" -eq 1 ] && [ "${RESTORED}" -eq 0 ] || return 0
  RESTORED=1
  local cm_patched=1 deploy_patched=1
  # Both patches go out before anything is printed.
  kubectl -n "${KNS}" patch configmap "${CM}" --type=json \
    --patch-file "${BACKUP}/restore-configmap.json" >/dev/null 2>&1 || cm_patched=0
  kubectl -n "${KNS}" patch deployment "${DEPLOY}" --type=json \
    --patch-file "${BACKUP}/restore-deployment.json" >/dev/null 2>&1 || deploy_patched=0
  # Before the rollout wait, which a SIGKILL from the runner's timeout may cut.
  request_deletes
  echo "=== restore ==="
  [ "${cm_patched}" -eq 1 ] || echo "  ConfigMap patch failed"
  [ "${deploy_patched}" -eq 1 ] || echo "  Deployment patch failed"
  if wait_ready; then
    report PASS "restore: controller Ready ($(kubectl -n "${KNS}" get pods -l control-plane=controller-manager -o jsonpath='{.items[*].metadata.name}'))"
  else
    report FAIL "restore: controller not Ready within the timeouts"
  fi
  kubectl -n "${KNS}" get configmap "${CM}" -o json >"${WORK}/live-configmap.json"
  kubectl -n "${KNS}" get deployment "${DEPLOY}" -o json >"${WORK}/live-deployment.json"
  for what in configmap:data deployment:spec; do
    if "${PYTHON_BIN}" - "${BACKUP}/backup-${what%%:*}.json" "${WORK}/live-${what%%:*}.json" "${what##*:}" <<'PY2'
import hashlib, json, sys
before, live = (json.load(open(p))[sys.argv[3]] for p in sys.argv[1:3])
h = lambda x: hashlib.sha256(json.dumps(x, sort_keys=True).encode()).hexdigest()[:16]
print(f"  {sys.argv[3]}: backup {h(before)}, live {h(live)}")
sys.exit(before != live)
PY2
    then
      report PASS "restore: the live ${what%%:*} ${what##*:} equals the backup"
    else
      report FAIL "restore: the live ${what%%:*} ${what##*:} differs from the backup"
    fi
  done
}

# Restoring Kueue comes first and must finish: a second signal, or a stdout
# whose reader has gone, would otherwise stop it.
on_exit() {
  local status=$?
  trap '' PIPE INT TERM HUP
  case "${status}" in 129|130|141|143) report FAIL "interrupted (exit ${status})" ;; esac
  restore
  delete_test_objects
  [ "${FINISHED}" -eq 1 ] || summary
  rm -rf "${WORK}"
}
trap on_exit EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 141' PIPE
trap 'exit 143' TERM

render() {
  sed -E \
    -e "s/^([[:space:]]*)namespace: dra-unified\$/\1namespace: ${NS}/" \
    "${SRC}/$1"
}

conditions() {
  kubectl get workloads -n "${NS}" -l "kueue.x-k8s.io/job-uid=$1" \
    -o jsonpath='{range .items[0].status.conditions[*]}{.type}={.status} {.reason}: {.message}{"\n"}{end}' 2>/dev/null
}

# Driver, request, device and consumed capacity of a Pod's claim.
pod_allocation() {
  local claim
  claim="$(kubectl get pod "$1" -n "${NS}" -o jsonpath='{.status.resourceClaimStatuses[0].resourceClaimName}' 2>/dev/null)"
  kubectl get resourceclaim "${claim}" -n "${NS}" \
    -o jsonpath='{range .status.allocation.devices.results[*]}{.driver} {.request} {.device} {.consumedCapacity}{end}' 2>/dev/null
}

# Submit the dra-unified firstAvailable Job and record what Kueue and the scheduler do.
probe() {
  local label="$1" job uid admitted="" pod="" charged allocation usage
  echo "=== ${label} ==="
  job="$(render 05-firstavailable-job-kueue.yaml | kubectl create -f - -o jsonpath='{.metadata.name}')"
  uid="$(kubectl get job "${job}" -n "${NS}" -o jsonpath='{.metadata.uid}')"
  for _ in $(seq 1 45); do
    admitted="$(kubectl get workloads -n "${NS}" -l "kueue.x-k8s.io/job-uid=${uid}" \
      -o jsonpath='{.items[0].status.conditions[?(@.type=="Admitted")].status}' 2>/dev/null)"
    [ "${admitted}" = True ] && break
    sleep 2
  done
  conditions "${uid}" | sed 's/^/  /'
  charged="$(kubectl get workloads -n "${NS}" -l "kueue.x-k8s.io/job-uid=${uid}" \
    -o jsonpath='{.items[0].status.admission.podSetAssignments[0].resourceUsage}' 2>/dev/null)"
  echo "  charged: ${charged}"
  echo "  requested: $(kubectl get workloads -n "${NS}" -l "kueue.x-k8s.io/job-uid=${uid}" \
    -o jsonpath='{.items[0].status.resourceRequests}' 2>/dev/null)"
  if [ "${admitted}" = True ]; then
    for _ in $(seq 1 30); do
      pod="$(kubectl get pods -n "${NS}" -l "batch.kubernetes.io/job-name=${job}" -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)"
      [ -n "${pod}" ] && break
      sleep 1
    done
    kubectl wait --for=condition=Ready "pod/${pod}" -n "${NS}" --timeout=120s >/dev/null 2>&1 \
      || echo "  ${pod} not Ready: $(kubectl get pod "${pod}" -n "${NS}" -o jsonpath='{.status.conditions[?(@.type=="PodScheduled")].message}' 2>/dev/null)"
    allocation="$(pod_allocation "${pod}")"
    echo "  pod ${pod}: ${allocation}"
    # Read after the Pod is Ready: read at admission it showed 0 while the Workload held quota.
    usage="$(kubectl get clusterqueue "${CQ}" \
      -o jsonpath='{range .status.flavorsUsage[*].resources[*]}{.name}={.total} {end}' 2>/dev/null)"
    echo "  ClusterQueue usage: ${usage}"
    if [ -n "${pod}" ] && [ -n "${allocation}" ] && [ -n "${charged}" ] \
        && [[ "${usage}" == *"${MERGED}=1"* ]]; then
      report PASS "${label}: admitted; charge, usage and allocation recorded"
    else
      report FAIL "${label}: admitted, but the Pod, its device, the charge or the usage is missing"
    fi
  elif conditions "${uid}" | grep -q '^QuotaReserved=False'; then
    report PASS "${label}: not admitted after 90s; conditions recorded"
  else
    report FAIL "${label}: no Admitted or QuotaReserved condition after 90s"
  fi
  kubectl delete job "${job}" -n "${NS}" --cascade=foreground --wait=true --timeout=120s >/dev/null 2>&1
  kubectl wait --for=delete resourceclaims --all -n "${NS}" --timeout=120s >/dev/null 2>&1
}

INPUTS=("${SRC}/02-resourceclaimtemplates.yaml" "${SRC}/05-firstavailable-job-kueue.yaml")
echo "=== run ${RUN_ID} ==="
echo "  namespace=${NS} clusterQueue=${CQ} merged resource=${MERGED} backups=${BACKUP:-unset}"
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
echo "  kueue image    : $(kubectl get deployment -n "${KNS}" "${DEPLOY}" -o jsonpath='{.spec.template.spec.containers[?(@.name=="manager")].image}' 2>/dev/null || echo unknown)"
echo "  kueue args     : $(kubectl get deployment -n "${KNS}" "${DEPLOY}" -o jsonpath='{.spec.template.spec.containers[?(@.name=="manager")].args}' 2>/dev/null || echo unknown)"
echo "  gpu driver     : $(kubectl get pods -A -l app.kubernetes.io/name=dra-driver-nvidia-gpu -o jsonpath='{.items[0].spec.containers[0].image}' 2>/dev/null || echo unknown)"
echo "  cpu driver     : $(kubectl get pods -A -l app.kubernetes.io/name=dra-driver-cpu -o jsonpath='{.items[0].spec.containers[0].image}' 2>/dev/null || echo unknown)"
echo "  devices        : $(kubectl get resourceslices -o jsonpath='{range .items[*]}{.spec.driver}:{range .spec.devices[*]}{.name},{end} {end}' 2>/dev/null || echo unknown)"
echo

echo "=== preconditions ==="
PRE_OK=1
if [ -z "${BACKUP}" ] || [ ! -d "${BACKUP}" ] || [ ! -w "${BACKUP}" ]; then
  echo "  KUEUE_BACKUP_DIR must name a writable directory"; PRE_OK=0
elif [ -n "$(ls -A "${BACKUP}")" ]; then
  # A backup left there may be the only copy of the original configuration.
  echo "  KUEUE_BACKUP_DIR is not empty; refusing to write over an earlier backup"; PRE_OK=0
fi
for class in gpu.nvidia.com dra.cpu; do
  kubectl get deviceclass "${class}" >/dev/null 2>&1 || { echo "  no DeviceClass ${class}"; PRE_OK=0; }
done
GPU_HELD="$(kubectl get resourceclaims -A -o jsonpath='{range .items[*]}{range .status.allocation.devices.results[*]}{.driver}{"\n"}{end}{end}' 2>/dev/null | grep -c '^gpu.nvidia.com$')"
echo "  GPU claims already allocated: ${GPU_HELD}"
[ "${GPU_HELD}" -eq 0 ] || PRE_OK=0
kubectl -n "${KNS}" rollout status "deployment/${DEPLOY}" --timeout=10s >/dev/null 2>&1 \
  || { echo "  ${DEPLOY} is not rolled out"; PRE_OK=0; }
if [ "${PRE_OK}" -eq 1 ]; then
  kubectl -n "${KNS}" get configmap "${CM}" -o yaml >"${BACKUP}/backup-configmap.yaml" \
    && kubectl -n "${KNS}" get configmap "${CM}" -o json >"${BACKUP}/backup-configmap.json" \
    && kubectl -n "${KNS}" get deployment "${DEPLOY}" -o yaml >"${BACKUP}/backup-deployment.yaml" \
    && kubectl -n "${KNS}" get deployment "${DEPLOY}" -o json >"${BACKUP}/backup-deployment.json" \
    || { echo "  could not write the backups"; PRE_OK=0; }
fi
# The change, the restore patches and the check that nothing else changes. The block
# must read exactly as below, so the edit is a known text replacement.
if [ "${PRE_OK}" -eq 1 ] && ! "${PYTHON_BIN}" - "${BACKUP}" "${WORK}" "${MERGED}" <<'PY'
import difflib, json, sys, yaml
b, w, merged = sys.argv[1:4]
KEY = "controller_manager_config.yaml"
OLD = """resources:
  deviceClassMappings:
  - name: dra.gpu.nvidia.com
    deviceClassNames:
    - gpu.nvidia.com
  - name: dra.cpu
    deviceClassNames:
    - dra.cpu
"""
NEW = f"""resources:
  deviceClassMappings:
  - name: {merged}
    deviceClassNames:
    - gpu.nvidia.com
    - dra.cpu
"""
cm = json.load(open(f"{b}/backup-configmap.json"))
old = cm["data"][KEY]
if old.count(OLD) != 1:
    print("  the deviceClassMappings block is not the expected one; nothing changed")
    sys.exit(1)
new = old.replace(OLD, NEW)
want = yaml.safe_load(old)
want["resources"]["deviceClassMappings"] = [
    {"name": merged, "deviceClassNames": ["gpu.nvidia.com", "dra.cpu"]}]
assert yaml.safe_load(new) == want, "the edit changed more than the mapping"
def save(path, obj):
    with open(path, "w", encoding="utf-8") as f:
        json.dump(obj, f)

patch = lambda v: [{"op": "test", "path": "/data/" + KEY, "value": old if v == new else new},
                   {"op": "replace", "path": "/data/" + KEY, "value": v}]
save(f"{w}/apply-configmap.json", patch(new))
save(f"{b}/restore-configmap.json", patch(old))
ann = json.load(open(f"{b}/backup-deployment.json"))["spec"]["template"]["metadata"].get(
    "annotations", {})
path = "/spec/template/metadata/annotations/kubectl.kubernetes.io~1restartedAt"
before = ann.get("kubectl.kubernetes.io/restartedAt")
save(f"{b}/restore-deployment.json", [{"op": "replace", "path": path, "value": before}]
     if before else [{"op": "remove", "path": path}])
print("  change to data." + KEY + ":")
for line in difflib.unified_diff(old.splitlines(), new.splitlines(), "backup", "applied",
                                 lineterm="", n=1):
    print("    " + line)
print(f"  restartedAt before the run: {before}")
PY
then
  PRE_OK=0
fi
if [ "${PRE_OK}" -ne 1 ]; then
  report FAIL "preconditions not met; nothing was changed"
  exit 1
fi
(cd "${BACKUP}" && sha256sum backup-* restore-*) | sed 's/^/  backup /'
echo "  restore by hand, if this run cannot:"
echo "    kubectl -n ${KNS} patch configmap ${CM} --type=json --patch-file ${BACKUP}/restore-configmap.json"
echo "    kubectl -n ${KNS} patch deployment ${DEPLOY} --type=json --patch-file ${BACKUP}/restore-deployment.json"
echo "    kubectl -n ${KNS} rollout status deployment/${DEPLOY}"
echo

echo "=== apply the merged mapping ==="
CHANGED=1
if ! kubectl -n "${KNS}" patch configmap "${CM}" --type=json --patch-file "${WORK}/apply-configmap.json" >/dev/null \
   || ! kubectl -n "${KNS}" rollout restart "deployment/${DEPLOY}" >/dev/null; then
  report FAIL "could not apply the change"
  exit 1
fi
if wait_ready; then
  report PASS "controller Ready with ${MERGED}=gpu.nvidia.com,dra.cpu ($(kubectl -n "${KNS}" get pods -l control-plane=controller-manager -o jsonpath='{.items[*].metadata.name}'))"
else
  report FAIL "controller not Ready with the merged mapping"
  kubectl -n "${KNS}" get pods -l control-plane=controller-manager --no-headers 2>&1 | sed 's/^/  /'
  kubectl -n "${KNS}" logs "deployment/${DEPLOY}" --tail=20 2>&1 | sed 's/^/  log: /'
  exit 1
fi
echo

kubectl create namespace "${NS}" >/dev/null
kubectl apply -f - >/dev/null <<EOF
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
  - coveredResources: ["cpu", "memory", "${MERGED}"]
    flavors:
    - name: ${FLAVOR}
      resources:
      - name: cpu
        nominalQuota: "4"
      - name: memory
        nominalQuota: "4Gi"
      - name: ${MERGED}
        nominalQuota: "1"
---
apiVersion: kueue.x-k8s.io/v1beta2
kind: LocalQueue
metadata:
  name: dra-unified-lq
  namespace: ${NS}
spec:
  clusterQueue: ${CQ}
EOF
render 02-resourceclaimtemplates.yaml | kubectl apply -f - >/dev/null

probe "probe A: GPU free"

# The holder is outside Kueue, so the queue's one unit of quota stays free for probe B.
kubectl create -n "${NS}" -f - >/dev/null <<'EOF'
apiVersion: resource.k8s.io/v1
kind: ResourceClaimTemplate
metadata:
  name: hold-gpu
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
    resourceClaimTemplateName: hold-gpu
EOF
kubectl wait --for=condition=Ready pod/gpu-holder -n "${NS}" --timeout=180s >/dev/null 2>&1
HOLDER="$(pod_allocation gpu-holder)"
echo "  gpu-holder: ${HOLDER}"
case "${HOLDER}" in
  gpu.nvidia.com\ *) probe "probe B: GPU held by a Pod outside Kueue" ;;
  *) report FAIL "probe B: gpu-holder has no gpu.nvidia.com device; not run" ;;
esac
kubectl delete pod gpu-holder -n "${NS}" --wait=true --timeout=120s >/dev/null 2>&1
echo

delete_test_objects
restore
summary
