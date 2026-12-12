package orbitalmission_test

import data.orbitalmission
import rego.v1

# _plan is what the CLI sends OPA for configs/mission_plans/sample_download_only.yaml:
# the plan's model_dump(mode="json"), with every optional field present.
# Tests ending in _raw use input the CLI never sends (the schema rejects it or the dump
# fills the field in); only raw-JSON callers such as scripts/opa_smoke.sh send it.

_step := {
	"name": "generate-quicklook",
	"image": "busybox:1.36",
	"phase": null,
	"resource_class": "cpu",
	"fallback_resource_class": null,
	"needs_acceleration": false,
	"command": ["sh", "-c"],
	"args": ["echo generate-quicklook"],
	"metadata": {},
	"preferred_node_selector": {},
}

_service := {
	"service_id": "quicklook",
	"priority": 20,
	"landscape_type": null,
	"execution_mode": "sequential",
	"steps": [_step],
}

_plan := {
	"mission_id": "mission-download-only",
	"client_id": "download-demo-user",
	"events": [
		{
			"timestamp": "2029-11-08T05:00:00Z",
			"event_type": "acquisition",
			"orbit": 1,
			"duration_seconds": 2.0,
			"instrument": "INST_1",
			"sensor": null,
			"ground_visibility": false,
			"region_type": null,
			"services": [_service],
		},
		{
			"timestamp": "2029-11-08T06:30:00Z",
			"event_type": "download",
			"orbit": 1,
			"duration_seconds": 240.0,
			"instrument": "X_BAND",
			"sensor": null,
			"ground_visibility": true,
			"region_type": null,
			"services": [],
		},
	],
}

# detect-ships from sample_ocean_land_mixed.yaml.
_gpu_step := {
	"name": "detect-ships",
	"image": "ghcr.io/example/ship-detector:0.1.0",
	"phase": "ai",
	"resource_class": "gpu",
	"fallback_resource_class": "cpu",
	"needs_acceleration": true,
	"command": ["sh", "-c"],
	"args": ["echo detect-ships"],
	"metadata": {},
	"preferred_node_selector": {"accelerator": "nvidia"},
}

_svc := "/events/0/services/0"

_stp := "/events/0/services/0/steps/0"

# Paper Table II/III, kept apart from the policy's _rule_meta so an edit there fails here.
_meta := {
	1: ["OMP-001", "T1", "A"],
	2: ["OMP-002", "T1", "A"],
	3: ["OMP-003", "T4", "D"],
	4: ["OMP-004", "T2", "A"],
	5: ["OMP-005", "T4", "A"],
	6: ["OMP-006", "T2", "A"],
	7: ["OMP-007", "T3", "D"],
	8: ["OMP-008", "T3", "D"],
	9: ["OMP-009", "T4", "A"],
	10: ["OMP-010", "T4", "D"],
}

_set(path, value) := json.patch(_plan, [{"op": "replace", "path": path, "value": value}])

_unset(path) := json.patch(_plan, [{"op": "remove", "path": path}])

_gpu(fields) := _set(_stp, object.union(_gpu_step, fields))

_denies_only(plan, rule, path, msg) if {
	want := {
		"rule": rule,
		"rule_id": _meta[rule][0],
		"severity": _meta[rule][1],
		"provenance": _meta[rule][2],
		"path": path,
		"message": msg,
	}
	orbitalmission.violations == {want} with input as plan
	orbitalmission.deny == {msg} with input as plan
	orbitalmission.allow == false with input as plan
}

_allows(plan) if {
	orbitalmission.violations == set() with input as plan
	orbitalmission.allow == true with input as plan
}

test_valid_plan_allowed if _allows(_plan)

test_rule1_empty_mission_id_raw if _denies_only(_set("/mission_id", ""), 1, "/mission_id", "mission_id must not be empty")

test_rule1_blank_mission_id_raw if _denies_only(_set("/mission_id", " \t\n"), 1, "/mission_id", "mission_id must not be empty")

test_rule1_null_mission_id_raw if _denies_only(_set("/mission_id", null), 1, "/mission_id", "mission_id must not be empty")

test_rule1_absent_mission_id_raw if _denies_only(_unset("/mission_id"), 1, "/mission_id", "mission_id must not be empty")

test_rule1_padded_mission_id_allowed if _allows(_set("/mission_id", " m "))

test_rule2_no_events_raw if _denies_only(_set("/events", []), 2, "/events", "mission plan must contain at least one event")

test_rule2_null_events_raw if _denies_only(_set("/events", null), 2, "/events", "mission plan must contain at least one event")

test_rule2_absent_events_raw if _denies_only(_unset("/events"), 2, "/events", "mission plan must contain at least one event")

test_rule2_one_event_allowed if _allows(_unset("/events/1"))

test_rule3_no_services if {
	plan := _set("/events/0/services", [])
	_denies_only(plan, 3, "/events/0/services", "acquisition event 0 must declare at least one service")
}

test_rule3_null_services_raw if {
	plan := _set("/events/0/services", null)
	_denies_only(plan, 3, "/events/0/services", "acquisition event 0 must declare at least one service")
}

test_rule3_absent_services_raw if {
	plan := _unset("/events/0/services")
	_denies_only(plan, 3, "/events/0/services", "acquisition event 0 must declare at least one service")
}

