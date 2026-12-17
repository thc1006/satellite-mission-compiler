#!/usr/bin/env bash
# explore_kueue_merged_mapping.sh -- what Kueue does with a firstAvailable claim whose
# gpu.nvidia.com and dra.cpu alternatives map to one logical resource. Rewrites Kueue's
# deviceClassMappings and restarts its controller, then restores both from backups in
# KUEUE_BACKUP_DIR (an empty directory) and fails unless the ConfigMap, the Deployment and
# the running controller are back. Usage is in manifests/k8s/kueue/dra-unified/README.md.
set -uo pipefail

PYTHON_BIN="${PYTHON_BIN:-python3}"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
SRC="${HERE}/manifests/k8s/kueue/dra-unified"
BACKUP="${KUEUE_BACKUP_DIR:-}"
MERGED=dra.accelerator
KNS=kueue-system
CM=kueue-manager-config
DEPLOY=kueue-controller-manager
PULL_POD=kueue-image-pull
RUN_ID="r$(date +%s)$$"
NS="merged-${RUN_ID}"
CQ="merged-cq-${RUN_ID}"
FLAVOR="merged-flavor-${RUN_ID}"
WORK="$(mktemp -d)"
LEASE=""
ORIG_HASH=""
CHANGED=0
RESTORED=0
RESTORE_OK=0
# What the restore saw, for the advice printed when it fails.
CM_PATCH_ERR=""
PATCH_TRIES=5
NEW_HASH=""
# Set by the restore: the controller Pods not shown to run the backup's mappings, and
# those whose log could not be read.
STALE_PODS=""
UNREAD_PODS=""
DEPLOY_PATCH_ERR=""
RESTORE_READY=0
FINISHED=0
CLEANUP_FAILED=0
PASS=0
FAIL=0

report() {
  if [ "$1" = PASS ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); fi
  printf '%s: %s\n' "$1" "$2"
}

now() { date -u +%H:%M:%SZ; }

CM_RESTORE="kubectl -n ${KNS} patch configmap ${CM} --type=json --patch-file ${BACKUP}/restore-configmap.json"
DEPLOY_RESTORE="kubectl -n ${KNS} patch deployment ${DEPLOY} --type=json --patch-file ${BACKUP}/restore-deployment.json"

# Cluster-scoped first: they outlive a namespace delete that never finishes.
request_deletes() {
  kubectl delete "clusterqueue/${CQ}" "resourceflavor/${FLAVOR}" --ignore-not-found --wait=false >/dev/null 2>&1
  kubectl delete namespace "${NS}" --ignore-not-found --wait=false >/dev/null 2>&1
}

delete_test_objects() {
  local objs=("clusterqueue/${CQ}" "resourceflavor/${FLAVOR}" "namespace/${NS}") left
  request_deletes
  kubectl wait --for=delete "namespace/${NS}" --timeout=180s >/dev/null 2>&1
  kubectl wait --for=delete "${objs[@]}" --timeout=60s >/dev/null 2>&1
  if ! left="$(kubectl get "${objs[@]}" --ignore-not-found -o name 2>/dev/null)"; then
    CLEANUP_FAILED=1
    echo "  cleanup: could not check what run ${RUN_ID} left behind"
  elif [ -n "${left}" ]; then
    CLEANUP_FAILED=1
    echo "  cleanup: still present: $(printf '%s' "${left}" | tr '\n' ' ')"
  else
    echo "  cleanup: none left of ${objs[*]}"
  fi
}

# name|pod-template-hash|Ready|node|imageID|deletionTimestamp|uid|containerID|startedAt|
# waiting reason|waiting message, one controller Pod a line.
controller_pods() {
  kubectl -n "${KNS}" get pods -l control-plane=controller-manager -o jsonpath='{range .items[*]}{.metadata.name}|{.metadata.labels.pod-template-hash}|{.status.conditions[?(@.type=="Ready")].status}|{.spec.nodeName}|{.status.containerStatuses[0].imageID}|{.metadata.deletionTimestamp}|{.metadata.uid}|{.status.containerStatuses[0].containerID}|{.status.containerStatuses[0].state.running.startedAt}|{.status.containerStatuses[0].state.waiting.reason}|{.status.containerStatuses[0].state.waiting.message}{"\n"}{end}' 2>/dev/null
}

