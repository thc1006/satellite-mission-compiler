"""A kubectl for scripts/explore_kueue_merged_mapping.sh that never reaches a cluster.

It logs each call to $STUB_LOG and answers from canned objects shaped like the ones
read from Kueue v0.21.1. $STUB_STATE holds what earlier calls changed: the ConfigMap
patch moves it to "changed", the Deployment patch to "restored". $STUB_SCENARIO, a
JSON object, makes one property false; its keys are read in answer().
"""

import json
import os
import sys

ORIG, NEW = "7d7b79c7b5", "57cf96f574"
POD = "kueue-controller-manager-{}-{}"
ORIG_POD, NEW_POD, BACK_POD = POD.format(ORIG, "xvsw8"), POD.format(NEW, "h97tn"), POD.format(
    ORIG, "znhd9"
)
IMAGE_ID = "registry.k8s.io/kueue/kueue@sha256:" + "2e8b" * 16
OTHER_ID = "registry.k8s.io/kueue/kueue@sha256:" + "9f00" * 16
CONFIG = """apiVersion: config.kueue.x-k8s.io/v1beta2
kind: Configuration
leaderElection:
  leaderElect: true
  resourceName: c1f6bfd2.kueue.x-k8s.io
resources:
  deviceClassMappings:
  - name: dra.gpu.nvidia.com
    deviceClassNames:
    - gpu.nvidia.com
  - name: dra.cpu
    deviceClassNames:
    - dra.cpu
"""
MANAGER = {
    "name": "manager",
    "image": "registry.k8s.io/kueue/kueue:v0.21.1",
    "imagePullPolicy": "Always",
    "args": ["--config=/controller_manager_config.yaml", "--zap-log-level=2"],
}
DEPLOYMENT = {
    "spec": {
        "template": {
            "metadata": {"annotations": {"kubectl.kubernetes.io/restartedAt": "2026-12-12"}},
            "spec": {"containers": [MANAGER]},
        }
    }
}
USAGE_ONE = "cpu=100m dra.accelerator=1 memory=64Mi "
USAGE_ZERO = "cpu=0 dra.accelerator=0 memory=0 "
ALLOCATION = {
    "gpu.nvidia.com": "gpu.nvidia.com compute/gpu gpu-0 ",
    "dra.cpu": 'dra.cpu compute/cpu cpudevnuma000 {"dra.cpu/cpu":"1"}',
}


def pod_line(name: str, hash_: str, deleting: bool = False) -> str:
    return f"{name}|{hash_}|True|thc-ubuntu|{IMAGE_ID}|{'2026-12-16T23:34:00Z' if deleting else ''}"


