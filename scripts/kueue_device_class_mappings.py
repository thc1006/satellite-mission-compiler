#!/usr/bin/env python3
"""Add resources.deviceClassMappings entries to Kueue's kueue-manager-config.

Offline it reads the ConfigMap from FILE or stdin and prints the merged one. With
--apply it reads the live ConfigMap and, only if the merge changed it, replaces it
and restarts the controller, which reads its configuration only at startup.
"""

from __future__ import annotations

import argparse
import copy
import subprocess
import sys
from typing import Any

import yaml

KEY = "controller_manager_config.yaml"
FIELD_MANAGER = "kueue-device-class-mappings"


class _UniqueKeyLoader(yaml.SafeLoader):
    """Refuses a repeated key, as Kueue's strict decoder does."""

    def construct_mapping(self, node: yaml.MappingNode, deep: bool = False) -> dict[Any, Any]:
        seen = set()
        for key_node, _ in node.value:
            key = self.construct_object(key_node, deep=deep)
            if key in seen:
                raise yaml.constructor.ConstructorError(
                    None, None, f"found duplicate key {key!r}", key_node.start_mark
                )
            seen.add(key)
        return super().construct_mapping(node, deep=deep)


def _resources_span(body: str) -> tuple[int, int] | None:
    """Offsets of the one top-level `resources:` block, or None.

    The block runs to the next top-level key. Comment and blank lines in column
    0 count as inside it, except the ones that end it, which belong to what
    follows."""
    lines = body.splitlines(keepends=True)
    starts = [i for i, line in enumerate(lines) if line.startswith("resources:")]
    if len(starts) != 1:
        return None
    first = last = starts[0]
    for i in range(first + 1, len(lines)):
        line = lines[i]
        if line[:1] in (" ", "\t"):
            last = i
        elif line.strip() and not line.startswith("#"):
            break
    offset = sum(len(line) for line in lines[:first])
    return offset, offset + sum(len(line) for line in lines[first : last + 1])


class MergeError(Exception):
    """A wanted mapping would change or contradict one already configured."""


def parse_mapping(text: str) -> tuple[str, str]:
    name, sep, device_class = text.partition("=")
    if not sep or not name or not device_class:
        raise argparse.ArgumentTypeError(f"expected NAME=DEVICECLASS, got {text!r}")
    return name, device_class


def merge_mappings(
    config: dict[str, Any], wanted: list[tuple[str, str]]
) -> tuple[dict[str, Any], list[str]]:
    """Return a copy of config holding every wanted mapping, and the ones it added.

    Kueue refuses a DeviceClass in two device-count mappings, so a class mapped to
    another name is an error rather than moved: a ClusterQueue may quote that name.
    """
    merged = copy.deepcopy(config)
    resources = merged.get("resources") or {}
    mappings = (resources.get("deviceClassMappings") or []) if isinstance(resources, dict) else None
    if not isinstance(mappings, list) or not all(isinstance(m, dict) for m in mappings):
        raise MergeError("resources.deviceClassMappings is not a list of mappings")
    excluded = resources.get("excludeDeviceClassNames") or []
    added = []
    for name, device_class in wanted:
        owner = next((m for m in mappings if device_class in (m.get("deviceClassNames") or [])), None)
        if owner is not None:
            if owner.get("name") != name:
                raise MergeError(
                    f"DeviceClass {device_class} is mapped to {owner.get('name')}, not {name}"
                )
            if owner.get("sources"):
                raise MergeError(f"{name} charges counter or capacity sources, not whole devices")
            continue
        if device_class in excluded:
            raise MergeError(f"DeviceClass {device_class} is listed in excludeDeviceClassNames")
        target = next((m for m in mappings if m.get("name") == name), None)
        if target is None:
            mappings.append({"name": name, "deviceClassNames": [device_class]})
        elif target.get("sources"):
            raise MergeError(f"{name} charges counter or capacity sources, not whole devices")
        else:
            target["deviceClassNames"] = [*(target.get("deviceClassNames") or []), device_class]
        added.append(f"{name}={device_class}")
    if added:
        resources["deviceClassMappings"] = mappings
        merged["resources"] = resources
    return merged, added