lease_holder() {
  kubectl -n "${KNS}" get lease "${LEASE}" -o jsonpath='{.spec.holderIdentity}' 2>/dev/null
}

# uid|containerID of each controller container, the identity a restart changes.
container_keys() {
  controller_pods | awk -F'|' 'NF {print $7 "|" $8}'
}

containers() {
  controller_pods | awk -F'|' 'NF {printf "%s uid %s %s started %s; ", $1, $7, $8, $9}'
}

# Reads a controller log on stdin and the ConfigMap JSON named by argv[1], and prints
# what the first "Configuration loaded" entry holds. Kueue logs it once at start at V(1),
# so at --zap-log-level=1 or higher. Exits 0 if its deviceClassMappings are that
# ConfigMap's, 1 if they differ, 2 if the entry does not parse, 3 if there is none.
LOADED_PY='
import json, sys, yaml
mappings = lambda cfg: cfg["resources"]["deviceClassMappings"]
show = lambda ms: " ".join(m["name"] + "=" + ",".join(m["deviceClassNames"]) for m in ms)
want = mappings(yaml.safe_load(json.load(open(sys.argv[1]))["data"]["controller_manager_config.yaml"]))
for line in sys.stdin:
    if "\"Configuration loaded\"" not in line:
        continue
    try:
        got = mappings(yaml.safe_load(json.loads(line)["config"]))
        print("loaded " + show(got))
    except (ValueError, KeyError, TypeError, AttributeError, yaml.YAMLError) as e:
        print("Configuration loaded entry unparseable: " + type(e).__name__)
        sys.exit(2)
    sys.exit(0 if got == want else 1)
print("no Configuration loaded entry in its log")
sys.exit(3)'

# $1 a controller Pod, $2 a ConfigMap JSON file. Prints what the Pod's log shows and exits
# as LOADED_PY does, or 4 with kubectl's error when the log cannot be read.
loaded_from() {
  if ! kubectl -n "${KNS}" logs "$1" -c manager >"${WORK}/log" 2>"${WORK}/log.err"; then
    echo "could not read its log: $(tr '\n' ' ' <"${WORK}/log.err" | sed 's/ *$//')"
    return 4
  fi
  "${PYTHON_BIN}" -c "${LOADED_PY}" "$2" <"${WORK}/log"
}

# Sets STALE_PODS to the controller Pods not shown to run the backup's mappings and
# UNREAD_PODS to those whose log could not be read. A container that ran before the change
# loaded the backup's mappings then. Any other must log them: kubelet
# refreshes a ConfigMap volume only on a later Pod sync and binds the subPath after the
# image pull, so a container started after the restore can still bind the merged file.
check_containers() {
  local name key seen
  STALE_PODS=""
  UNREAD_PODS=""
  while read -r name key; do
    if grep -qxF "${key}" "${WORK}/containers-before"; then
      echo "    ${name}: the container that ran before the change"
      continue
    fi
    seen="$(loaded_from "${name}" "${BACKUP}/backup-configmap.json")"
    case $? in
      0) echo "    ${name}: ${seen}" ;;
      4) echo "    ${name}: ${seen}"; UNREAD_PODS="${UNREAD_PODS}${name} " ;;
      *) echo "    ${name}: ${seen}, not the backup's"; STALE_PODS="${STALE_PODS}${name} " ;;
    esac
  done < <(controller_pods | awk -F'|' 'NF {print $1 " " $7 "|" $8}')
}

image_ids() {
  controller_pods | awk -F'|' 'NF {printf "%s=%s ", $1, $5}'
}

# The pod-template-hash of the ReplicaSet the Deployment's current revision runs, once the
# Deployment controller has seen the latest spec; empty if that does not happen in 60 s.
current_hash() {
  local gen obs rev
  for _ in $(seq 1 30); do
    read -r gen obs rev <<<"$(kubectl -n "${KNS}" get deployment "${DEPLOY}" -o jsonpath='{.metadata.generation} {.status.observedGeneration} {.metadata.annotations.deployment\.kubernetes\.io/revision}' 2>/dev/null)"
    if [ -n "${rev:-}" ] && [ "${gen:-}" = "${obs:-}" ]; then
      kubectl -n "${KNS}" get replicasets -l control-plane=controller-manager -o jsonpath='{range .items[*]}{.metadata.annotations.deployment\.kubernetes\.io/revision} {.metadata.labels.pod-template-hash}{"\n"}{end}' 2>/dev/null \
        | awk -v rev="${rev}" '$1 == rev {print $2; exit}'
      return
    fi
    sleep 2
  done
}

