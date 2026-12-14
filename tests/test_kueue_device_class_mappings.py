"""scripts/kueue_device_class_mappings.py adds mappings to Kueue's configuration.

The ConfigMap holds Kueue's whole configuration as one string, so the merge has to
leave every other key, and the operator's comments, as it found them.
"""

import importlib.util
import os
import sys
from pathlib import Path

import pytest
import yaml

REPO = Path(__file__).resolve().parent.parent
SCRIPT = REPO / "scripts" / "kueue_device_class_mappings.py"
FIXTURE = REPO / "tests" / "fixtures" / "kueue-manager-config-v0.21.1.yaml"

_spec = importlib.util.spec_from_file_location("_kueue_mappings", SCRIPT)
kdcm = importlib.util.module_from_spec(_spec)
sys.modules[_spec.name] = kdcm
_spec.loader.exec_module(kdcm)

KEY = kdcm.KEY
BOTH = [("dra.gpu.nvidia.com", "gpu.nvidia.com"), ("dra.cpu", "dra.cpu")]
BOTH_ARGS = ["--map", "dra.gpu.nvidia.com=gpu.nvidia.com", "--map", "dra.cpu=dra.cpu"]
HOST_RESOURCES = """\
resources:
  deviceClassMappings:
  - name: dra.gpu.nvidia.com
    deviceClassNames:
    - gpu.nvidia.com
  - name: dra.cpu
    deviceClassNames:
    - dra.cpu
"""


def _default_text() -> str:
    return yaml.safe_load(FIXTURE.read_text(encoding="utf-8"))["data"][KEY]


def _configmap(text: str) -> dict:
    cm = yaml.safe_load(FIXTURE.read_text(encoding="utf-8"))
    cm["data"][KEY] = text
    return cm


def test_absent_mappings_are_appended_and_the_rest_keeps_its_bytes():
    original = _default_text()
    assert "deviceClassMappings:" not in original and "#resources:" in original

    text, added = kdcm.merge_config_text(original, BOTH)

    assert added == ["dra.gpu.nvidia.com=gpu.nvidia.com", "dra.cpu=dra.cpu"]
    # The live host config is exactly this: the release default with the block appended.
    assert text == original + HOST_RESOURCES
    expected = yaml.safe_load(original) | yaml.safe_load(HOST_RESOURCES)
    assert yaml.safe_load(text) == expected


def test_mappings_already_present_change_nothing():
    present = _default_text() + HOST_RESOURCES
    assert kdcm.merge_config_text(present, BOTH) == (present, [])

    cm = _configmap(present)
    merged, added = kdcm.merge_configmap(cm, BOTH)
    assert added == [] and merged == cm


def test_a_class_mapped_to_another_name_is_refused():
    text = _default_text() + (
        "resources:\n  deviceClassMappings:\n  - name: gpu\n    deviceClassNames:\n"
        "    - gpu.nvidia.com\n"
    )
    with pytest.raises(kdcm.MergeError, match="gpu.nvidia.com is mapped to gpu"):
        kdcm.merge_config_text(text, BOTH)


def test_other_configuration_survives_the_merge():
    resources = {
        "excludeResourcePrefixes": ["example.com/"],
        "transformations": [{"input": "nvidia.com/mig-4g.5gb", "strategy": "Replace",
                             "outputs": {"example.com/accelerator-memory": "5Gi"}}],
        "deviceClassMappings": [{"name": "example.com/fpga", "deviceClassNames": ["fpga.example.com"]}],
    }
    original = _default_text() + yaml.safe_dump({"resources": resources}, sort_keys=False)
    before = yaml.safe_load(original)

    text, added = kdcm.merge_config_text(original, BOTH)
    after = yaml.safe_load(text)

    assert added == ["dra.gpu.nvidia.com=gpu.nvidia.com", "dra.cpu=dra.cpu"]
    assert {k: v for k, v in after.items() if k != "resources"} == {
        k: v for k, v in before.items() if k != "resources"
    }
    assert {k: v for k, v in after["resources"].items() if k != "deviceClassMappings"} == {
        k: v for k, v in resources.items() if k != "deviceClassMappings"
    }
    assert after["resources"]["deviceClassMappings"] == resources["deviceClassMappings"] + [
        {"name": "dra.gpu.nvidia.com", "deviceClassNames": ["gpu.nvidia.com"]},
        {"name": "dra.cpu", "deviceClassNames": ["dra.cpu"]},
    ]
    assert text.startswith(original.split("\nresources:\n")[0])


