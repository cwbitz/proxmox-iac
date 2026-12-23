# Design: Terraform env-per-unit layout with Terragrunt

Status: implemented.

## 1. Why env-per-unit

A Terraform root has a single provider endpoint, and provider aliases cannot be
built dynamically (from a variable or `for_each`). One root can therefore
describe exactly ONE independent PVE unit. The layout below gives every unit its
own root configuration and state, so the fleet can grow to several independent
clusters by adding a unit directory — no Terraform code restructuring.

## 2. Decision

Adopt an **env-per-unit** layout driven by **Terragrunt**:

- A **unit** (Terragrunt term) = one independent PVE unit (a cluster, or a single
  standalone node) = one Terraform state = one inventory cluster group
  (`pve_cluster_<N>`) = one `terraform/envs/<unit>/` directory.
- Shared Terraform code lives once in `terraform/stacks/cluster/` and is reused by
  every unit (Terragrunt runs it AS that unit's root configuration).
- Terragrunt provides per-unit backend/state generation and `run --all`
  orchestration.

## 3. Layout

```
terraform/
├── root.hcl                       # root: generate backend.tf + encryption per unit
├── stacks/
│   └── cluster/                   # shared unit source (runs as each unit's root config)
│       ├── versions.tf            # required_version + required_providers
│       ├── providers.tf           # the proxmox provider (one endpoint per unit)
│       ├── variables.tf           # operator variables
│       ├── variables.bootstrap.tf # generated plumbing inputs (DO NOT SET)
│       ├── images.tf              # VM image catalog (variable default)
│       ├── main.tf                # module "node" for_each over var.nodes
│       ├── outputs.tf             # merged vm_summary / backup_jobs / vm_inventory
│       └── modules/node/          # per-node module (VMs + snippets + backups + tests)
└── envs/
    └── pve_cluster_1/             # one unit = one independent PVE cluster/node
        ├── terragrunt.hcl         # include root; source = ../../stacks/cluster
        ├── terraform.tfvars       # operator IPAM (vms)             - gitignored
        ├── inventory.auto.tfvars  # GENERATED (endpoint, nodes)     - gitignored
        ├── ansible.auto.tfvars    # GENERATED (api_token)           - gitignored
        ├── passthrough.auto.tfvars.json # GENERATED (PCI/USB)       - gitignored
        └── state/                 # local backend state             - gitignored
```

`stacks/cluster` holds the provider block because Terragrunt runs the `source`
directory **as the unit's root configuration**, so it is a root provider, not a
child-module provider (which Terraform discourages).

## 4. Generated bridge (Ansible -> Terraform), per unit

The `pve` role groups inventory hosts by their unit and writes, once per unit,
into `terraform/envs/<unit>/`:

| File | Contents |
|---|---|
| `inventory.auto.tfvars` | `endpoint`, `nodes` |
| `ansible.auto.tfvars` | `api_token` |
| `passthrough.auto.tfvars.json` | `pci_mappings`, `usb_mappings` |

The other direction is the Terraform -> Ansible bridge: each unit's
non-sensitive `vm_inventory` output (per-VM `vmid`, `node`, `ip`, `dhcp`, `tags`)
is read on demand by the Ansible inventory script
`scripts/vm_inventory_dynamic.py`, consumed by `make configure` /
`playbooks/vms.yml` with no generated file on disk. Only non-sensitive fields
cross the boundary; full state is never read. A VM is included only when its
runtime config exists at
`ansible/inventory/host_vars/<pve_host>/vms/<guest>/main.yml`; runtime-managed
VMs must have a static IP (`ipconfig0.ip`). Use `VMS_NODE_HOST_MAP='node=host,...'`
when a PVE node name differs from its Ansible inventory host alias.

The unit name is `terraform_env`, declared in that cluster's
`group_vars/pve_cluster_<N>/main.yml` (shipped example: `pve_cluster_1`) and equal
to the cluster's inventory group name. Each unit has exactly one endpoint: the
cluster leader (cluster mode) or the single node.

## 5. Multi-host placement within a unit

A unit may span several PVE hosts (a cluster). There is **one `vms` map per
unit**, supplied by `terraform/envs/<unit>/terraform.tfvars`; each VM's
`node` selects the host it runs on. The shared stack fans the map out to
one `module "node"` per host:

```hcl
# stacks/cluster/main.tf
module "node" {
  for_each = var.nodes                       # one instance per node
  source   = "./modules/node"
  # only this node's VMs are passed to its module instance
  vms      = { for name, vm in var.vms : name => vm if vm.node == each.key }
}
```

So different hosts get **different VMs with different attributes** from the same
file: `terraform/envs/pve_cluster_1/terraform.tfvars` (unit `pve_cluster_1` with
nodes `pve-a1` and `pve-a2`):

```hcl
vms = {
  nas-01 = {
    vmid      = 201
    node      = "pve-a1"                 # -> module.node["pve-a1"] only
    image     = "debian-13-generic"
    ipconfig0 = { ip = "192.0.2.21/24", gw = "192.0.2.1" }
    cores     = 2
    memory    = 2048
  }
  docker-01 = {
    vmid      = 301
    node      = "pve-a2"                 # -> module.node["pve-a2"] only
    image     = "debian-13-generic"
    ipconfig0 = { ip = "192.0.2.31/24", gw = "192.0.2.1" }
    cores     = 8
    memory    = 8192
    tags      = ["role-docker", "env-prod"]
  }
}
```

Rules and constraints:

- `node` is REQUIRED and must be a key of the generated `nodes` map
  (validated in `stacks/cluster/variables.tf`).
- `vmid` must be unique **within the unit** (PVE reserves VMIDs cluster-wide),
  and `ipconfig0.ip` is the unit's IPAM source of truth.
- Two **independent** clusters are two **units** (two `envs/<unit>/` dirs, two
  states, two `vms` maps). Only hosts that are members of the *same* PVE cluster
  share one unit.
- A single unit's `terraform.tfvars` is auto-loaded (Terragrunt copies the unit
  dir into its cache); there is deliberately **no per-host tfvars file** — the
  `vms` map + `node` is the placement mechanism.

## 6. State & backend

- `terraform/root.hcl` generates `backend.tf` per unit. The `local` backend path
  is `<unit>/state/terraform.tfstate` (absolute, so it survives the
  `.terragrunt-cache`). `STATE_BACKEND=s3` selects a remote backend (key per unit).
  OpenTofu state encryption (`encryption.auto.tofu`) is copied into each unit by
  the root config — see `docs/design-secrets-state.md` for the key providers,
  transitions and rollback.
- Multi-node units work today without corosync (Phase 0 in
  `docs/design-pve-ha.md`) on one unit with independent per-node placement;
  clustering them requires Phase 1 (`cluster_mode_enabled`), not implemented yet.

## 7. Non-goals

- No provider-per-node aliases: a unit has a single endpoint.
- No Terragrunt dependency graph between units (units are independent).
- Cluster formation, shared storage, HA/fencing remain out of scope (see
  `docs/design-pve-ha.md`).