webhook_answers() {
  for _ in $(seq 1 30); do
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

# $1 the pod-template-hash every controller Pod must carry, $2 the number of 2 s polls.
# Ready: at least one Pod, all from $1, Ready and not deleting, one holding the leader
# lease, and the webhook answering. Rollout status can finish while another ReplicaSet's
# Pod is still listed and before the new Pod holds the lease.
controller_ready() {
  local want="$1" pods holder seen last="" i
  for i in $(seq 1 "$2"); do
    pods="$(controller_pods)"
    holder="$(lease_holder)"
    seen="$(printf '%s\n' "${pods}" | awk -F'|' 'NF {printf "%s %s Ready=%s%s%s; ", $1, $2, $3,
      ($6 == "" ? "" : " deleting"), ($10 == "" ? "" : " " $10)}')lease ${holder:-unread}"
    if [ "${seen}" != "${last}" ]; then echo "  $(now) ${seen}"; last="${seen}"; fi
    # The holder identity is <pod name>_<uuid>.
    if printf '%s\n' "${pods}" | awk -F'|' -v want="${want}" -v leader="${holder%%_*}" '
        NF { n++; if ($2 != want || $3 != "True" || $6 != "") bad = 1; if ($1 == leader) led = 1 }
        END { exit !(n > 0 && !bad && led) }'; then
      webhook_answers && return 0
      echo "  the webhook did not answer a server-side dry run in 60 s"
      return 1
    fi
    [ "${i}" -eq "$2" ] || sleep 2
  done
  return 1
}

# $1 configmap|deployment, $2 data|spec: whether the live $2 equals the backup's. Prints
# both digests; fails if they differ or the object cannot be read.
matches_backup() {
  local name="${CM}"
  [ "$1" = configmap ] || name="${DEPLOY}"
  kubectl -n "${KNS}" get "$1" "${name}" -o json >"${WORK}/live-$1.json" 2>/dev/null || return 1
  "${PYTHON_BIN}" - "${BACKUP}/backup-$1.json" "${WORK}/live-$1.json" "$2" <<'PY2'
import hashlib, json, sys
before, live = (json.load(open(p))[sys.argv[3]] for p in sys.argv[1:3])
h = lambda x: hashlib.sha256(json.dumps(x, sort_keys=True).encode()).hexdigest()[:16]
print(f"  {sys.argv[3]}: backup {h(before)}, live {h(live)}")
sys.exit(before != live)
PY2
}

# $1 the object, $2 the patch file. Up to PATCH_TRIES tries 2 s apart; prints the last error.
patch_back() {
  local err i
  for i in $(seq 1 "${PATCH_TRIES}"); do
    err="$(kubectl -n "${KNS}" patch "$1" --type=json --patch-file "$2" 2>&1 >/dev/null)" && return 0
    [ "${i}" -eq "${PATCH_TRIES}" ] || sleep 2
  done
  printf '%s' "${err:-failed}"
  return 1
}

