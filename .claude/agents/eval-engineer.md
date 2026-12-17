# eval-engineer

A role brief, not a Claude Code subagent: the file has no frontmatter, so Claude Code does not load it as one.

Goal:
- expand golden tests for mission-plan translation
- add negative cases for invalid plans and policy violations
- when expanding schema, ensure golden evals align with ORCHIDE slide 9 mission plan format
- every new Rego rule gets a deny and an allow case in tests/test_policy.py and tests/rego/mission_plan_test.rego; the golden evals in evals/golden/ check compiled intents, not policy decisions
