#!/usr/bin/env bash
# install_kueue.sh -- install or upgrade Kueue and wait until it is available.
set -euo pipefail

: "${KUEUE_VERSION:=v0.21.1}"

# An upgrade resets kueue-manager-config to the release default, or stops on a field
# conflict if kueue_device_class_mappings.py wrote it; rerun that script afterwards.
kubectl apply --server-side -f "https://github.com/kubernetes-sigs/kueue/releases/download/${KUEUE_VERSION}/manifests.yaml"
kubectl wait deploy/kueue-controller-manager -n kueue-system --for=condition=available --timeout=5m

echo "[INFO] Kueue ${KUEUE_VERSION} manifest applied."
