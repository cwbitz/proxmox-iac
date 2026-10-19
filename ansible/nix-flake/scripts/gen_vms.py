#!/usr/bin/env python3
"""Generated bridge: Terraform -> Nix for the per-VM NixOS images.

Single source of truth: the operator's `terraform/envs/<unit>/terraform.tfvars`
(the `vms` map). This script asks Terraform (via Terragrunt, so the unit's
generated backend/provider/var files are wired up) to evaluate the per-VM
`nixos` blocks and writes the result to
`ansible/nix-flake/generated/vms.json`, which the flake imports to build one
NixOS image per VM. The output file is GENERATED; never hand-edit it (it is
gitignored). See AGENTS.md -> Conventions -> "Variable ownership & generated
bridges", and docs/design-terraform-env-terragrunt.md -> "Generated bridge".

Standard library only (no Terraform/HCL parsing here: Terraform itself
evaluates the expression, so this stays version-proof).
"""

from __future__ import annotations

import argparse
import ipaddress
import json
import subprocess
import sys
from pathlib import Path

# Terraform expression: emit the per-VM NixOS settings as JSON. `jsonencode`
# makes the console output trivially parseable (it is then double-encoded as a
# quoted string by `terraform console`).
EXPR = (
    "jsonencode([for n, v in var.vms : "
    "{ name = n, packages = v.nixos.packages, docker = v.nixos.docker, "
    "node_exporter = coalesce(v.node_exporter, var.vm_defaults.node_exporter, true), "
    # The VM's static address (ip_cidr without the prefix), so the NixOS image can
    # pin node_exporter's single listen address instead of the 0.0.0.0 default.
    # `ip_cidr` is `optional(string, "")`, so a DHCP VM passes the empty-string
    # test — `coalesce(v.ip_cidr, "")` would ERROR here (coalesce rejects an empty
    # string result), which is why both lines below test the attribute directly.
    'ip = (v.ip_cidr == "" ? "" : split("/", v.ip_cidr)[0]), '
    'upgrade_policy = coalesce(v.upgrade_policy, var.vm_defaults.upgrade_policy, "off"), '
    'upgrade_time = coalesce(v.upgrade_time, var.vm_defaults.upgrade_time, "03:00"), '
    "swap_size_gb = coalesce(v.swap_size_gb, var.vm_defaults.swap_size_gb, 0), "
    # DHCP only when the VM has NO static IP+gateway; a static VM must not let
    # NixOS' default DHCP add a second address on the cloud-init-configured NIC.
    'dhcp = (v.ip_cidr == "" && v.gateway == "") } '
    "if try(v.nixos, null) != null])"
)


def run_console(tg: str, unit_dir: str) -> str:
    proc = subprocess.run(
        [tg, "run", "--", "console"],
        cwd=unit_dir,
        input=EXPR + "\n",
        capture_output=True,
        text=True,
    )
    if proc.returncode != 0:
        sys.stderr.write(proc.stderr)
        raise SystemExit(f"ERROR: `{tg} run -- console` failed (rc={proc.returncode})")
    out = proc.stdout.strip()
    if not out:
        raise SystemExit("ERROR: empty output from `terraform console`")
    # `terraform console` prints the value on the last non-empty line; it can
    # print warnings earlier, so take the last line.
    return out.splitlines()[-1].strip()


def decode(raw: str):
    """Decode the console value: jsonencode -> JSON string -> JSON data."""
    value = json.loads(raw)
    if isinstance(value, str):
        value = json.loads(value)
    if not isinstance(value, list):
        raise SystemExit(f"ERROR: expected a JSON list, got {type(value).__name__}")
    return value


def normalize(vms: list) -> list:
    out = []
    seen = set()
    for vm in vms:
        name = str(vm.get("name", "")).strip()
        if not name:
            raise SystemExit("ERROR: a vms entry with an empty name was produced")
        if name in seen:
            raise SystemExit(f"ERROR: duplicate VM name '{name}'")
        seen.add(name)
        packages = vm.get("packages") or []
        if not isinstance(packages, list) or not all(isinstance(p, str) for p in packages):
            raise SystemExit(f"ERROR: {name}.nixos.packages must be a list of strings")
        docker = vm.get("docker")
        if not isinstance(docker, bool):
            raise SystemExit(f"ERROR: {name}.nixos.docker must be a boolean")
        node_exporter = vm.get("node_exporter", True)
        if not isinstance(node_exporter, bool):
            raise SystemExit(f"ERROR: {name}.node_exporter must be a boolean")
        ip = str(vm.get("ip", "") or "").strip()
        if ip:
            # The flake pins node_exporter's listen address to it, so a bad value
            # must fail here (at bridge generation) instead of at image build.
            try:
                ipaddress.ip_address(ip)
            except ValueError:
                raise SystemExit(f"ERROR: {name}: ip_cidr did not yield a valid address ({ip!r})")
        upgrade_policy = vm.get("upgrade_policy", "off")
        if upgrade_policy not in ("off", "notify", "upgrade", "upgrade-reboot"):
            raise SystemExit(f"ERROR: {name}.upgrade_policy must be off|notify|upgrade|upgrade-reboot")
        upgrade_time = vm.get("upgrade_time", "03:00")
        if not isinstance(upgrade_time, str):
            raise SystemExit(f"ERROR: {name}.upgrade_time must be an HH:MM string")
        swap_size_gb = vm.get("swap_size_gb", 0)
        if not isinstance(swap_size_gb, int) or isinstance(swap_size_gb, bool) or swap_size_gb < 0:
            raise SystemExit(f"ERROR: {name}.swap_size_gb must be an integer >= 0 (GiB)")
        dhcp = vm.get("dhcp", True)
        if not isinstance(dhcp, bool):
            raise SystemExit(f"ERROR: {name}.dhcp must be a boolean")
        out.append({
            "name": name,
            "packages": packages,
            "docker": docker,
            "node_exporter": node_exporter,
            "ip": ip,
            "upgrade_policy": upgrade_policy,
            "upgrade_time": upgrade_time,
            "swap_size_gb": swap_size_gb,
            "dhcp": dhcp,
        })
    out.sort(key=lambda v: v["name"])
    return out


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--tg", default="terragrunt", help="terragrunt binary")
    ap.add_argument("--unit-dir", default="terraform/envs/pve_cluster_1", help="Terraform unit (env) directory")
    ap.add_argument(
        "--out",
        default="ansible/nix-flake/generated/vms.json",
        help="generated bridge output path",
    )
    args = ap.parse_args()

    raw = run_console(args.tg, args.unit_dir)
    vms = normalize(decode(raw))

    payload = {
        "_generated": "make nixos-sync (Terraform -> Nix bridge; DO NOT EDIT)",
        "vms": vms,
    }
    out = Path(args.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(payload, indent=2, sort_keys=False) + "\n")

    if vms:
        print(f"nixos bridge: {out} ({len(vms)} per-VM config(s): {', '.join(v['name'] for v in vms)})")
    else:
        print(f"nixos bridge: {out} (no per-VM nixos VMs declared)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
