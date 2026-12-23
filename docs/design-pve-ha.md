# Design: PVE HA (multi-host failure self-healing)

> **STATUS: DESIGN ONLY — NOT IMPLEMENTED.**
> This document is the decided roadmap for real HA across multiple PVE hosts.
> Nothing here is implemented yet; the reserved slice names `cluster` / `ceph` /
> `ha` / `watchdog` exist only in this design document (not wired in the host
> role). The AGENTS.md "Roadmap / Future Work" section carries the short version.

## 1. Goals / Non-Goals

**Goals**

- Real failure **self-healing**: if a PVE host dies (or is fenced), its HA VMs
  restart on a surviving host with no operator action.
- A clean, gated, idempotent path from the current single-node setup to that
  state, following the repo conventions (one playbook per concern, tag slices,
  default-off gates, everything English).

**Non-Goals**

- Deploying or operating Kubernetes. K8s is out of scope for this repo; this
  design only concerns the PVE layer (VMs + shared storage).
- A "one-command chain". PVE clustering is an ordered, partially destructive,
  day-0 operation that must be run deliberately, not part of `deploy`.
- Ceph on the current hardware today. Phase 3 is design work that must be
  reconciled with the storage conventions before any code exists.

## 2. Problem statement

Today the repo manages exactly one PVE host (`pve-node-1`). That gives:

- **No host-failure tolerance**: a dead PVE host takes all its VMs down.
- **No live migration**: every VM's disk lives on the node's own `local-lvm`;
  a second host has nothing to start the VM from even if it could.
- **No HA quorum concept**: single node always has quorum by construction.

Introducing HA changes three things at once:

1. **Cluster membership** (corosync/`pvecm`) — makes the hosts one PVE.
2. **Quorum** — ≥ 3 votes, otherwise split-brain (a 2-node cluster is NOT HA).
3. **Shared storage** — VMs must be able to start/run on any surviving node.

These are independent axes and are deliberately phased (below).

## 3. Current state: what already exists vs. what is missing

### Already multi-node-ready (works today)

- **Inventory**: `ansible/inventory/hosts.yml` nests hosts under an
  `all_clusters` parent and a cluster group such as `pve_cluster_1`; adding
  `pve-node-2` to that cluster group is an append. The Ansible role already runs
  per-host; per-host values are already factored into
  `host_vars/<host>/main.yml` + the per-host encrypted `vault.yml`
  (`iac`/`admin` users, the fixed 5000:5000 / 6000:6000 UID:GID scheme,
  sshd hardening toggle).
- **Terraform per-node placement**: the pve role generates `nodes` (per-node
  `host` / `storage`) + the unit `endpoint` into
  `terraform/envs/<unit>/inventory.auto.tfvars`; each VM picks
  its node via the REQUIRED `node` and imports the image selected by
  `image` (catalog in `terraform/stacks/cluster/images.tf`). The shared stack
  `terraform/stacks/cluster/main.tf` instantiates one `module "node"` per node
  (`for_each` over `var.nodes`). `nodes.<node>.host`
  drives the image download/prepare + precheck per node
  (`terraform/stacks/cluster/modules/node`).
- **Images per node**: each node downloads/caches the base images it needs
  itself (no shared PVE template), prepared on the host when the image is an
  archive.
- **Reserved slice names**: `cluster` / `ceph` / `ha` / `watchdog` are reserved
  in this design only; the host role has no such slices wired yet.

### Missing / single-node assumptions to remove

- **Ordered cross-host orchestration**: forming a cluster is an ordered
  multi-host operation (`pvecm create` on one leader, then `pvecm add` on the
  rest). The role dispatches per-host independently; this needs a dedicated
  orchestration play, not a per-host slice.
- **Quorum/3rd vote**: with exactly two hosts there is no safe HA. See §5.
- **Shared storage**: VMs currently live on per-node `local-lvm`.
- **Fencing**: HA needs a watchdog/`ha-manager` fencing path so a wedged node
  does not keep running split-brain VMs.