def merge_config_text(text: str, wanted: list[tuple[str, str]]) -> tuple[str, list[str]]:
    """Merge into the configuration text, rewriting only its resources block.

    Everything outside that block keeps its bytes, comments included. If the edit
    does not parse back to the merged configuration, the whole of it is dumped.
    """
    config = yaml.safe_load(text)
    if not isinstance(config, dict):
        raise MergeError(f"{KEY} is not a YAML mapping")
    merged, added = merge_mappings(config, wanted)
    if not added:
        return text, added
    body = text if text.endswith("\n") else text + "\n"
    block = yaml.safe_dump({"resources": merged["resources"]}, sort_keys=False)
    span = _resources_span(body)
    # Appending beside a resources key the scan missed would write it twice.
    if (span is not None) == ("resources" in config):
        edited = body[: span[0]] + block + body[span[1] :] if span else body + block
        try:
            # safe_load keeps the last of two equal keys; Kueue refuses to start.
            if yaml.load(edited, Loader=_UniqueKeyLoader) == merged:  # noqa: S506
                return edited, added
        except yaml.YAMLError:
            pass
    return yaml.safe_dump(merged, sort_keys=False), added


def merge_configmap(
    configmap: Any, wanted: list[tuple[str, str]]
) -> tuple[dict[str, Any], list[str]]:
    is_configmap = isinstance(configmap, dict) and configmap.get("kind") == "ConfigMap"
    data = configmap.get("data") if is_configmap else None
    if not isinstance(data, dict) or not isinstance(data.get(KEY), str):
        raise MergeError(f"input is not a ConfigMap with data.{KEY}")
    text, added = merge_config_text(data[KEY], wanted)
    merged = copy.deepcopy(configmap)
    merged["data"][KEY] = text
    return merged, added


class _Dumper(yaml.SafeDumper):
    pass


def _represent_str(dumper: yaml.SafeDumper, value: str) -> yaml.ScalarNode:
    # PyYAML falls back to quoting where a literal block cannot hold the value.
    return dumper.represent_scalar("tag:yaml.org,2002:str", value, style="|" if "\n" in value else None)


_Dumper.add_representer(str, _represent_str)


def dump(configmap: dict[str, Any]) -> str:
    return yaml.dump(configmap, Dumper=_Dumper, sort_keys=False)


def _kubectl(*args: str, stdin: str | None = None) -> str:
    proc = subprocess.run(["kubectl", *args], input=stdin, capture_output=True, text=True)
    if proc.returncode != 0:
        raise MergeError(f"kubectl {' '.join(args)}: {proc.stderr.strip()}")
    return proc.stdout


def apply(namespace: str, name: str, deployment: str, wanted: list[tuple[str, str]]) -> None:
    live = yaml.safe_load(_kubectl("get", "configmap", name, "-n", namespace, "-o", "yaml"))
    merged, added = merge_configmap(live, wanted)
    if not added:
        print(f"{namespace}/{name} unchanged; the controller was not restarted")
        return
    # The read's resourceVersion stays in the object, so a concurrent edit fails here.
    _kubectl("replace", f"--field-manager={FIELD_MANAGER}", "-f", "-", stdin=dump(merged))
    print(f"{namespace}/{name}: added {', '.join(added)}")
    _kubectl("rollout", "restart", f"deployment/{deployment}", "-n", namespace)
    _kubectl("rollout", "status", f"deployment/{deployment}", "-n", namespace, "--timeout=5m")
    print(f"deployment/{deployment} restarted")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Add deviceClassMappings to kueue-manager-config.")
    parser.add_argument(
        "--map", dest="mappings", action="append", required=True, type=parse_mapping,
        metavar="NAME=DEVICECLASS", help="logical resource name and the DeviceClass it counts",
    )
    parser.add_argument("--apply", action="store_true", help="merge into the live ConfigMap")
    parser.add_argument("--namespace", default="kueue-system")
    parser.add_argument("--configmap", default="kueue-manager-config")
    parser.add_argument("--deployment", default="kueue-controller-manager")
    parser.add_argument("file", nargs="?", help="ConfigMap YAML or JSON (default: stdin)")
    args = parser.parse_args(argv)
    try:
        if args.apply:
            if args.file:
                parser.error("--apply reads the live ConfigMap; do not pass a file")
            apply(args.namespace, args.configmap, args.deployment, args.mappings)
            return 0
        if args.file:
            with open(args.file, encoding="utf-8") as f:
                source = f.read()
        else:
            source = sys.stdin.read()
        merged, added = merge_configmap(yaml.safe_load(source), args.mappings)
    except (MergeError, OSError, yaml.YAMLError) as err:
        print(f"error: {err}", file=sys.stderr)
        return 1
    print(f"added: {', '.join(added)}" if added else "unchanged", file=sys.stderr)
    sys.stdout.write(dump(merged))
    return 0


if __name__ == "__main__":
    sys.exit(main())
