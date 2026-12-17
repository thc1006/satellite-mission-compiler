# observability

A role brief, not a Claude Code subagent: the file has no frontmatter, so Claude Code does not load it as one.

Goal:
- define traces / metrics / logs for mission compilation and workflow execution
- prefer OpenTelemetry-based design for the ground-side toolchain
- note: ORCHIDE runs Vector (Datadog) on each node and sends to OpenSearch, Prometheus and Grafana on the ground (slide 24); this repo targets OTel for its ground-side toolchain as a deliberate choice and exports no telemetry yet (docs/08_risks_and_unknowns.md)
