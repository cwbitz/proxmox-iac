#!/usr/bin/env python3
"""Audit ansible/inventory/host_vars/example/main.yml against the project's knobs.

`make prep` copies the example (comment-free) to
``ansible/inventory/host_vars/<host>/main.yml``, so the example is the template for
every new host and must carry every operator knob with its project default. This
audit (run by ``make lint`` / CI) keeps that true:

* **Presence** — every operator knob, i.e. every variable declared in
  ``ansible/roles/*/defaults/main.yml`` or
  ``ansible/inventory/group_vars/all/*.yml``, must be an active entry in the
  example. Nested operator domains (``nut``, ``pbs``, ``nixos``, ``system``,
  ``datacenter``, ``webui``, ``host_network``, ``monitoring``) are present as
  one mapping; the flat role aliases they derive are skipped here and validated
  field-by-field in ``playbooks/validate_knobs.yml``.
* **Value** — its example value must equal the EFFECTIVE default (group_vars wins
  over the role default), so scaffolding a host is behaviour-neutral.
* **Derived knobs** — a knob whose value is derived from another variable at run
  time (e.g. ``x | default(<derived>)``, or a vault mapping) is NOT an operator
  knob: it must be omitted from the example (setting it, even empty, defeats the
  derivation).
* Not per-host knobs (skipped): the SSH connection wiring, role-internal
  constants that happen to live in defaults/ and control-node tooling — see the
  explicit sets below. Guest-layer roles (`GUEST_ROLES`) are also skipped: their
  knobs live in `host_vars/<pve-host>/vms/<guest>/main.yml`, not in the PVE
  host's example.
  Per-cluster policy (``group_vars/pve_cluster_<N>/main.yml``) is deliberately not
  audited: it is shared by every host of a cluster, not part of the per-host
  template.

Knobs consumed with an inline ``| default(...)`` in tasks/templates are not
declared anywhere, so this audit cannot discover them; the example still documents
them, but only the defaults/ + wiring surface is guaranteed here.

Standard library only (like the other scripts/), so a plain `python3` can run it.
Values are compared with a small scalar parser; a key whose value is a block or
nested structure is presence-checked only.

Usage: audit_example_knobs.py [repo root]      # exit 1 with a report on failure
"""
from __future__ import annotations

import glob
import os
import re
import sys

WIRING = {
    "ansible_core_min_version", "ansible_core_max_version",
    "ansible_core_allow_untested",
    "ssh_common_args",
    "ansible_user", "ansible_password", "ansible_ssh_private_key_file",
    "ansible_become", "ansible_ssh_common_args",
    "users", "users_root_pam_password", "users_admin_pam_password",
    "users_iac_pam_password", "users_admin_gui_password", "users_admin_pam_salt", "users_iac_pam_salt",
}
INTERNAL = {"nut_listen_ips", "nut_config_group", "package_lock_timeout", "users_shell", "users_sudoers_file", "users_root_pam_password", "users_admin_pam_password", "users_iac_pam_password"}
TOOLING = {"helper_vault_password_file"}
GUEST_ROLES = {"vm"}
DERIVED: set[str] = set()
DOMAINS = ("nut", "pbs", "system", "monitoring", "nixos", "datacenter", "webui", "host_network")
DOMAIN_DERIVED = {
    f"{domain}_{suffix}" for domain in DOMAINS for suffix in ("defaults", "cfg")
} | {
    "sshd_cfg",
    "system_timezone", "system_apt_debian_uri",
    "system_apt_pve_enterprise_enable", "system_apt_pve_no_subscription_enable",
    "system_apt_pbs_no_subscription_enable", "system_subscription_nag",
    "system_packages", "system_upgrade", "system_upgrade_require_fresh_install",
    "system_kernel",
    "system_kernel_iommu_passthrough", "system_kernel_iommu_unsafe_interrupts",
    "system_kernel_kvm_ignore_msrs",
    "system_cpu_governor", "system_cpu_energy_performance_preference",
    "monitoring_node_exporter_enable", "monitoring_pve_exporter_enable",
    "datacenter_options_cfg", "datacenter_permissions_users",
    "datacenter_resource_mappings", "datacenter_mappings_pci",
    "datacenter_mappings_pci_enable", "datacenter_mappings_pci_devices",
    "datacenter_mappings_pci_strict", "datacenter_mappings_usb",
    "datacenter_mappings_usb_enable", "datacenter_mappings_usb_devices",
    "datacenter_storage_cfg", "datacenter_storage_vm_disks",
    "webui_language", "webui_theme",
    "host_network_interfaces",
    "pbs_datastore_cfg", "pbs_datastore_device_id", "pbs_datastore_path",
    "pbs_datastore_fs", "pbs_datastore_format", "pbs_datastore_format_force",
    "pbs_gc_schedule", "pbs_verify_job_id", "pbs_verify_schedule",
    "pbs_verify_outdated_after",
    "install_nut", "nut_ups", "nut_driver", "nut_port", "nut_desc",
    "nut_default_battery_charge_low", "nut_override_battery_charge_low",
}