restore() {
  [ "${CHANGED}" -eq 1 ] && [ "${RESTORED}" -eq 0 ] || return 0
  RESTORED=1
  local fails="${FAIL}" what
  # The controller reads its configuration only when it starts, so the Deployment is rolled
  # back only onto a restored ConfigMap. The patch's JSON test fails on a ConfigMap that
  # already equals the backup, as after a failed apply.
  if ! CM_PATCH_ERR="$(patch_back "configmap/${CM}" "${BACKUP}/restore-configmap.json")" \
      && matches_backup configmap data >/dev/null; then
    CM_PATCH_ERR=""
  fi
  if [ -z "${CM_PATCH_ERR}" ]; then
    DEPLOY_PATCH_ERR="$(patch_back "deployment/${DEPLOY}" "${BACKUP}/restore-deployment.json")"
  fi
  # Before the rollout wait, which a SIGKILL from the runner's timeout may cut.
  request_deletes
  echo "=== restore ==="
  if [ -n "${CM_PATCH_ERR}" ]; then
    echo "  ConfigMap patch failed ${PATCH_TRIES} times: ${CM_PATCH_ERR}; Deployment not patched"
    report FAIL "restore: the ConfigMap is not restored, so the controller was left on the merged mapping"
  elif [ -n "${DEPLOY_PATCH_ERR}" ]; then
    echo "  Deployment patch failed ${PATCH_TRIES} times: ${DEPLOY_PATCH_ERR}"
    report FAIL "restore: the Deployment is not patched back, so the controller was left on the merged mapping"
  elif controller_ready "${ORIG_HASH}" 150; then
    RESTORE_READY=1
    report PASS "restore: every controller Pod is from ReplicaSet ${ORIG_HASH} and Ready, one holds ${LEASE}"
  else
    report FAIL "restore: the controller is not back on ReplicaSet ${ORIG_HASH} alone with the lease after 300s"
  fi
  if [ "${RESTORE_READY}" -eq 1 ]; then
    echo "  controller containers after the restore: $(containers)"
    check_containers
    [ -z "${UNREAD_PODS}" ] || report FAIL "restore: could not read the log of ${UNREAD_PODS}so its mappings are unknown"
    [ -z "${STALE_PODS}" ] || report FAIL "restore: ${STALE_PODS}not shown to run the backup's deviceClassMappings"
    if [ -z "${STALE_PODS}${UNREAD_PODS}" ]; then
      report PASS "restore: every controller container ran before the change or logged the backup's deviceClassMappings"
    fi
  fi
  echo "  controller imageID after the restore: $(image_ids)"
  for what in configmap:data deployment:spec; do
    if matches_backup "${what%%:*}" "${what##*:}"; then
      report PASS "restore: the live ${what%%:*} ${what##*:} equals the backup"
    else
      report FAIL "restore: the live ${what%%:*} ${what##*:} differs from the backup"
    fi
  done
  [ "${FAIL}" -ne "${fails}" ] || RESTORE_OK=1
}

# Advice from what the restore saw, for an operator who finishes it by hand.
explain_not_restored() {
  local restart="kubectl -n ${KNS} delete pod -l control-plane=controller-manager" name
  echo "  Kueue configuration: NOT restored"
  echo "  backups: ${BACKUP}/backup-configmap.yaml ${BACKUP}/backup-deployment.yaml"
  echo "  controller Pods, ReplicaSet ${ORIG_HASH} wanted alone:"
  controller_pods | awk -F'|' 'NF {printf "    %s ReplicaSet %s Ready=%s%s%s\n", $1, $2, $3,
    ($6 == "" ? "" : " deleting"), ($10 == "" ? "" : " waiting " $10 ": " $11)}'
  echo "  lease ${LEASE} holder: $(lease_holder)"
  if [ -n "${CM_PATCH_ERR}" ]; then
    echo "  Neither patch was applied. The controller reads its configuration only when it"
    echo "  starts, so restore the ConfigMap first; the Deployment patch then restarts it:"
    echo "    ${CM_RESTORE}"
    echo "    ${DEPLOY_RESTORE}"
    echo "  If the Deployment is patched first, restart the controller after the ConfigMap:"
    echo "    ${restart}"
  elif [ -n "${DEPLOY_PATCH_ERR}" ]; then
    echo "  The ConfigMap is restored, but the controller started on the merged mapping and"
    echo "  keeps it until it restarts; the Deployment patch rolls it back and restarts it:"
    echo "    ${DEPLOY_RESTORE}"
  elif [ "${RESTORE_READY}" -eq 0 ]; then
    echo "  Both patches were applied. The Deployment replaces the other Pods once a ${ORIG_HASH}"
    echo "  Pod is Ready. A pull error (ErrImagePull, ImagePullBackOff) clears when the registry"
    echo "  answers; watch with:"
    echo "    kubectl -n ${KNS} get pods -l control-plane=controller-manager -w"
    echo "    kubectl -n ${KNS} get lease ${LEASE} -o jsonpath='{.spec.holderIdentity}'"
  elif [ -n "${STALE_PODS}${UNREAD_PODS}" ]; then
    if [ -n "${STALE_PODS}" ]; then
      echo "  ${STALE_PODS}did not log the backup's deviceClassMappings at start (above), so it may"
      echo "  run the merged mapping. Delete it once the ConfigMap is restored, then check the"
      echo "  replacement's \"Configuration loaded\" log entry:"
      echo "    kubectl -n ${KNS} delete pod ${STALE_PODS}"
      echo "    kubectl -n ${KNS} logs deployment/${DEPLOY} -c manager | grep -m1 'Configuration loaded'"
    fi
    if [ -n "${UNREAD_PODS}" ]; then
      echo "  The log of ${UNREAD_PODS}could not be read (above). Read it again, and delete the Pod"
      echo "  if its \"Configuration loaded\" entry does not show the backup's mappings:"
      for name in ${UNREAD_PODS}; do
        echo "    kubectl -n ${KNS} logs ${name} -c manager | grep -m1 'Configuration loaded'"
      done
    fi
  else
    echo "  Both patches were applied and the controller is back on ReplicaSet ${ORIG_HASH}, but"
    echo "  the live objects differ from the backups. The controller reads the ConfigMap only"
    echo "  when it starts: after correcting it, restart the controller:"
    echo "    ${restart}"
  fi
}