test_rule4_gpu_with_cpu_fallback_allowed if _allows(_gpu({}))

test_rule4_fpga_with_cpu_fallback_allowed if _allows(_gpu({"resource_class": "fpga"}))

test_rule4_gpu_without_fallback if {
	plan := _gpu({"fallback_resource_class": null})
	_denies_only(plan, 4, _stp, `accelerator step "detect-ships" (resource_class "gpu") must declare fallback_resource_class`)
}

# needs_acceleration is not the trigger, so clearing it must not bypass the rule.
test_rule4_gpu_without_fallback_or_acceleration_flag if {
	plan := _gpu({"fallback_resource_class": null, "needs_acceleration": false})
	_denies_only(plan, 4, _stp, `accelerator step "detect-ships" (resource_class "gpu") must declare fallback_resource_class`)
}

test_rule4_gpu_absent_fallback_raw if {
	plan := _set(_stp, object.remove(_gpu_step, ["fallback_resource_class"]))
	_denies_only(plan, 4, _stp, `accelerator step "detect-ships" (resource_class "gpu") must declare fallback_resource_class`)
}

test_rule4_fpga_without_fallback if {
	plan := _gpu({"resource_class": "fpga", "fallback_resource_class": null})
	_denies_only(plan, 4, _stp, `accelerator step "detect-ships" (resource_class "fpga") must declare fallback_resource_class`)
}

test_rule4_gpu_falls_back_to_gpu if {
	plan := _gpu({"fallback_resource_class": "gpu"})
	_denies_only(plan, 4, _stp, `accelerator step "detect-ships" (resource_class "gpu") declares fallback_resource_class gpu, but the only usable fallback is "cpu"`)
}

test_rule4_gpu_falls_back_to_fpga if {
	plan := _gpu({"fallback_resource_class": "fpga"})
	_denies_only(plan, 4, _stp, `accelerator step "detect-ships" (resource_class "gpu") declares fallback_resource_class fpga, but the only usable fallback is "cpu"`)
}

test_rule5_zero_priority if {
	plan := _set("/events/0/services/0/priority", 0)
	_denies_only(plan, 5, _svc, `service "quicklook" has zero priority, which is likely a misconfiguration`)
}

test_rule5_priority_one_allowed if _allows(_set("/events/0/services/0/priority", 1))

test_rule6_cpu_step_needs_acceleration if {
	plan := _set("/events/0/services/0/steps/0/needs_acceleration", true)
	_denies_only(plan, 6, _stp, `step "generate-quicklook" claims needs_acceleration but uses cpu resource class`)
}

test_rule7_download_with_service_raw if {
	plan := _set("/events/1/services", [_service])
	_denies_only(plan, 7, "/events/1", "download event 1 must not declare services (transmission only)")
}

test_rule8_download_not_visible_raw if {
	plan := _set("/events/1/ground_visibility", false)
	_denies_only(plan, 8, "/events/1", "download event 1 requires ground_visibility (station must be visible for transmission)")
}

test_rule8_download_visibility_absent_raw if {
	plan := _unset("/events/1/ground_visibility")
	_denies_only(plan, 8, "/events/1", "download event 1 requires ground_visibility (station must be visible for transmission)")
}

test_rule8_download_visibility_string_raw if {
	plan := _set("/events/1/ground_visibility", "true")
	_denies_only(plan, 8, "/events/1", "download event 1 requires ground_visibility (station must be visible for transmission)")
}

test_rule9_no_steps_raw if {
	plan := _set("/events/0/services/0/steps", [])
	_denies_only(plan, 9, _svc, `service "quicklook" has no steps and cannot produce a workflow`)
}

test_rule9_null_steps_raw if {
	plan := _set("/events/0/services/0/steps", null)
	_denies_only(plan, 9, _svc, `service "quicklook" has no steps and cannot produce a workflow`)
}

test_rule9_absent_steps_raw if {
	plan := _unset("/events/0/services/0/steps")
	_denies_only(plan, 9, _svc, `service "quicklook" has no steps and cannot produce a workflow`)
}

test_rule10_ocean_allowed if _allows(_set("/events/0/services/0/landscape_type", "ocean"))

test_rule10_land_allowed if _allows(_set("/events/0/services/0/landscape_type", "land"))

test_rule10_unknown_landscape if {
	plan := _set("/events/0/services/0/landscape_type", "forest")
	_denies_only(plan, 10, _svc, `service "quicklook" has unrecognized landscape_type "forest" (expected: ocean, land)`)
}

test_rule10_landscape_is_case_sensitive if {
	plan := _set("/events/0/services/0/landscape_type", "Ocean")
	_denies_only(plan, 10, _svc, `service "quicklook" has unrecognized landscape_type "Ocean" (expected: ocean, land)`)
}

test_rule10_empty_landscape if {
	plan := _set("/events/0/services/0/landscape_type", "")
	_denies_only(plan, 10, _svc, `service "quicklook" has unrecognized landscape_type "" (expected: ocean, land)`)
}

test_rule10_numeric_landscape_raw if {
	plan := _set("/events/0/services/0/landscape_type", 1)
	_denies_only(plan, 10, _svc, `service "quicklook" has a non-string landscape_type (expected a string: ocean or land)`)
}