def answer(args: list[str], s: dict, sc: dict) -> tuple[int, str]:
    text = " ".join(args)
    verb = next((a for a in args if not a.startswith("-") and a != "kueue-system"), "")
    if verb == "patch" and "configmap" in args and "apply-configmap.json" in text:
        s["phase"] = "changed"
    elif verb == "patch" and "deployment" in args:
        s["phase"] = "restored"
    elif verb == "create" and "-f" in args and "--dry-run=server" not in text:
        body = sys.stdin.read()
        if "kind: Job" in body:
            s["jobs"] += 1
            return 0, "dra-unified-firstavailable-job"
    if verb != "get":
        return 0, ""

    phase = s["phase"]
    if "-o" in args and args[args.index("-o") + 1] == "name":
        return 0, f"clusterqueue.kueue.x-k8s.io/merged-cq-{s['jobs']}\n" if sc.get("leak") else ""
    if "deviceclass" in args:
        return 0, ""
    if "resourceclaims" in args:
        return 0, ""
    if "configmap" in args:
        return 0, json.dumps({"data": {"controller_manager_config.yaml": CONFIG}})
    if "deployment" in args:
        if "observedGeneration" in text:
            gen = {"before": 10, "changed": 11, "restored": 12}[phase]
            return 0, f"{gen} {gen} {gen}"
        if "imagePullPolicy" in text:
            return 0, "registry.k8s.io/kueue/kueue:v0.21.1 Always"
        return 0, json.dumps(DEPLOYMENT)
    if "replicasets" in args:
        return 0, {
            "before": f"10 {ORIG}\n9 {NEW}\n",
            "changed": f"10 {ORIG}\n11 {NEW}\n",
            "restored": f"12 {ORIG}\n11 {NEW}\n",
        }[phase]
    if "control-plane=controller-manager" in args:
        if phase == "before":
            return 0, pod_line(ORIG_POD, ORIG) + "\n"
        if phase == "changed":
            s["changed_reads"] += 1
            old = pod_line(ORIG_POD, ORIG, deleting=True) + "\n" if s["changed_reads"] == 1 else ""
            return 0, old + pod_line(NEW_POD, NEW) + "\n"
        left = pod_line(NEW_POD, NEW) + "\n" if sc.get("restore_leaves_merged") else ""
        return 0, pod_line(BACK_POD, ORIG) + "\n" + left
    if "lease" in args:
        holder = {"before": ORIG_POD, "changed": NEW_POD, "restored": BACK_POD}[phase]
        return 0, sc.get(f"lease_{phase}", holder) + "_e14df692"
    if "kueue-image-pull" in args:
        return 0, {
            "ok": f"{IMAGE_ID}||",
            "digest": f"{OTHER_ID}||",
            "err": "|ErrImagePull|failed to pull: 503 Service Unavailable",
        }[sc.get("pull", "ok")]
    if "job" in args:
        return 0, f"uid-{s['jobs']}"
    if "workloads" in args:
        if "Admitted" in text:
            return 0, "True"
        if "resourceUsage" in text:
            return 0, '{"cpu":"100m","dra.accelerator":"1","memory":"64Mi"}'
        if "conditions[*]" in text:
            return 0, "QuotaReserved=True QuotaReserved: ok\nAdmitted=True Admitted: ok\n"
        return 0, ""
    if "batch.kubernetes.io/job-name" in text:
        return 0, f"probe-pod-{s['jobs']}"
    if "gpu-holder" in args:
        return 0, "holder-claim"
    pod = f"probe-pod-{s['jobs']}"
    if pod in args and "resourceClaimStatuses" in text:
        return 0, f"claim-{s['jobs']}"
    if pod in args:
        n = s["phase_reads"].get(pod, 0)
        s["phase_reads"][pod] = n + 1
        s["last_phase"] = "Pending" if n < 2 else "Running" if n < 10 else "Succeeded"
        return 0, s["last_phase"]
    if "clusterqueue" in args:
        usage = sc.get("usage", "running")
        one = (usage == "running" and s["last_phase"] == "Running") or (
            usage == "pending" and s["last_phase"] == "Pending"
        )
        return 0, USAGE_ONE if one else USAGE_ZERO
    if "resourceclaim" in args:
        if "holder-claim" in args:
            return 0, ALLOCATION["gpu.nvidia.com"]
        want = sc.get("device_a", "gpu.nvidia.com") if s["jobs"] == 1 else sc.get(
            "device_b", "dra.cpu"
        )
        return 0, ALLOCATION[want]
    return 1, ""


def main() -> int:
    args = sys.argv[1:]
    with open(os.environ["STUB_STATE"], encoding="utf-8") as f:
        state = json.load(f)
    scenario = json.loads(os.environ.get("STUB_SCENARIO", "{}"))
    with open(os.environ["STUB_LOG"], "a", encoding="utf-8") as f:
        f.write(json.dumps({"phase": state["phase"], "args": args}) + "\n")
    code, out = answer(args, state, scenario)
    with open(os.environ["STUB_STATE"], "w", encoding="utf-8") as f:
        json.dump(state, f)
    sys.stdout.write(out)
    return code


if __name__ == "__main__":
    sys.exit(main())
