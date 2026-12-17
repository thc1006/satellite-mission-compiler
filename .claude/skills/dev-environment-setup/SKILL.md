---
name: dev-environment-setup
description: Set up and run the satellite-mission-compiler dev environment against the host kubeadm cluster (kubeconfig, the uv-managed .venv, argo/opa CLI install, the canonical pytest / live-cluster-validation / ablation / benchmark commands, and the one-time Argo+Kueue cluster bootstrap). Use when setting up the environment, running tests or live-cluster validation, or bootstrapping Argo/Kueue.
---

# Dev environment setup and canonical commands

This repo is developed against a host-resident kubeadm K8s cluster (NOT
kind/minikube/k3s). The cluster runs as a systemd kubelet on the dev box
(`<dev-host>`): Kubernetes v1.38.0, Calico CNI, NVIDIA DRA driver 0.5.1,
dra-driver-cpu 0.3.1, Kueue v0.21.1 and Argo Workflows v4.1.7. Reproduction
recipe and known issues are documented in `docs/local-dev-troubleshooting.md`.

## Standard environment setup

```bash
# 1. kubeconfig: kubectl reads ~/.kube/config, which on this host already holds
#    the admin kubeconfig. On a fresh kubeadm host, copy it as `kubeadm init` says:
#      mkdir -p $HOME/.kube
#      sudo cp -i /etc/kubernetes/admin.conf $HOME/.kube/config
#      sudo chown $(id -u):$(id -g) $HOME/.kube/config
kubectl get nodes  # expect: <dev-host> Ready, control-plane, v1.38.0

# 2. Python venv (project deps + dev tools + MCP) from uv.lock, in .venv,
#    on the Python in .python-version (3.12, the oldest supported).
uv sync --locked --extra dev --extra mcp

# 3. CLI tools (one-time, into the venv bin), checked against the release checksums
(cd .venv/bin &&
  curl -fsSLO https://github.com/argoproj/argo-workflows/releases/download/v4.1.7/argo-linux-amd64.gz &&
  curl -fsSL https://github.com/argoproj/argo-workflows/releases/download/v4.1.7/argo-workflows-cli-checksums.txt |
    grep ' argo-linux-amd64.gz$' | sha256sum -c - &&
  gunzip -f argo-linux-amd64.gz && mv argo-linux-amd64 argo && chmod +x argo &&
  curl -fsSLO https://github.com/open-policy-agent/opa/releases/download/v1.23.3/opa_linux_amd64 &&
  curl -fsSL https://github.com/open-policy-agent/opa/releases/download/v1.23.3/opa_linux_amd64.sha256 |
    sha256sum -c - &&
  mv opa_linux_amd64 opa && chmod +x opa)
```

## Canonical commands

```bash
# Run pytest. With opa and argo on PATH, the mcp extra installed and kubectl
# reaching the cluster, only the three Docker tests skip (this host has no Docker).
PATH="$PWD/.venv/bin:$PATH" .venv/bin/python -m pytest -q

# Live cluster validation against host kubeadm cluster (expect PASS: 12)
PATH="$PWD/.venv/bin:$PATH" \
PYTHON_BIN=$PWD/.venv/bin/python \
bash scripts/validate_live_cluster.sh

# Defense-in-depth ablation (requires opa on PATH; prints the table in
# docs/experiments/results/ablation.txt)
PATH="$PWD/.venv/bin:$PATH" \
.venv/bin/python scripts/ablation_study.py

# Phase-wise scaling benchmark
.venv/bin/python scripts/benchmark_scaling.py \
  --sizes 10,100,1000 --iterations 10
```

To file a citable transcript of the last three, run them through
`.venv/bin/python scripts/run_experiments.py --only <name>` with `live-cluster`,
`ablation` or `scaling` (`--list` names every experiment).

## One-time host cluster bootstrap (Argo + Kueue + queues)

```bash
# For a new cluster. The dev host already has Argo and Kueue, installed without
# these scripts; there install_kueue.sh would reset kueue-manager-config (docs/07).

# Argo Workflows v4.1.7 first: Kueue's Deployment webhook rejects Argo's
# Deployments while Kueue is not yet serving.
ARGO_VERSION=v4.1.7 bash scripts/install_argo.sh

# Kueue v0.21.1
KUEUE_VERSION=v0.21.1 bash scripts/install_kueue.sh

# Kueue's DRA device class mappings. Rerun after any Kueue upgrade: the release
# manifests reset kueue-manager-config.
.venv/bin/python scripts/kueue_device_class_mappings.py --apply \
  --map dra.gpu.nvidia.com=gpu.nvidia.com --map dra.cpu=dra.cpu

# Namespace, queues and the Argo executor RBAC, in that order. Not
# `kubectl apply -f manifests/k8s/kueue/`: the two sample Jobs there use
# generateName, which apply refuses.
bash scripts/kueue_demo_apply.sh
```