# Restoring Kueue comes first and must finish: a second signal, or a stdout
# whose reader has gone, would otherwise stop it.
on_exit() {
  local status=$?
  trap '' PIPE INT TERM HUP
  [ "${FINISHED}" -eq 0 ] || return
  FINISHED=1
  case "${status}" in 129|130|141|143) report FAIL "interrupted (exit ${status})" ;; esac
  restore
  echo
  echo "=== cleanup ==="
  delete_test_objects
  if [ "${CHANGED}" -eq 0 ]; then
    echo "  Kueue configuration: not changed by this run"
  elif [ "${RESTORE_OK}" -eq 1 ]; then
    echo "  Kueue configuration: restored"
  else
    explain_not_restored
  fi
  rm -rf "${WORK}"
  echo
  echo "PASS: ${PASS}  FAIL: ${FAIL}"
  if [ "${FAIL}" -ne 0 ]; then
    echo "RESULT: FAIL"
    case "${status}" in 129|130|141|143) exit "${status}" ;; esac
    exit 1
  fi
  if [ "${CLEANUP_FAILED}" -ne 0 ]; then
    echo "RESULT: PASS, CLEANUP FAILED -- objects from this run may remain"; exit 3
  fi
  echo "RESULT: PASS"
  exit 0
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

pod_phase() {
  kubectl get pod "$1" -n "${NS}" -o jsonpath='{.status.phase}' 2>/dev/null
}

# Submit the dra-unified firstAvailable Job and record what Kueue and the scheduler do.
# $2 is the driver the Pod's device must come from.
probe() {
  local label="$1" want="$2" job uid admitted="" pod="" charged allocation="" usage p1 p2
  local running=0 hits=0 driver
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
    # The Job runs 20 s; one read after the Pod was Ready saw usage 0 while the
    # Workload was charged.
    echo "  readings of pod ${pod:-none}: UTC, phase before and after, ClusterQueue usage"
    for _ in $(seq 1 120); do
      [ -n "${pod}" ] || break
      p1="$(pod_phase "${pod}")"
      usage="$(kubectl get clusterqueue "${CQ}" \
        -o jsonpath='{range .status.flavorsUsage[*].resources[*]}{.name}={.total} {end}' 2>/dev/null)"
      p2="$(pod_phase "${pod}")"
      echo "    $(now) ${p1:-unread}/${p2:-unread} ${usage:-unread}"
      if [ "${p1}" = Running ] && [ "${p2}" = Running ]; then
        running=$((running + 1))
        [[ " ${usage} " != *" ${MERGED}=1 "* ]] || hits=$((hits + 1))
        # Read while Running: the claim is deallocated once the Pod ends.
        [ -n "${allocation}" ] || allocation="$(pod_allocation "${pod}")"
      fi
      case "${p2}" in Succeeded|Failed) break ;; esac
      sleep 1
    done
    echo "  pod ${pod:-none}: ${allocation:-no allocation read while Running}"
    [ -z "${pod}" ] || [ "${running}" -gt 0 ] || echo "  ${pod} PodScheduled: $(kubectl get pod "${pod}" -n "${NS}" \
      -o jsonpath='{.status.conditions[?(@.type=="PodScheduled")].reason}: {.status.conditions[?(@.type=="PodScheduled")].message}' 2>/dev/null)"
    driver="${allocation%% *}"
    if [ -n "${allocation}" ] && [ "${driver}" = "${want}" ]; then
      report PASS "${label}: the Pod's device is from ${want}"
    else
      report FAIL "${label}: the Pod's device is from ${driver:-nothing}, not ${want}"
    fi
    if [ -n "${charged}" ] && [ "${hits}" -gt 0 ]; then
      report PASS "${label}: admitted, charged ${charged}; usage ${MERGED}=1 in ${hits} of ${running} readings while the Pod ran"
    else
      report FAIL "${label}: admitted, but the charge is missing or none of ${running} readings while the Pod ran showed ${MERGED}=1"
    fi
  elif conditions "${uid}" | grep -q '^QuotaReserved=False'; then
    report PASS "${label}: not admitted after 90s; conditions recorded"
  else
    report FAIL "${label}: no Admitted or QuotaReserved condition after 90s"
  fi
  kubectl delete job "${job}" -n "${NS}" --cascade=foreground --wait=true --timeout=120s >/dev/null 2>&1
  kubectl wait --for=delete resourceclaims --all -n "${NS}" --timeout=120s >/dev/null 2>&1
}

