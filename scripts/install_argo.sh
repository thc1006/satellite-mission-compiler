#!/usr/bin/env bash
# install_argo.sh -- install or upgrade Argo Workflows and wait for its controller.
set -euo pipefail

: "${ARGO_VERSION:=v4.1.7}"

kubectl create namespace argo --dry-run=client -o yaml | kubectl apply -f -
# Client-side apply copies each CRD into a 262144-byte annotation the full CRDs exceed.
kubectl apply --server-side -n argo -f "https://github.com/argoproj/argo-workflows/releases/download/${ARGO_VERSION}/install.yaml"
kubectl rollout status deployment/workflow-controller -n argo --timeout=5m

echo "[INFO] Argo Workflows ${ARGO_VERSION} manifest applied."
