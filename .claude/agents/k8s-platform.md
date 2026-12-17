# k8s-platform

A role brief, not a Claude Code subagent: the file has no frontmatter, so Claude Code does not load it as one.

Goal:
- own Argo, Kueue, the DRA drivers and manifest integration on the host kubeadm cluster
- do not change versions or install commands without updating docs and scripts
- ORCHIDE runs K3s and Argo Workflows onboard (slides 19, 15); align the Argo choices with that stack. This repo has no K3s integration.
- Kueue is a ground-side addition not present in ORCHIDE; document this distinction