KEY_RE = re.compile(r"^([A-Za-z_][A-Za-z0-9_]*):\s*(.*)$")
CKEY_RE = re.compile(r"^#\s*([A-Za-z_][A-Za-z0-9_]*):\s*(.*)$")

EXAMPLE = "ansible/inventory/host_vars/example/main.yml"
SCAN_GLOBS = [
    "ansible/roles/*/defaults/main.yml",
    "ansible/inventory/group_vars/all/*.yml",
]


def strip_inline_comment(raw: str) -> str:
    """Drop a trailing ` # comment` that is outside quotes."""
    quote = ""
    for index, char in enumerate(raw):
        if quote:
            if char == quote:
                quote = ""
        elif char in "\"'":
            quote = char
        elif char == "#" and (index == 0 or raw[index - 1].isspace()):
            return raw[:index]
    return raw


def split_top_level(text: str) -> list[str]:
    """Split a flow collection body on commas that are outside quotes."""
    items, current, quote, depth = [], "", "", 0
    for char in text:
        if quote:
            current += char
            if char == quote:
                quote = ""
            continue
        if char in "\"'":
            quote = char
            current += char
        elif char in "[{":
            depth += 1
            current += char
        elif char in "]}":
            depth -= 1
            current += char
        elif char == "," and depth == 0:
            items.append(current)
            current = ""
        else:
            current += char
    if current.strip():
        items.append(current)
    return items


def parse_scalar(raw: str):
    """Parse the YAML subset used by the knob values; None = block/nested."""
    text = strip_inline_comment(raw).strip()
    if text == "":
        return None
    if text in ("true", "True"):
        return True
    if text in ("false", "False"):
        return False
    if text.startswith("[") and text.endswith("]"):
        body = text[1:-1].strip()
        return [parse_scalar(item) for item in split_top_level(body)] if body else []
    if len(text) >= 2 and text[0] == text[-1] and text[0] in "\"'":
        return text[1:-1]
    try:
        return int(text)
    except ValueError:
        return text


def scan(path: str) -> tuple[dict, dict]:
    """Return ({key: value}, {key: value}) for ACTIVE and COMMENTED lines."""
    active: dict = {}
    commented: dict = {}
    try:
        handle = open(path, encoding="utf-8")
    except OSError:
        return active, commented
    with handle:
        for line in handle:
            if (m := KEY_RE.match(line)):
                active[m.group(1)] = parse_scalar(m.group(2))
            elif (m := CKEY_RE.match(line)):
                commented[m.group(1)] = parse_scalar(m.group(2))
    return active, commented


def declared_knobs(root: str) -> dict[str, tuple[object, str]]:
    """Effective default per knob: role defaults first, group_vars win."""
    knobs: dict[str, tuple[object, str]] = {}
    paths: list[str] = []
    for pattern in SCAN_GLOBS:
        paths += sorted(glob.glob(os.path.join(root, pattern)))
    for path in paths:
        role = os.path.basename(os.path.dirname(os.path.dirname(path)))
        if role in GUEST_ROLES:
            continue
        for key, value in scan(path)[0].items():
            knobs[key] = (value, os.path.relpath(path, root))
    return knobs


def main(argv: list[str]) -> int:
    root = argv[1] if len(argv) > 1 else os.getcwd()
    example = os.path.join(root, EXAMPLE)
    if not os.path.isfile(example):
        print(f"ERROR: {example} does not exist", file=sys.stderr)
        return 1
    active, commented = scan(example)

    problems: list[str] = []
    knobs = declared_knobs(root)
    for key, (default, source) in sorted(knobs.items()):
        if key in WIRING or key in INTERNAL or key in TOOLING or key in DOMAIN_DERIVED:
            continue
        if key in DERIVED:
            if key in active or key in commented:
                problems.append(
                    f"{key}: must be omitted from the example — its value is derived "
                    f"at run time from another setting ({source})"
                )
            continue
        if key not in active:
            problems.append(f"{key}: missing from the example (default {default!r} in {source})")
            continue
        if default is not None and active[key] != default:
            problems.append(
                f"{key}: example value {active[key]!r} != effective default {default!r} "
                f"({source})"
            )

    for domain in DOMAINS:
        if not os.path.isfile(
            os.path.join(root, "ansible/inventory/group_vars/all", f"{domain}.yml")
        ):
            continue
        if domain not in active:
            problems.append(
                f"{domain}: missing from the example — the per-host operator "
                f"mapping must be present (its fields are validated by "
                f"playbooks/validate_knobs.yml)"
            )

    if problems:
        print(f"audit_example_knobs: {len(problems)} problem(s) in {example}:")
        for problem in problems:
            print(f"  - {problem}")
        return 1
    print(f"audit_example_knobs: OK ({len(knobs)} declared knobs checked)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
