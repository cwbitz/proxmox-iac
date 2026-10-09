# Design: Terraform env-per-unit layout with Terragrunt

Status: implemented. Supersedes the single-root Terraform topology.

## 1. Problem

The original Terraform side used a **single root module + single state**, with
the per-node topology (provider aliases + one `module` per PVE host) **generated
by the Ansible `pve` role** into the gitignored `terraform/nodes.auto.tf`.

That design served exactly one independent PVE unit. It cannot express **two
independent PVE clusters** at once, because a Terraform root has a single
provider endpoint and provider aliases cannot be built dynamically from a
variable or `for_each`.

## 2. Decision

Adopt an **env-per-unit** layout driven by **Terragrunt**:

- A **unit** (Terragrunt term) = one independent PVE unit (a cluster, or a
  single standalone node) = one Terraform state.
- Shared Terraform code lives in one place and is reused by every unit.
- Terragrunt provides: per-unit backend/state generation, `run --all`
  orchestration, and (in future) dependency ordering between units.

This lets the fleet grow from one node to many independent clusters by adding
**a unit directory + a state**, without restructuring Terraform code.

## 3. Target layout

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
│       └── outputs.tf             # merged vm_summary / backup_jobs
├── modules/
│   └── node/                      # per-node module (VMs + snippets + backups), unchanged
└── envs/
    └── cluster-1/                 # one unit = one independent PVE cluster/node
        ├── terragrunt.hcl         # include root; source = ../../stacks/cluster
        ├── terraform.tfvars       # operator IPAM (vms)             - gitignored
        ├── inventory.auto.tfvars  # GENERATED (endpoint, nodes)     - gitignored
        ├── ansible.auto.tfvars    # GENERATED (api_token)           - gitignored
        ├── passthrough.auto.tfvars.json # GENERATED (PCI/USB)       - gitignored
        └── state/                 # local backend state             - gitignored
```

Rationale for `stacks/cluster` holding the provider: Terragrunt runs the
`source` directory **as the root configuration** of the unit, so a provider
block there is a root provider, not a child-module provider (which Terraform
discourages).

## 4. Generated bridge (Ansible -> Terraform), per unit

The `pve` role groups inventory hosts by their **unit** and writes, once per
unit, into `terraform/envs/<unit>/`:

| File | Contents | Previously |
|---|---|---|
| `inventory.auto.tfvars` | `endpoint`, `nodes` | `terraform/inventory.auto.tfvars` (all hosts, one file) |
| `ansible.auto.tfvars` | `api_token` | `terraform/ansible.auto.tfvars` |
| `passthrough.auto.tfvars.json` | `pci_mappings`, `usb_mappings` | `terraform/passthrough.auto.tfvars.json` |

The unit name is the host/group var `terraform_env` (default
`cluster-1`). `endpoint` replaces the old `cluster_endpoint` / `node_endpoint`
pair: each unit has exactly one endpoint (the cluster leader, or the single
node).

## 5. Multi-host placement within a unit

A unit may span several PVE hosts (a cluster). There is **one `vms` map per
unit**, supplied by `terraform/envs/<unit>/terraform.tfvars`; each VM's
`node_name` selects the host it runs on. The shared stack fans the map out to
one `module "node"` per host:

```hcl
# stacks/cluster/main.tf
module "node" {
  for_each = var.nodes                       # one instance per node
  source   = "./modules/node"
  # only this node's VMs are passed to its module instance
  vms      = { for name, vm in var.vms : name => vm if vm.node_name == each.key }
}
```

So different hosts get **different VMs with different attributes** from the same
file: `terraform/envs/cluster-1/terraform.tfvars` (unit `cluster-1` with nodes
`pve-a1` and `pve-a2`):

```hcl
vms = {
  nas-01 = {
    vm_id     = 201
    node_name = "pve-a1"                 # -> module.node["pve-a1"] only
    image     = "debian-13-generic"
    ip_cidr   = "192.0.2.21/24"
    gateway   = "192.0.2.1"
    cores     = 2
    memory_mb = 2048
  }
  docker-01 = {
    vm_id     = 301
    node_name = "pve-a2"                 # -> module.node["pve-a2"] only
    image     = "debian-13-generic"
    ip_cidr   = "192.0.2.31/24"
    gateway   = "192.0.2.1"
    cores     = 8
    memory_mb = 8192
    tags      = ["docker"]
  }
}
```

Rules and constraints:

- `node_name` is REQUIRED and must be a key of the generated `nodes` map
  (validated in `stacks/cluster/variables.tf`).
- `vm_id` must be unique **within the unit** (PVE reserves VMIDs cluster-wide),
  and `ip_cidr` is the unit's IPAM source of truth.
- Two **independent** clusters are two **units** (two `envs/<unit>/` dirs, two
  states, two `vms` maps). Only hosts that are members of the *same* PVE cluster
  share one unit.
- A single unit's `terraform.tfvars` is auto-loaded (Terragrunt copies the unit
  dir into its cache); there is deliberately **no per-host tfvars file** — the
  `vms` map + `node_name` is the placement mechanism.

## 6. State, backend, migration

- **Backend**: `terraform/root.hcl` generates `backend.tf` per unit. The
  `local` backend path is `<unit>/state/terraform.tfstate` (absolute, so it
  survives the `.terragrunt-cache`). `TF_BACKEND=s3` selects a remote backend
  (key per unit). OpenTofu state encryption (`encryption.auto.tofu`) is copied
  into each unit by the root config.
- **Address change (MIGRATION REQUIRED)**: the module instance moves from the
  generated `module.node_<node>` to `module.node["<node>"]`. On an existing
  state this requires a one-time `terragrunt state mv` per node (see
  docs/runbooks.md -> Terraform layout migration). Without it, `apply` would
  destroy and recreate the VM.
- **Prerequisite**: multi-node units require a real PVE cluster (corosync),
  which is Phase 1 of `docs/design-pve-ha.md` and not yet implemented. A
  single-node unit works today.

## 7. Non-goals

- No provider-per-node aliases: a unit has a single endpoint.
- No Terragrunt dependency graph between units yet (units are independent).
- Cluster formation, shared storage, HA/fencing remain out of scope (see
  `docs/design-pve-ha.md`).
