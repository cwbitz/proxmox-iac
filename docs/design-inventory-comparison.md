# Design: Dynamic Ansible VM inventory — candidates and decision

Status: decided — **dynamic Ansible inventory script**
(`scripts/vm_inventory_dynamic.py`).

## 1. Context

The optional guest layer (`make configure`, `ansible/playbooks/vms.yml`) needs
the runtime-managed VM guests and their connection fields (`ansible_host`,
`pve_host`). The Terraform stack already exposes the non-sensitive
`vm_inventory` output per unit (`vmid`, `node`, `ip`, `dhcp`, `tags`). Four
fully dynamic inventory approaches were implemented on separate branches from
the generated-static baseline and compared on the live control node (unit
`pve_cluster_1`, encrypted OpenTofu local state, existing PVE inventory).

Only address fields may reach Ansible: VMs opted into the guest layer by
`host_vars/<pve_host>/vms/<guest>/main.yml`, static IP required for
runtime-managed guests, PVE host `vault.yml` present, and PVE node names
mapped to Ansible inventory host aliases via `VMS_NODE_HOST_MAP` when they
differ.

## 2. Candidates measured

All timings are wall-clock medians of 3 runs on the same control node with
`/usr/bin/time`; Ansible used `ANSIBLE_CACHE_PLUGIN=memory` to exclude cached
fact noise. Only local inventory generation and `--list-hosts`/inventory-only
plays were run against live data — no SSH configuration or workload play was
executed. The new output-only `vm_inventory` value was persisted to the local
OpenTofu state with an output-only apply (no infrastructure changes; the
pre-change state/vault files were backed up outside the repository first).
Requirement coverage was also checked by each branch's unit suite (78–80 tests,
all passing). The static baseline script (`scripts/gen_vms_inventory.py`) and
`make vms-sync` named in the table were branch-only measurement artifacts and
are not part of the current tree; the shipped implementation is
`scripts/vm_inventory_dynamic.py`.

| Candidate | Mechanism | Data read | Inventory time | `--list-hosts` / build play | Peak RSS | Result |
|---|---|---|---|---|---|---|
| Static baseline (reference) | generated `vms.yml` via `scripts/gen_vms_inventory.py` | `vm_inventory` output | 0.21 s load; 1.02 s direct generation (cold `make vms-sync` 5.8 s incl. Terragrunt init) | 0.27 s | ~56–58 MB | Not fully dynamic; kept as baseline |
| **Dynamic inventory script** | executable `scripts/vm_inventory_dynamic.py` (`--list`/`--host`) | `vm_inventory` output | **1.22 s** | **1.30 s** | ~72 MB | **Selected** |
| Dynamic inventory plugin | custom `ansible/inventory/plugins/inventory/vm_inventory.py` + `vm_inventory.yml` config | `vm_inventory` output | 1.21 s | 1.28 s | ~71–72 MB | Close second; rejected |
| `cloud.terraform.tf_output` + `add_host` | play-level lookup in `playbooks/vms.yml` + filter plugin + `scripts/tf_output_terragrunt.sh` + `cloud.terraform` 5.0.0 | `vm_inventory` output | 1.46–1.49 s | same play builds inventory | ~71 MB | Rejected |
| `cloud.terraform.terraform_state` | official state plugin + rendered config + `scripts/tofu_state_plugin.sh` + `scripts/select_runtime_hosts.py` | full unit state (all resource attributes) | 5.17–6.68 s (raw; selected pipeline ~5.0–5.2 s) | `--list-hosts` 6.63 s | ~78–80 MB | Rejected |

Correctness checks on all candidates selected exactly the expected
runtime-managed guests and address fields; the `HOST=`/PVE-host filter and
invalid/DHCP/unknown-field/empty-result error paths passed their tests.

## 3. Assessment

- **Dynamic script (selected)**: standard Ansible inventory-script protocol, no
  new collection or Ansible plugin API coupling, standalone-debuggable
  (`--list`/`--host`), native non-zero failure (combined with
  `unparsed_is_failed`/`any_unparsed_is_failed` in `ansible.cfg`), supports
  comma-separated multi-unit `VMS_UNIT_DIRS`, and reads only the non-sensitive
  output (its standalone inventory JSON carries only the two connection vars).
  Performance is within ~1% of the custom plugin.
- **Custom inventory plugin**: equally fast, but depends on inventory plugin
  internals (`trusted_by_default`), file-name verification (`*_inventory.yml`),
  an extra YAML config inside `ansible/inventory/`, and `ansible.cfg` plugin
  path; standalone validation of failure modes is harder than an executable
  script.
- **`tf_output` + `add_host`**: requires the external `cloud.terraform`
  collection, a Terragrunt/OpenTofu encryption adapter script, a custom filter
  plugin, and a restructured two-play playbook with play tags and environment
  passed for host filtering. Slower (~20%+) and more moving parts for no
  functional gain.
- **`terraform_state`**: reads full state (including all VM state attributes),
  exposes every attribute as hostvars (137 KB JSON for this fleet), emits
  reserved-variable warnings, requires a generated per-unit config, an
  encryption wrapper, a separate selector script and provider re-init on every
  inventory parse (slow and network/provider-cache dependent). Rejected on
  security, performance and complexity.

## 4. Decision and hardening

Use the dynamic inventory script on every `make configure` run:

- `make configure` passes `VMS_UNIT_DIRS`, `VMS_HOST_VARS_DIR`,
  `VMS_NODE_HOST_MAP` and uses `scripts/vm_inventory_dynamic.py` as the second
  `-i` source after `ansible/inventory/hosts.yml`.
- `ansible.cfg` sets `[inventory] unparsed_is_failed = True` and
  `any_unparsed_is_failed = True`; the script itself exits non-zero (and makes
  generation fail) on empty/invalid output, DHCP runtime VMs, missing
  `vault.yml`, or unknown output fields.
- No `ansible/inventory/vms.yml` is generated or consumed; the guest inventory
  stays address-only and dynamic.
- `make configure` with `HOST=<pve-host>` filters guests by resolved
  `pve_host` in the Makefile, and `VM=<guest>` selects specific guest names
  (comma-separated; combined with `HOST=` it intersects the sets) before
  invoking the playbook.