def test_only_the_missing_mapping_is_added():
    gpu_only = _default_text() + HOST_RESOURCES.split("  - name: dra.cpu")[0]
    text, added = kdcm.merge_config_text(gpu_only, BOTH)
    assert added == ["dra.cpu=dra.cpu"]
    assert text == _default_text() + HOST_RESOURCES


def test_a_class_joins_an_existing_mapping_of_the_same_name():
    config = {"resources": {"deviceClassMappings": [
        {"name": "dra.cpu", "deviceClassNames": ["cpu.example.com"]}]}}
    merged, added = kdcm.merge_mappings(config, [("dra.cpu", "dra.cpu")])
    assert added == ["dra.cpu=dra.cpu"]
    assert merged["resources"]["deviceClassMappings"] == [
        {"name": "dra.cpu", "deviceClassNames": ["cpu.example.com", "dra.cpu"]}]
    assert config["resources"]["deviceClassMappings"][0]["deviceClassNames"] == ["cpu.example.com"]


@pytest.mark.parametrize("resources, message", [
    ({"excludeDeviceClassNames": ["dra.cpu"]}, "excludeDeviceClassNames"),
    ({"deviceClassMappings": [{"name": "dra.cpu", "deviceClassNames": ["other"],
                               "sources": [{"capacity": {"name": "cpu"}}]}]}, "sources"),
    ({"deviceClassMappings": {"name": "dra.cpu"}}, "not a list"),
    ({"deviceClassMappings": [{"name": "dra.cpu", "deviceClassNames": ["dra.cpu"],
                               "sources": [{"capacity": {"name": "cpu"}}]}]}, "sources"),
])
def test_mappings_kueue_would_refuse_are_not_written(resources, message):
    with pytest.raises(kdcm.MergeError, match=message):
        kdcm.merge_mappings({"resources": resources}, [("dra.cpu", "dra.cpu")])


def test_a_resources_key_the_edit_cannot_find_is_never_written_twice():
    original = _default_text() + '"resources": {excludeResourcePrefixes: [example.com/]}\n'
    text, added = kdcm.merge_config_text(original, BOTH)
    assert added
    assert yaml.safe_load(text)["resources"] == {
        "excludeResourcePrefixes": ["example.com/"],
        "deviceClassMappings": yaml.safe_load(HOST_RESOURCES)["resources"]["deviceClassMappings"],
    }
    keys = [n[0].value for n in yaml.compose(text).value]
    assert keys.count("resources") == 1


@pytest.mark.parametrize("newline", ["\n", "\r\n"])
@pytest.mark.parametrize("inside", ["#  quotaCheckStrategy: BlockAdmission", ""])
def test_a_column_zero_line_inside_resources_does_not_split_the_block(newline, inside):
    """A column-0 comment or blank line inside resources does not end the block."""
    original = newline.join([
        "kind: Configuration", "resources:", "  excludeResourcePrefixes: []", inside,
        "  transformations:", "  - input: nvidia.com/mig-4g.5gb", "    strategy: Replace",
        "# about the next key", "", "namespace: kueue-system", "",
    ])
    text, added = kdcm.merge_config_text(original, [("dra.cpu", "dra.cpu")])
    assert added == ["dra.cpu=dra.cpu"]
    resources = [n for n in yaml.compose(text).value if n[0].value == "resources"][0][1]
    assert [k.value for k, _ in resources.value] == [
        "excludeResourcePrefixes", "transformations", "deviceClassMappings"]
    assert "# about the next key" in text


def test_a_rewrite_that_would_repeat_a_key_is_dumped_whole():
    """safe_load keeps the last of two equal keys; Kueue refuses the file."""
    original = _default_text() + "namespace: a\nnamespace: b\n"
    text, added = kdcm.merge_config_text(original, [("dra.cpu", "dra.cpu")])
    assert added
    yaml.load(text, Loader=kdcm._UniqueKeyLoader)  # noqa: S506


def test_a_second_merge_is_a_no_op():
    once, _ = kdcm.merge_configmap(_configmap(_default_text()), BOTH)
    twice, added = kdcm.merge_configmap(yaml.safe_load(kdcm.dump(once)), BOTH)
    assert added == [] and twice == once


