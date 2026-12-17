#!/usr/bin/env bash
set -euo pipefail

# The applies below write to the cluster; stop on --help or any other argument.
if [ "$#" -ne 0 ]; then
  echo "usage: bash scripts/kueue_demo_apply.sh" >&2
  echo "Takes no arguments. Applies the Kueue demo queues and the Argo executor RBAC" >&2
  echo "to the current kubectl context." >&2
  exit 2
fi

if ! command -v kubectl >/dev/null 2>&1; then
  echo "kubectl not found"
  exit 2
fi

kubectl apply -f manifests/k8s/kueue/00-namespace.yaml
kubectl apply -f manifests/k8s/kueue/01-resourceflavor-default.yaml
kubectl apply -f manifests/k8s/kueue/02-resourceflavor-gpu.yaml
kubectl apply -f manifests/k8s/kueue/03-clusterqueue.yaml
kubectl apply -f manifests/k8s/kueue/04-localqueue.yaml
kubectl apply -f manifests/k8s/argo/00-workflow-executor-rbac.yaml

echo "Applied demo Kueue queue objects."
echo "Applied Argo executor RBAC for orbital-demo/orbital-workflow-runner service account."
echo "Optional: kubectl create -f manifests/k8s/kueue/05-sample-job-cpu.yaml"
echo "Optional: kubectl create -f manifests/k8s/kueue/06-sample-job-gpu.yaml"