# Pull IMAGE on NODE with imagePullPolicy Always, as every controller rollout does.
# Prints the pulled imageID; fails if the kubelet reports a pull error or nothing in 120 s.
pull_check() {
  local image="$1" node="$2" status id reason
  if ! kubectl create -f - >/dev/null 2>"${WORK}/pull.err" <<EOF
apiVersion: v1
kind: Pod
metadata:
  name: ${PULL_POD}
  namespace: ${NS}
spec:
  nodeName: ${node}
  restartPolicy: Never
  automountServiceAccountToken: false
  securityContext:
    runAsNonRoot: true
    seccompProfile:
      type: RuntimeDefault
  containers:
  - name: pull
    image: ${image}
    imagePullPolicy: Always
    args: ["--help"]
    securityContext:
      allowPrivilegeEscalation: false
      readOnlyRootFilesystem: true
      capabilities:
        drop: ["ALL"]
EOF
  then
    sed 's/^/  /' "${WORK}/pull.err"
    return 1
  fi
  for _ in $(seq 1 60); do
    status="$(kubectl get pod "${PULL_POD}" -n "${NS}" -o jsonpath='{.status.containerStatuses[0].imageID}|{.status.containerStatuses[0].state.waiting.reason}|{.status.containerStatuses[0].state.waiting.message}' 2>/dev/null)"
    IFS='|' read -r id reason _ <<<"${status}"
    [ -n "${id}" ] && break
    case "${reason}" in
      ErrImagePull|ImagePullBackOff|InvalidImageName|ErrImageNeverPull|RegistryUnavailable) break ;;
    esac
    sleep 2
  done
  kubectl delete pod "${PULL_POD}" -n "${NS}" --ignore-not-found --wait=true --timeout=60s >/dev/null 2>&1
  if [ -z "${id}" ]; then
    echo "  pull of ${image} on ${node}: ${status:-no container status in 120s}"
    return 1
  fi
  printf '%s' "${id}"
}

INPUTS=("${SRC}/02-resourceclaimtemplates.yaml" "${SRC}/05-firstavailable-job-kueue.yaml"
  "${HERE}/scripts/experiment_env.py")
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
"${PYTHON_BIN}" "${HERE}/scripts/experiment_env.py"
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
LEASE="$(kubectl -n "${KNS}" get configmap "${CM}" -o json 2>/dev/null | "${PYTHON_BIN}" -c '
import json, sys, yaml
cfg = yaml.safe_load(json.load(sys.stdin)["data"]["controller_manager_config.yaml"])
print(cfg["leaderElection"]["resourceName"])' 2>/dev/null)"
ORIG_HASH="$(current_hash)"
IMAGE="$(kubectl -n "${KNS}" get deployment "${DEPLOY}" -o jsonpath='{.spec.template.spec.containers[?(@.name=="manager")].image} {.spec.template.spec.containers[?(@.name=="manager")].imagePullPolicy}' 2>/dev/null)"
echo "  controller: image ${IMAGE:-unread}, ReplicaSet ${ORIG_HASH:-unread}, lease ${LEASE:-unread}"
if [ -z "${LEASE}" ] || [ -z "${ORIG_HASH}" ] || [ -z "${IMAGE}" ]; then
  echo "  could not read the controller's lease name, ReplicaSet or image"; PRE_OK=0
elif ! controller_ready "${ORIG_HASH}" 15; then
  echo "  the controller is not settled on ReplicaSet ${ORIG_HASH} with the lease"; PRE_OK=0
