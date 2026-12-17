#!/usr/bin/env python3
"""Generate ansible/inventory/vms.yml from the Terraform output vm_inventory.

Single source of truth: each unit's Terraform `vms` map. This script reads the
non-sensitive `vm_inventory` output (never the full state), validates its schema,
and writes the generated Ansible guest inventory. A VM is included only when its
per-guest runtime config exists at
`inventory/host_vars/<pve_host>/vms/<guest>/main.yml`; the file is the opt-in
marker for the optional guest layer.

Usage:
  gen_vms_inventory.py --tg terragrunt --unit-dir terraform/envs/pve_cluster_1 \
      --out ansible/inventory/vms.yml
"""

from __future__ import annotations

import argparse
import ipaddress
import json
import os
import subprocess
import sys
from pathlib import Path

ALLOWED_FIELDS = {"vm_id", "node", "ip", "dhcp", "tags"}


class ContractError(Exception):
    pass


def parse_node_host_map(raw: str) -> dict[str, str]:
    mapping: dict[str, str] = {}
    if not raw:
        return mapping
    for entry in raw.split(","):
        entry = entry.strip()
        if not entry:
            continue
        node, sep, host = entry.partition("=")
        node, host = node.strip(), host.strip()
        if not sep or not node or not host:
            raise ContractError(f"invalid --node-host-map entry {entry!r}; expected NODE=HOST")
        if node in mapping:
            raise ContractError(f"duplicate node in --node-host-map: {node}")
        mapping[node] = host
    return mapping


def parse_output(unit_dir: str, tg: str) -> dict:
    proc = subprocess.run(
        [tg, "run", "--", "output", "-json", "vm_inventory"],
        cwd=unit_dir,
        capture_output=True,
        text=True,
    )
    if proc.returncode != 0:
        detail = (proc.stderr or proc.stdout or "").strip()
        raise ContractError(
            f"`{tg} run -- output -json vm_inventory` failed in {unit_dir}"
            + (f": {detail}" if detail else "")
        )
    raw = proc.stdout.strip()
    if not raw:
        raise ContractError(f"empty vm_inventory output in {unit_dir}")
    try:
        value = json.loads(raw)
    except json.JSONDecodeError as exc:
        raise ContractError(f"invalid JSON from vm_inventory output in {unit_dir}: {exc}")
    if not isinstance(value, dict):
        raise ContractError(
            f"vm_inventory output in {unit_dir} must be a JSON object, got {type(value).__name__}"
        )
    return value


def validate_inventory(value: dict, unit_dir: str) -> dict[str, dict]:
    out: dict[str, dict] = {}
    for name, fields in value.items():
        if not isinstance(name, str) or not name.strip() or any(c.isspace() for c in name):
            raise ContractError(f"{unit_dir}: invalid VM name {name!r}")
        if not isinstance(fields, dict):
            raise ContractError(f"{unit_dir}: vm_inventory[{name}] must be an object")
        unknown = set(fields) - ALLOWED_FIELDS
        missing = ALLOWED_FIELDS - set(fields)
        if unknown:
            raise ContractError(
                f"{unit_dir}: vm_inventory[{name}] has unexpected field(s): {', '.join(sorted(unknown))} "
                f"(allowed: {', '.join(sorted(ALLOWED_FIELDS))})"
            )
        if missing:
            raise ContractError(
                f"{unit_dir}: vm_inventory[{name}] is missing field(s): {', '.join(sorted(missing))}"
            )
        node = fields["node"]
        if not isinstance(node, str) or not node.strip():
            raise ContractError(f"{unit_dir}: vm_inventory[{name}].node must be a non-empty string")
        ip = fields["ip"]
        if not isinstance(ip, str):
            raise ContractError(f"{unit_dir}: vm_inventory[{name}].ip must be a string")
        dhcp = fields["dhcp"]
        if not isinstance(dhcp, bool):
            raise ContractError(f"{unit_dir}: vm_inventory[{name}].dhcp must be a boolean")
        if dhcp != (ip.strip() == ""):
            raise ContractError(
                f"{unit_dir}: vm_inventory[{name}] has inconsistent ip/dhcp "
                f"(ip={ip!r}, dhcp={dhcp!r})"
            )
        tags = fields["tags"]
        if not isinstance(tags, list) or not all(isinstance(t, str) for t in tags):
            raise ContractError(f"{unit_dir}: vm_inventory[{name}].tags must be a list of strings")
        vm_id = fields["vm_id"]
        if not isinstance(vm_id, int) or isinstance(vm_id, bool):
            raise ContractError(f"{unit_dir}: vm_inventory[{name}].vm_id must be an integer")
        if ip.strip():
            try:
                ipaddress.ip_address(ip.strip())
            except ValueError:
                raise ContractError(f"{unit_dir}: vm_inventory[{name}].ip is not a valid IP address ({ip!r})")
        out[name] = {
            "vm_id": vm_id,
            "node": node.strip(),
            "ip": ip.strip(),
            "dhcp": dhcp,
            "tags": tags,
        }
    return out


