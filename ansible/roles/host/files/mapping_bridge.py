#!/usr/bin/env python3
"""Render terraform/passthrough.auto.tfvars.json from PVE resource mappings.

Reads a JSON object ``{"pci": [...], "usb": [...]}`` on stdin (the raw output
of ``pvesh get /cluster/mapping/{pci,usb} --output-format json``; each entry has
an ``id`` and a ``map`` list of ``k=v`` strings) and writes the mapping tables
as a Terraform JSON vars file. Terraform auto-loads ``*.auto.tfvars.json``, so
the generated tables become ``var.pci_mappings`` / ``var.usb_mappings``.

PCI map fields: ``id`` (vendor:device), ``node``, ``path`` (BDF),
``subsystem-id``, ``iommugroup`` (PVE uses no dash).
USB map fields: ``id`` (vendor:product), ``node``, optional ``path`` (bus-port;
empty when the mapping matches by vendor:product on any port).
"""

import json
import sys


def parse_map(entries):
    out = {}
    for entry in entries:
        fields = {}
        maps = entry.get("map") or []
        if maps:
            for pair in maps[0].split(","):
                if not pair:
                    continue
                key, _, value = pair.partition("=")
                fields[key.strip()] = value
        out[entry["id"]] = {
            "node": fields.get("node", ""),
            "path": fields.get("path", ""),
            "device": fields.get("id", ""),
            "subsystem_id": fields.get("subsystem-id", ""),
            "iommu_group": fields.get("iommugroup", ""),
        }
    return out


def main():
    dest = sys.argv[1]
    raw = json.load(sys.stdin)
    data = {
        "pci_mappings": parse_map(raw.get("pci", [])),
        "usb_mappings": parse_map(raw.get("usb", [])),
    }
    rendered = json.dumps(data, indent=2, sort_keys=True) + "\n"
    if dest == "-":
        sys.stdout.write(rendered)
        return
    with open(dest, "w", encoding="utf-8") as handle:
        handle.write(rendered)


if __name__ == "__main__":
    main()
