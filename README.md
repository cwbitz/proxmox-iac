# homelab-iac

An IaC monorepo that manages personal homelab infrastructure (Compute / Network / Storage)
in a unified way.

> Chinese version: [README-zh.md](./README-zh.md)

## Tooling Split & Boundaries

| Layer            | Tool                   | Responsibility (Day 0 → Day 2)                         |
|------------------|------------------------|--------------------------------------------------------|
| Stateful resources | **Terraform** + bpg/proxmox | PVE VM lifecycle: create / resize / static IP / destroy |
| Stateless convergence | **Ansible**          | PVE host baseline, VM baseline, OpenWrt UCI config      |
| App stack        | External project `ansible-docker-stack-deployer` | Docker runtime & apps; this repo only delivers clean nodes |

## Architecture Overview

```
make deploy-all
  ├── tf-apply      terraform/environments/homelab
  │     ├── modules/pve_vm (Cloud-Init clone, ZFS disk, guest-agent)
  │     └── local_file ──► ansible/inventory/hosts.ini   ← state handoff
  └── ans-site
        ├── pve.yml       (hosts: pve)          # full PVE role
        ├── pbs.yml       (hosts: pbs)          # bare-metal PBS machine
        ├── openwrt.yml   (hosts: openwrt)      # router UCI config
        └── vm.yml        (hosts: vm_baseline)  # all Linux VMs
```

Core design decisions:
- **IPAM is the source of truth**: static IPs are declared only in
  `terraform.tfvars`; Terraform injects them via Cloud-Init and renders the Ansible
  inventory from the same data, so the two sides never drift
  (Dynamic Inventory alternative: docs/runbooks.md)
- **Inventory is generated, not maintained**: `hosts.ini` is gitignored and
  rebuilt automatically on every `tf-apply`; VMs land only in their functional
  role groups (no catch-all `[vms]`), and `[vm_baseline:children]` is the union
  of those groups so the `vm` playbook still reaches every VM
- **One playbook per managed device** (managed host = smallest unit):
  `pve.yml / pbs.yml / openwrt.yml / vm.yml`, each idempotent and independently
  runnable; a device's full config runs in its single playbook while the role's
  internal slices are selected with tags (`--tags baseline`, `--tags nut`).
  Execution order is defined only by site.yml
- **Secret isolation**: terraform.tfvars is gitignored; OpenWrt credentials live
  in an ansible-vault-encrypted `vault.yml` (committed safely, AES-256 + PBKDF2);
  the vault password and PVE API token stay outside the repo (env vars / `~/.config/projects/homelab-iac/`)

## Directory Layout

```
homelab-iac/
├── terraform/
│   ├── environments/homelab/   # each environment is its own Terraform root
│   │   ├── main.tf             # module calls + inventory rendering
│   │   ├── inventory.tmpl      # static inventory template
│   │   ├── variables.tf / terraform.tfvars.example
│   │   └── providers.tf        # bpg/proxmox + optional remote state
│   └── modules/pve_vm/         # Cloud-Init VM clone module
├── ansible/
│   ├── inventory/              # hosts.ini (generated) + bare_metal.yml + group_vars/{all,pve,pbs,vm_baseline,openwrt}
│   ├── playbooks/              # pve / pbs / openwrt / vm (one per managed device)
│   ├── roles/                  # pve / pbs / openwrt / vm / common (device-as-role)
│   ├── requirements.yml        # collections
│   └── ansible.cfg
├── docs/                       # topology / ipam / runbooks
├── Makefile                    # unified orchestration
├── README.md / README-zh.md
```

## Quick Start

```bash
# Prerequisite: a Debian 12 genericcloud Cloud-Init template prepared on PVE (VMID 9000)
cp terraform/environments/homelab/terraform.tfvars.example \
   terraform/environments/homelab/terraform.tfvars      # fill in API token / SSH key / IPAM

make ans-deps        # install collections
make ans-vault-init  # one-time: vault password + encrypted OpenWrt vault (back up the password)
make tf-plan         # preview
make deploy-all      # one-shot: create VMs -> generate inventory -> PVE baseline -> VM baseline
```

> Fresh install first? After installing PVE, run `make ans-pve` BEFORE creating
> VMs: it bootstraps repos and runs the guarded upgrade (dist-upgrade + kernel
> reboot). Later production upgrades: `make ans-upgrade` (warns first).
>
> **First bootstrap on a fresh PVE host** connects as `root` with EITHER the root
> password or a root SSH key (preflight requires one). It then creates the
> standard users — `ansible` (key-only, NOPASSWD sudo, always) and an optional
> admin user (`common_admin_user`) — and hardens sshd only when the effective
> value differs. Per-host user values are set in
> `ansible/inventory/host_vars/<host>/main.yml` (see the `example/` template);
> Terraform-managed VMs use group vars on their role group instead (no per-VM
> `main.yml`).

## Makefile Targets

| Command | Purpose |
|---------|---------|
| `make tf-plan/apply/destroy` | Terraform plan / apply / destroy (apply regenerates the inventory) |
| `make ans-lint` | ansible-playbook --syntax-check + ansible-lint |
| `make pve-day0` | **Path A**: PVE host day-0 — baseline (+RBAC), upgrade (guarded, old-kernel cleanup), NUT, PBS-local + storage (Ansible) |
| `make vm-fleet` | **Path B**: create VMs (Terraform) → init each VM + per-VM backup job (Ansible) |
| `make ans-backup-prune` | Reconcile/remove orphaned PVE backup jobs against the VM fleet |
| `make ans-pve` | PVE host (users, baseline, upgrade, NUT, PBS-local + storage) |
| `make ans-upgrade` | PVE online dist-upgrade (forced; reboots interrupt running VMs) |
| `make ans-pbs` | Standalone PBS on a bare metal PBS ISO machine (hosts: [pbs]) |
| `make ans-openwrt` | OpenWrt: interfaces + firewall (UCI) |
| `make ans-vm` | Linux VMs: qemu-guest-agent, node-exporter, per-VM backup job |
| `make deploy-all` | End-to-end Day0→Day2 pipeline (PVE must already be day-0'd) |

## Growth Path (smooth scaling)

- **Physical switches**: add `ansible/roles/switch_config` (e.g. `netbox_*`/`napalm`
  or `raw ssh`), chained after `openwrt-*.yml`; VLAN plan is reserved in docs/topology.md
- **K8s nodes**: set `role = "k8s_worker"` in the `vms` map and the host lands in
  `[k8s_worker]` automatically; then add `roles/k8s_node` (one more device role +
  playbook) or orchestrate externally with Kubespray
- **More environments**: copy `terraform/environments/homelab` → `environments/dev`,
  then `make deploy-all ENV=dev`
- **Remote state**: providers.tf ships commented pg / S3 backends; enable them for shared use