- **Local-only services**: PBS (local datastore `pbs_datastore.device_id`) and the
  NUT master are node-local today; a multi-node fleet needs a stated policy for
  "which node owns them" (out of scope to solve now — see §8).
- **Cluster-wide side effects**: PVE users/tokens/ACLs and storage configs are
  cluster-wide once joined; the `iac@pve` bootstrap token created on the
  leader (day-0, `rbac` slice) is usable cluster-wide after join.

## 4. Phased plan

### Phase 0 — multi-node WITHOUT a cluster (usable today)

Add a second PVE host purely for **capacity + per-VM placement**. No corosync,
no live migration, no self-heal.

- Add the host under the cluster group (for example `pve_cluster_1`) in
  `ansible/inventory/hosts.yml`.
- Copy `host_vars/example/` -> `host_vars/pve-node-2/` (`main.yml` + encrypted
  `vault.yml`), assign its UIDs/keys/IP.
- Images are downloaded/cached and imported by Terraform per node (no shared
  PVE templates); archives are prepared on the target host.
- Place VMs on either node via the REQUIRED `node` in
  `terraform/envs/<unit>/terraform.tfvars`; the per-node storage / SSH hosts are
  generated automatically by the pve role into the unit's `inventory.auto.tfvars`
  (`nodes` + `endpoint`).
- Run `make pve` / `make deploy` as usual; the auto-connect probe picks
  the right user per host.

Expected result: two independent PVE hosts, each with its own fleet slice, one
Terraform state, per-node image imports (no template clones). VM count and
placement flexibility double; nothing is HA yet.

### Phase 1 — `cluster` slice (corosync / `pvecm`)

