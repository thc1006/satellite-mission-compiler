# Local Development Troubleshooting

> **Host facts checked 2026-12-17.** Re-verify against current CNI / Argo /
> Kueue / kernel versions before relying on these recipes verbatim.

This file documents real failures encountered while reproducing paper
§V-D's live cluster experiments on the dev host (hostname referred to
throughout as `<dev-host>`) and their resolutions. Adjust the hostname to
match your machine. The host was rebuilt on 2026-12-12: Ubuntu 26.04.1,
kernel 7.0.0-44, no Docker, kubeadm Kubernetes v1.38.0 (rc.1 until 2026-12-17) with Calico
3.33.1, NVIDIA DRA driver 0.5.1, dra-driver-cpu 0.3.1, Kueue v0.21.1 and
Argo Workflows v4.1.7. §B and §C were met on the previous cluster and
still apply.

## TL;DR: paper §V-D reproducibility recipe

```bash
# 1. Use the existing host kubeadm cluster (NOT kind/k3s; see §A).
#    kubectl reads ~/.kube/config.
kubectl get nodes   # expect: <dev-host> Ready, control-plane, v1.38.0

# 2. Install Argo, then Kueue, with --server-side (see §B). Argo first:
#    Kueue's Deployment webhook rejects Argo's Deployments while Kueue is
#    not yet serving.
kubectl create namespace argo
kubectl apply --server-side -n argo \
  -f https://github.com/argoproj/argo-workflows/releases/download/v4.1.7/install.yaml
kubectl apply --server-side \
  -f https://github.com/kubernetes-sigs/kueue/releases/download/v0.21.1/manifests.yaml

# 3. Namespace, queues and the Argo executor RBAC, in that order (see §C)
bash scripts/kueue_demo_apply.sh

# 4. Validate
PYTHON_BIN=$PWD/.venv/bin/python \
PATH="$PWD/.venv/bin:$PATH" \
bash scripts/validate_live_cluster.sh
# Expected: PASS: 12  FAIL: 0  RESULT: PASS
```

---

## §A. Don't install kind or k3s: the host already runs kubeadm K8s

### Symptom

Installing k3s fails because the port is taken:

```
listen tcp :6443: bind: address already in use
```

### Root cause

The host `<dev-host>` runs a full **kubeadm K8s v1.38.0 control plane**
with the kubelet as a systemd service (`kubelet.service`). Its API server
owns port 6443.

### Fix

Use the existing host cluster. Don't install kind/k3s/minikube on the
same host.

```bash
kubectl get nodes          # expect: <dev-host> Ready, control-plane, v1.38.0
kubectl get deviceclasses  # dra.cpu, gpu.nvidia.com, mig.nvidia.com, vfio.gpu.nvidia.com
```

kubectl reads `~/.kube/config`. On a fresh kubeadm host, copy
`/etc/kubernetes/admin.conf` there as `kubeadm init` prints. The host
cluster has Calico CNI, the NVIDIA DRA driver and dra-driver-cpu installed.

---

## §B. `install_argo.sh` failure on K8s 1.35: 262144-byte annotation limit

### Symptom

```
CustomResourceDefinition.apiextensions.k8s.io "workflows.argoproj.io"
is invalid: metadata.annotations: Too long: may not be more than 262144
bytes
```

### Root cause

Argo Workflows v4.0.x install.yaml's CRD validation schema exceeds the
client-side `kubectl apply` annotation budget (262144 bytes for the
`kubectl.kubernetes.io/last-applied-configuration` annotation).

### Fix

Use server-side apply. The repo's `scripts/install_argo.sh` was patched
on 2026-05-09 (commit `1fd63db`, #76). For external usage:

```bash
kubectl apply --server-side -n argo \
  -f https://github.com/argoproj/argo-workflows/releases/download/v4.1.7/install.yaml
```

The limit still applies to v4.1.7: its `workflows.argoproj.io` CRD is 1.2 MB as
JSON. The sibling `scripts/install_kueue.sh` already uses `--server-side`.

---

## §C. Argo Workflow runs immediately fail: ServiceAccount not found

### Symptom

```
pods "...-step-0-preprocess-..." is forbidden: error looking up service
account orbital-demo/orbital-workflow-runner: serviceaccount
"orbital-workflow-runner" not found
```

### Root cause

`manifests/k8s/argo/00-workflow-executor-rbac.yaml` requires the
`orbital-demo` namespace to exist. If applied before
`manifests/k8s/kueue/00-namespace.yaml`, it errors with `namespaces
"orbital-demo" not found`.

### Fix

Apply the namespace and queue manifests **first**, then the RBAC manifest.
`scripts/kueue_demo_apply.sh` does both in that order:

```bash
bash scripts/kueue_demo_apply.sh
```

`kubectl apply -f manifests/k8s/kueue/` is not a substitute: the two sample
Jobs in that directory use `generateName`, which `kubectl apply` refuses
(`cannot use generate name with apply`), so the command exits 1.

`scripts/validate_live_cluster.sh` does not apply the namespace, queues or
RBAC; without them its submission checks report FAIL.

---

## §D. Tailscale considerations (not actually a problem, FYI)

If the host runs Tailscale, two prefs may show up in pod environments:

- `CorpDNS: true` injects `tail*.ts.net` search domain into pod
  `/etc/resolv.conf`. Harmless; does not cause TLS failures.
- `NetfilterMode: 2` adds Tailscale-managed iptables chains
  (`ts-input`, `ts-forward`). Does not interfere with kubeadm cluster
  pod-to-API-server traffic.

If you need to debug whether Tailscale is interfering with anything:

```bash
sudo tailscale set --accept-dns=false   # disable DNS injection only
# verify behavior; revert with:
sudo tailscale set --accept-dns=true
```

**Operator caution**: if you reach the dev host **through** Tailscale
(SSH over the tailnet), running `sudo tailscale down` or
`systemctl stop tailscaled` cuts your own session and may require
physical/console access to recover. Prefer the per-pref toggles above
for any diagnostic that touches Tailscale.

---

## §E. Verified live reproduction outcome (2026-08-02, rerun 2026-12-14, 2026-12-16 and 2026-12-17)

`scripts/validate_live_cluster.sh` against the host kubeadm cluster:

```
PASS: 12  FAIL: 0
RESULT: PASS
```

Specifically:
- kubectl + argo CLI available
- Argo workflow-controller running
- Kueue controller-manager running
- Mission plan compiled (Pydantic schema)
- Argo Workflow rendered and lint passed
- Argo Workflow submitted, ran, **Succeeded**
- Kueue Job rendered, submitted, **admitted**, **completed**

The count was 13 when this section was first written on 2026-05-09. Rendering and
linting are one step now that the render command carries the gate, so they report
once instead of twice; nothing was dropped. A thirteenth check exists for applying
a `ResourceClaimTemplate` and does not fire here, because the plan this script uses
renders a Job and nothing else.

This independently validates paper §V-D claim "Rendered Argo Workflow
YAML is validated by argo lint" and "live cluster validation."

On the rebuilt host (Kueue v0.21.1, Argo Workflows v4.1.7) the script printed
`PASS: 12  FAIL: 0` in three runs on each of 2026-12-14 and 2026-12-16 (Kubernetes
v1.38.0-rc.1) and 2026-12-17 (v1.38.0); the transcripts are in
`docs/experiments/results/live-cluster/`.
