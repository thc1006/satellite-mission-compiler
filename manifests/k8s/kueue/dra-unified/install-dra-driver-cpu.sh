#!/usr/bin/env bash
# install-dra-driver-cpu.sh -- install or upgrade dra-driver-cpu; extra arguments go to helm upgrade.
# Needs Kubernetes 1.36+ (1.34 with DRAConsumableCapacity), containerd 2.0+ with NRI and CDI,
# kubelet cpuManagerPolicy none.
# Setup notes: README.md in this directory and docs/local-dev-troubleshooting.md.
set -euo pipefail

NS="${NS:-kube-system}"
# Helm refuses the chart if its digest differs from this one.
CHART="${CHART:-oci://registry.k8s.io/dra-driver-cpu/charts/dra-driver-cpu:0.3.1@sha256:4bd9830401fb50df1e7be11574a64532469ce4788712bf1583127aae1f94027d}"
# Archive sha256 for the default CHART; another CHART needs its own, or "" to skip.
CHART_SHA256="${CHART_SHA256-c67bc2dda5872e1219137a7caba70d054a6a4e442e8ece2a52f30eb2d0d235f3}"

# KUBELET_ROOT_DIR overrides the kubelet --root-dir read from kubeadm's flags.
KUBELET_ROOT_DIR="${KUBELET_ROOT_DIR:-}"
if [ -z "$KUBELET_ROOT_DIR" ]; then
  KUBELET_ROOT_DIR="$(sudo grep -o -- '--root-dir=[^" ]*' \
    /var/lib/kubelet/kubeadm-flags.env 2>/dev/null | cut -d= -f2 || true)"
  KUBELET_ROOT_DIR="${KUBELET_ROOT_DIR:-/var/lib/kubelet}"
fi
echo "kubelet root-dir: ${KUBELET_ROOT_DIR}"

# TODO(helm/helm#33052): install from the reference once Helm's tag@digest bug
# (v4.3.3) is fixed; pull accepts it, so install the checked archive.
case "${CHART}" in
  oci://*)
    WORK="$(mktemp -d)"
    trap 'rm -rf "${WORK}"' EXIT
    helm pull "${CHART}" -d "${WORK}"
    ARCHIVE="$(echo "${WORK}"/*.tgz)"
    if [ -n "${CHART_SHA256}" ] && ! echo "${CHART_SHA256}  ${ARCHIVE}" | sha256sum -c --quiet -; then
      echo "chart archive differs from CHART_SHA256=${CHART_SHA256}; set CHART_SHA256 for this CHART, or to \"\" to skip" >&2
      exit 1
    fi
    CHART="${ARCHIVE}"
    ;;
esac

# With another root-dir than the kubelet's the driver never registers. A rerun keeps
# the values the release was installed with, such as driverConfig.reservedCPUs.
helm upgrade --install dra-driver-cpu "${CHART}" -n "${NS}" --reset-then-reuse-values \
  --set-string kubeletRootDir="${KUBELET_ROOT_DIR}" "$@"

kubectl rollout status ds/dra-driver-cpu -n "${NS}" --timeout=120s

echo "Waiting for the dra.cpu ResourceSlice to be published..."
for _ in $(seq 1 30); do
  if kubectl get resourceslices \
      -o jsonpath='{range .items[*]}{.spec.driver}{"\n"}{end}' \
      | grep -qx 'dra.cpu'; then
    echo "OK: dra.cpu ResourceSlice published; driver registered."
    exit 0
  fi
  sleep 2
done
echo "WARN: no dra.cpu ResourceSlice after 60s. Inspect:"
echo "  kubectl logs -n ${NS} -l app.kubernetes.io/name=dra-driver-cpu --tail=40"
exit 1