fi
IMAGE="${IMAGE%% *}"
ORIG_IDS="$(image_ids)"
echo "  controller imageID before the change: ${ORIG_IDS:-unread}"
container_keys >"${WORK}/containers-before"
echo "  controller containers before the change: $(containers)"
# The restore check reads this entry; without it every restarted controller would fail it.
kubectl -n "${KNS}" get configmap "${CM}" -o json >"${WORK}/live-configmap-before.json" 2>/dev/null
while read -r _pod; do
  _seen="$(loaded_from "${_pod}" "${WORK}/live-configmap-before.json")"
  case $? in
    0) echo "    ${_pod}: ${_seen}" ;;
    3)
      echo "    ${_pod}: ${_seen}; nothing will be changed. kubelet rotates a container log at"
      echo "      containerLogMaxSize (10Mi by default) and kubectl logs reads only the current"
      echo "      file, so a long-running controller can lose the entry; below log level 1 it"
      echo "      is never written. At level 1 or higher, restarting the controller logs it again:"
      echo "      kubectl -n ${KNS} delete pod ${_pod}"
      PRE_OK=0 ;;
    4) echo "    ${_pod}: ${_seen}; nothing will be changed"; PRE_OK=0 ;;
    *) echo "    ${_pod}: ${_seen}, not the live ConfigMap's; nothing will be changed"; PRE_OK=0 ;;
  esac
done < <(controller_pods | awk -F'|' 'NF {print $1}')
if [ "${PRE_OK}" -eq 1 ]; then
  NODE="$(controller_pods | awk -F'|' 'NF {print $4; exit}')"
  if ! kubectl create namespace "${NS}" >/dev/null 2>&1; then
    echo "  could not create namespace ${NS}"; PRE_OK=0
  elif ! PULLED="$(pull_check "${IMAGE}" "${NODE}")"; then
    printf '%s\n' "${PULLED}"
    echo "  ${IMAGE} could not be pulled now; every rollout of the controller pulls it"; PRE_OK=0
  elif [[ " ${ORIG_IDS}" != *"sha256:${PULLED##*sha256:} "* ]]; then
    # Another digest would put a different build behind the change and the restore.
    echo "  ${IMAGE} now pulls ${PULLED}, not what the controller runs"; PRE_OK=0
  else
    echo "  pulled ${IMAGE} on ${NODE} with imagePullPolicy Always: ${PULLED}"
  fi
fi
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
echo "    ${CM_RESTORE}"
echo "    ${DEPLOY_RESTORE}"
echo "    kubectl -n ${KNS} rollout status deployment/${DEPLOY}"
echo

echo "=== apply the merged mapping ==="
CHANGED=1
if ! kubectl -n "${KNS}" patch configmap "${CM}" --type=json --patch-file "${WORK}/apply-configmap.json" >/dev/null \
   || ! kubectl -n "${KNS}" rollout restart "deployment/${DEPLOY}" >/dev/null; then
  report FAIL "could not apply the change"
  exit 1
fi
NEW_HASH="$(current_hash)"
if [ -z "${NEW_HASH}" ] || [ "${NEW_HASH}" = "${ORIG_HASH}" ]; then
  report FAIL "the restart gave no new ReplicaSet (current: ${NEW_HASH:-unread})"
  exit 1
fi
if controller_ready "${NEW_HASH}" 150; then
  report PASS "controller Ready with ${MERGED}=gpu.nvidia.com,dra.cpu: every Pod from ReplicaSet ${NEW_HASH}, one holds ${LEASE}"
  echo "  controller imageID after the change: $(image_ids)"
else
  report FAIL "controller not Ready with the merged mapping after 300s"
  kubectl -n "${KNS}" get pods -l control-plane=controller-manager --no-headers 2>&1 | sed 's/^/  /'
  kubectl -n "${KNS}" logs "deployment/${DEPLOY}" --tail=20 2>&1 | cut -c1-300 | sed 's/^/  log: /'
  exit 1
fi
echo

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

probe "probe A: GPU free" gpu.nvidia.com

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
  gpu.nvidia.com\ *) probe "probe B: GPU held by a Pod outside Kueue" dra.cpu ;;
  *) report FAIL "probe B: gpu-holder has no gpu.nvidia.com device; not run" ;;
esac
kubectl delete pod gpu-holder -n "${NS}" --wait=true --timeout=120s >/dev/null 2>&1
echo
exit 0