Turn the hosts into one PVE cluster. **Gated default-off**
(`cluster_mode_enabled: false` in the cluster's `group_vars/pve_cluster_<N>/main.yml`).

- New orchestration play `ansible/playbooks/pve-cluster.yml` (the single entry,
  analogous to `site.yml`), NOT a per-host slice: cluster formation is an
  ordered, one-shot, multi-host operation.
  - Play 1 (localhost): reuse the connection probe style from `bootstrap.yml` to pick
    the connection user per host.
  - Play 2 (leader, `run_once`): `pvecm create <name>` when not yet in a
    cluster. Leader = first host in the sorted cluster group, or an explicit
    `cluster_mode_leader` in that group's policy file.
  - Play 3 (the rest): `pvecm add <leader-ip>` when not yet in a cluster.
  - Every step idempotent via `pvecm status` (already a cluster -> skip).
- Cluster vars: `cluster_mode_enabled`, optional `cluster_mode_leader` (and a
  future `cluster_name`); per-host ring address if the management iface is not
  the default (`cluster_link_addr`, unicast on the management network).
- Prerequisites (asserted, not silently fixed): `/etc/hosts` name interop
  between nodes, consistent NTP, no local storage/VMID conflicts on the joiner.
- **Timing: during day-0, BEFORE creating VMs.** Joining nodes must be clean —
  a node that already owns VMs/storage from a standalone life risks ID conflicts
  when its `pmxcfs` joins the cluster. Keep in line with the existing
  "upgrade/templates before VMs" ordering.

After join: one API endpoint, cluster-wide PVE users/token/ACL/storage, VMs
still pinned by `node` (no automatic failover yet).

### Phase 2 — `ha` + `watchdog` slices

- **`ha` slice** (Ansible) + Terraform HA resources: create HA groups and add
  VMs to them. Terraform side uses
  `proxmox_virtual_environment_haresource` (the bpg provider resource the
  Mafyuh/iac repo leaves as a commented example in its `blocky.tf`); groups may
  need `pvesh`/API if no native resource exists.
- **`watchdog` slice**: fencing — `ha-manager` needs a hardware/IPMI watchdog so
  a dead-but-not-yet-absent node is fenced rather than split-brain. Reserved,
  not designed in detail here.
- VM `startup` / `onboot` semantics change meaning under HA; review the
  per-VM `startup` convention already used in `terraform/envs/<unit>/terraform.tfvars`.
- Still requires shared storage (Phase 3) to be meaningful; HA groups over
  node-local disks give "restart on the same host after fence", not failover.

### Phase 3 — `ceph` slice (shared storage, accepted major change)

- Ceph on the PVE hosts themselves (or on dedicated hosts) provides a shared
  datastore so any cluster node can start any VM; enables live migration +
  real self-heal.
- **Deliberate conflict with the current storage convention** ("PVE host runs
  NO ZFS; the storage VM `storage-1` owns all ZFS via HBA passthrough"):
  introducing Ceph means PVE hosts take back a storage role. Decide the boundary
  in this design before any implementation:
  - Option A: Ceph OSDs on the PVE hosts on disks NOT passed through to the
    storage VM `storage-1` (PVE keeps some internal disks for Ceph; the
    storage VM keeps ZFS for media/backup).
  - Option B: Ceph on separate small hosts (mirrors the "PBS mini-PC" idea) —
    keeps the PVE hosts disk-less, at extra hardware cost.
- Ceph itself prefers ≥ 3 monitors and ≥ 3 OSD hosts; see the quorum note §5.

## 5. Quorum constraint (decide before Phase 1)

A corosync cluster needs a majority to act. With 2 nodes, losing one leaves 1/2
— no quorum, no failover (and a network partition is a split-brain hazard).

Options:

| Topology | HA viable? | Cost / notes |
|---|---|---|
| 2 PVE + no 3rd vote | NO (2-node cluster is not HA) | only management/migration convenience |
| 2 PVE + `corosync-qdevice` | Marginal (fencing + one OSD-host failure caveats) | qnetd runs on a 3rd small device — that device is currently out of this repo's scope (needs its own maintenance project) |
| 3 PVE nodes | YES (clean) | matches Ceph's ≥3 monitors/OSDs; recommended end-state |

Recommendation: design for **3 PVE nodes**; treat "2 nodes + qdevice" as a
documented fallback only.

## 6. Interaction with existing repo conventions

- **One playbook per concern**: cluster formation gets its own
  `pve-cluster.yml`; the per-host `site.yml` role stays unchanged except the
  future reserved slice names being filled in later. Do NOT fold cross-host ordering into
  the per-host role.
- **Gates default-off**: `cluster_mode_enabled`, and later HA/ceph toggles,
  mirror the existing `pbs_datastore.device_id` pattern (skip unless set).
- **Day-0 before VMs**: cluster + upgrade + templates all precede
  `create`; keep the runbook ordering.
- **Terraform is cluster-wide post-join**: one API token (created by the
  `rbac` slice) covers all nodes; VM `node` still controls
  placement. In the env-per-unit model a clustered unit is simply one unit whose
  `nodes` map holds all member hosts and whose single `endpoint` is the cluster
  leader (one unit = one endpoint; no per-node provider aliases). PVE RBAC is
  Ansible-owned, so the per-node modules stay
  interchangeable (no cluster singleton).
- **Reserved slices stay inert**: nothing in §4 is implemented by this doc.

## 7. Risks / rollback

- **Cluster join is one-way-ish**: unjoining (`pvecm delnode`) and re-creating
  a standalone node is painful and can lose `pmxcfs` state. Mitigation: only
  join clean day-0 nodes; snapshot/note configs first; document the unjoin
  procedure when Phase 1 is implemented.
- **Watchdog/fencing misconfiguration** can fence healthy nodes or fail to
  fence dead ones. Gate Phase 2 behind explicit tests.
- **Ceph** adds real operational load (mon quorum, OSD health, network). This
  is accepted as a major change but must stay optional/opt-in.
- **Split-brain on 2 nodes**: mitigated by refusing 2-node HA without qdevice
  (§5).
- Rollback to single-node remains possible at any phase boundary (before the
  next phase's destructive step).

## 8. Out of scope (this doc does not decide)

- Which single node owns the local PBS datastore / NUT master once the fleet
  has multiple hosts, and whether PBS/NUT should move to a VM or shared device.
- Ceph OSD disk sourcing / sizing (hardware-dependent, Phase 3).
- Watchdog hardware (IPMI vs NMI) details (Phase 2).
- Any Kubernetes concerns.