def resolve_pve_host(node: str, node_host_map: dict[str, str], host_vars_dir: Path) -> str:
    host = node_host_map.get(node, node)
    if not (host_vars_dir / host).is_dir():
        hint = (
            f"; pass --node-host-map {node}=<ansible-host> or VMS_NODE_HOST_MAP='{node}=<ansible-host>'"
            if node not in node_host_map
            else f"; mapped to {host!r}"
        )
        raise ContractError(
            f"no Ansible host_vars directory for PVE node {node!r} at {host_vars_dir / host}{hint}"
        )
    return host


def collect(
    units: list[dict],
    node_host_map: dict[str, str],
    host_vars_dir: Path,
) -> dict[str, dict[str, str]]:
    hosts: dict[str, dict[str, str]] = {}
    for entry in units:
        for name, vm in entry["vms"].items():
            if name in hosts:
                raise ContractError(f"duplicate VM name across units: {name}")
            pve_host = resolve_pve_host(vm["node"], node_host_map, host_vars_dir)
            guest_dir = host_vars_dir / pve_host / "vms" / name
            guest_main = guest_dir / "main.yml"
            if not guest_main.is_file():
                continue
            if vm["dhcp"] or not vm["ip"]:
                raise ContractError(
                    f"runtime-managed VM {name!r} has no static IP (DHCP); "
                    f"set ip_cidr for it in Terraform or remove {guest_main} to opt out"
                )
            if not (host_vars_dir / pve_host / "vault.yml").is_file():
                raise ContractError(
                    f"PVE host {pve_host!r} has no vault.yml required by playbooks/vms.yml "
                    f"({host_vars_dir / pve_host / 'vault.yml'})"
                )
            hosts[name] = {"ansible_host": vm["ip"], "pve_host": pve_host}
    return hosts


def render(hosts: dict[str, dict[str, str]], units: list[str]) -> str:
    lines = [
        "---",
        "# Generated by: make vms-sync (Terraform output vm_inventory; DO NOT EDIT).",
        f"# Source unit(s): {', '.join(units)}.",
        "# Regenerate: make vms-sync; gitignored; consumed by `make configure` / playbooks/vms.yml.",
        "vms:",
        "  hosts:",
    ]
    for name in sorted(hosts):
        entry = hosts[name]
        lines.append(f"    {name}:")
        lines.append(f"      ansible_host: {json.dumps(entry['ansible_host'])}")
        lines.append(f"      pve_host: {json.dumps(entry['pve_host'])}")
    return "\n".join(lines) + "\n"


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--tg", default="terragrunt", help="terragrunt binary")
    ap.add_argument(
        "--unit-dir",
        action="append",
        dest="unit_dirs",
        help="Terraform unit directory (repeatable; default terraform/envs/pve_cluster_1)",
    )
    ap.add_argument("--out", default="ansible/inventory/vms.yml", help="generated inventory path")
    ap.add_argument(
        "--host-vars-dir",
        default="ansible/inventory/host_vars",
        help="Ansible host_vars directory (opt-in check and vault.yml validation)",
    )
    ap.add_argument(
        "--node-host-map",
        default=os.environ.get("VMS_NODE_HOST_MAP", ""),
        help="comma-separated PVE node to Ansible inventory host mapping, e.g. pve-a=pve-1,pve-b=pve-2",
    )
    args = ap.parse_args(argv[1:])

    unit_dirs = args.unit_dirs or ["terraform/envs/pve_cluster_1"]
    try:
        node_host_map = parse_node_host_map(args.node_host_map)
        host_vars_dir = Path(args.host_vars_dir)
        units = []
        for unit_dir in unit_dirs:
            raw = validate_inventory(parse_output(unit_dir, args.tg), unit_dir)
            units.append({"unit": unit_dir, "vms": raw})
        hosts = collect(units, node_host_map, host_vars_dir)
        if not hosts:
            raise ContractError(
                "no runtime-managed VMs found: create inventory/host_vars/<pve_host>/vms/<guest>/main.yml "
                "for the guests to configure (or verify the node-to-host mapping)"
            )
        content = render(hosts, [u["unit"] for u in units])
    except ContractError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1

    out = Path(args.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    if out.is_file() and out.read_text(encoding="utf-8") == content:
        print(f"vms inventory: {out} unchanged ({len(hosts)} host(s))")
        return 0
    tmp = out.with_suffix(out.suffix + ".tmp")
    tmp.write_text(content, encoding="utf-8")
    tmp.replace(out)
    print(f"vms inventory: {out} generated ({len(hosts)} host(s): {', '.join(sorted(hosts))})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