@pytest.mark.parametrize("doc", [
    None, [], {"kind": "Secret", "data": {KEY: "a: 1\n"}}, {"kind": "ConfigMap", "data": {}},
])
def test_input_that_is_not_the_configmap_is_refused(doc):
    with pytest.raises(kdcm.MergeError, match="not a ConfigMap"):
        kdcm.merge_configmap(doc, BOTH)


def test_cli_reads_a_file_and_prints_the_merged_configmap(capsys):
    assert kdcm.main([*BOTH_ARGS, str(FIXTURE)]) == 0
    out, err = capsys.readouterr()
    assert err.strip() == "added: dra.gpu.nvidia.com=gpu.nvidia.com, dra.cpu=dra.cpu"
    cm = yaml.safe_load(out)
    assert cm["metadata"]["name"] == "kueue-manager-config"
    assert cm["data"][KEY] == _default_text() + HOST_RESOURCES
    assert f"  {KEY}: |\n" in out


def test_cli_refusal_prints_nothing_to_stdout(tmp_path, capsys):
    path = tmp_path / "cm.yaml"
    path.write_text(kdcm.dump(_configmap(_default_text() + HOST_RESOURCES)), encoding="utf-8")
    assert kdcm.main(["--map", "other=dra.cpu", str(path)]) == 1
    out, err = capsys.readouterr()
    assert out == "" and "dra.cpu is mapped to dra.cpu, not other" in err


def test_cli_rejects_a_mapping_without_a_class(capsys):
    with pytest.raises(SystemExit):
        kdcm.main(["--map", "dra.cpu", str(FIXTURE)])
    assert "expected NAME=DEVICECLASS" in capsys.readouterr().err


def _fake_kubectl(tmp_path: Path, live: dict, monkeypatch) -> Path:
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    kubectl = bin_dir / "kubectl"
    kubectl.write_text(
        "#!/bin/sh\n"
        'printf "%s\\n" "$*" >> "$FAKE_LOG"\n'
        'case "$1" in get) cat "$FAKE_LIVE" ;; replace) cat > "$FAKE_REPLACED" ;; esac\n',
        encoding="utf-8",
    )
    kubectl.chmod(0o755)
    (tmp_path / "live.yaml").write_text(kdcm.dump(live), encoding="utf-8")
    monkeypatch.setenv("PATH", f"{bin_dir}{os.pathsep}{os.environ['PATH']}")
    monkeypatch.setenv("FAKE_LOG", str(tmp_path / "calls"))
    monkeypatch.setenv("FAKE_LIVE", str(tmp_path / "live.yaml"))
    monkeypatch.setenv("FAKE_REPLACED", str(tmp_path / "replaced.yaml"))
    return tmp_path / "calls"


def test_apply_replaces_and_restarts_when_a_mapping_was_added(tmp_path, monkeypatch, capsys):
    live = _configmap(_default_text())
    live["metadata"]["resourceVersion"] = "2947"
    calls = _fake_kubectl(tmp_path, live, monkeypatch)

    assert kdcm.main(["--apply", *BOTH_ARGS]) == 0

    assert calls.read_text(encoding="utf-8").splitlines() == [
        "get configmap kueue-manager-config -n kueue-system -o yaml",
        "replace --field-manager=kueue-device-class-mappings -f -",
        "rollout restart deployment/kueue-controller-manager -n kueue-system",
        "rollout status deployment/kueue-controller-manager -n kueue-system --timeout=5m",
    ]
    replaced = yaml.safe_load((tmp_path / "replaced.yaml").read_text(encoding="utf-8"))
    assert replaced["metadata"]["resourceVersion"] == "2947"
    assert replaced["data"][KEY] == _default_text() + HOST_RESOURCES
    assert "restarted" in capsys.readouterr().out


def test_apply_leaves_an_unchanged_configmap_and_controller_alone(tmp_path, monkeypatch, capsys):
    calls = _fake_kubectl(tmp_path, _configmap(_default_text() + HOST_RESOURCES), monkeypatch)

    assert kdcm.main(["--apply", *BOTH_ARGS]) == 0

    assert calls.read_text(encoding="utf-8").splitlines() == [
        "get configmap kueue-manager-config -n kueue-system -o yaml",
    ]
    assert not (tmp_path / "replaced.yaml").exists()
    assert "unchanged" in capsys.readouterr().out
