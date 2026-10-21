#!/usr/bin/env python3
"""Audit a Proxmox Terraform unit's tfvars.example against its variables.

The `ansible/` side has `scripts/audit_example_knobs.py` for its host_vars
template; the `terraform/` side is the operator's other surface. Every variable a
stack declares is an operator input unless it is auto-generated (the bootstrap
`*.auto.tfvars`) or an internal catalog, so this audit (run by `make lint` / CI)
keeps `terraform/envs/<env>/terraform.tfvars.example` complete:

* **Coverage** — every operator variable declared in
  `terraform/stacks/cluster/*.tf` must be documented in the env's tfvars.example,
  either as a top-level assignment or as a commented `# name = ...` entry.
* **Required knobs** — a variable with NO `default` must be an ACTIVE assignment
  (the example must actually show a value).

Standard library only (like the other scripts/), so a plain `python3` can run it.

Usage: audit_tfvars.py [repo root]      # exit 1 with a report on failure
"""
from __future__ import annotations

import glob
import os
import re
import sys

VARIABLE_GLOBS = ["terraform/stacks/cluster/*.tf"]
TFVARS_GLOBS = ["terraform/envs/*/terraform.tfvars.example"]

AUTO_GENERATED = {"api_token", "endpoint", "nodes", "pci_mappings", "usb_mappings"}
INTERNAL = {"vm_images"}

VAR_RE = re.compile(r'^variable\s+"([A-Za-z0-9_]+)"\s*\{')
DEFAULT_RE = re.compile(r"^\s{2}default\s*=")
ASSIGN_RE = re.compile(r"^([A-Za-z0-9_]+)\s*=")
COMMENT_ASSIGN_RE = re.compile(r"^#\s*([A-Za-z0-9_]+)\s*=")


def read(path: str) -> str:
    try:
        return open(path, encoding="utf-8").read()
    except OSError:
        return ""


def declared_variables(root: str) -> dict[str, bool]:
    """Return {name: has_default} for every top-level variable block."""
    found: dict[str, bool] = {}
    for pattern in VARIABLE_GLOBS:
        for path in sorted(glob.glob(os.path.join(root, pattern))):
            name: str | None = None
            has_default = False
            for line in read(path).splitlines():
                if name is None:
                    if (m := VAR_RE.match(line)):
                        name, has_default = m.group(1), False
                elif line.startswith("}"):
                    found[name] = has_default
                    name = None
                elif DEFAULT_RE.match(line):
                    has_default = True
    return found


def main(argv: list[str]) -> int:
    root = argv[1] if len(argv) > 1 else os.getcwd()
    variables = declared_variables(root)
    if not variables:
        print("ERROR: no top-level variables found under terraform/stacks/cluster/*.tf",
              file=sys.stderr)
        return 1
    tfvars = sorted(glob.glob(os.path.join(root, TFVARS_GLOBS[0])))
    if not tfvars:
        print(f"ERROR: no {TFVARS_GLOBS[0]} found", file=sys.stderr)
        return 1

    operators = {n: d for n, d in variables.items()
                 if n not in AUTO_GENERATED and n not in INTERNAL}

    problems: list[str] = []
    for path in tfvars:
        text = read(path)
        active = {m.group(1) for line in text.splitlines() if (m := ASSIGN_RE.match(line))}
        documented = active | {m.group(1) for line in text.splitlines()
                               if (m := COMMENT_ASSIGN_RE.match(line))}
        for name, has_default in sorted(operators.items()):
            if name not in documented:
                problems.append(
                    f"{name}: variable declared in terraform/stacks/cluster is not "
                    f"documented in {os.path.relpath(path, root)}"
                )
            elif not has_default and name not in active:
                problems.append(
                    f"{name}: [REQUIRED] variable must be an ACTIVE assignment in "
                    f"{os.path.relpath(path, root)}"
                )

    if problems:
        print(f"audit_tfvars: {len(problems)} problem(s):")
        for problem in problems:
            print(f"  - {problem}")
        return 1
    print(f"audit_tfvars: OK ({len(operators)} operator variables, "
          f"{len(tfvars)} tfvars.example checked)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
