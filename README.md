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
  ├── ans-bootstrap ansible/playbooks/pve-bootstrap.yml  (hosts: pve)
  └── ans-baseline  ansible/playbooks/pve-vm-baseline.yml (hosts: vm_baseline)
```

Core design decisions:
- **IPAM is the source of truth**: static IPs are declared only in
  `terraform.tfvars`; Terraform injects them via Cloud-Init and renders the Ansible
  inventory from the same data, so the two sides never drift
  (Dynamic Inventory alternative: docs/runbooks.md)
- **Inventory is generated, not maintained**: `hosts.ini` is gitignored and
  rebuilt automatically on every `tf-apply`
- **Phased playbooks**: `pve-bootstrap → pve-upgrade → pve-nut-master →
  pve-pbs → pbs-standalone → pve-backup → openwrt-network → pve-vm-baseline`,
  each idempotent and independently runnable (execution order is defined only
  by site.yml)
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
│   ├── inventory/              # hosts.ini (generated) + bare_metal.yml + group_vars/{all,pve,pbs,vms,openwrt}
│   ├── playbooks/              # pve-bootstrap / pve-upgrade / pve-nut-master / pve-pbs / pbs-standalone / pve-backup / openwrt-network / pve-vm-baseline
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

> Fresh install first? After installing PVE, run `make ans-site` BEFORE creating
> VMs: it bootstraps repos and runs the guarded `01-pve-upgrade` (dist-upgrade +
> kernel reboot). Later production upgrades: `make ans-upgrade` (warns first).

## Makefile Targets

| Command | Purpose |
|---------|---------|
| `make tf-plan/apply/destroy` | Terraform plan / apply / destroy (apply regenerates the inventory) |
| `make ans-lint` | ansible-playbook --syntax-check + ansible-lint |
| `make ans-bootstrap` | PVE hosts: no-subscription repo, nag removal, node-exporter |
| `make ans-upgrade` | PVE online dist-upgrade (forced; reboots interrupt running VMs) |
| `make ans-nut-master` | PVE NUT master (UPS netserver; auto-generates NUT passwords) |
| `make ans-pbs` | PVE Proxmox Backup Server (local; skipped unless pbs_datastore_device set) |
| `make ans-pbs-standalone` | Standalone PBS on a bare metal PBS ISO machine (hosts: [pbs]) |
| `make ans-backup` | PVE backup jobs (PBS schedules; all VMs, nightly, GFS retention) |
| `make ans-network` | OpenWrt: UCI batch interfaces + firewall (future) |
| `make ans-baseline` | VMs: qemu-guest-agent, node-exporter, system baseline |
| `make deploy-all` | End-to-end Day0→Day2 pipeline |

## Growth Path (smooth scaling)

- **Physical switches**: add `ansible/roles/switch_config` (e.g. `netbox_*`/`napalm`
  or `raw ssh`), chained after `openwrt-*.yml`; VLAN plan is reserved in docs/topology.md
- **K8s nodes**: set `role = "k8s_worker"` in the `vms` map and the host lands in
  `[k8s_worker]` automatically; then add `pve-k8s-bootstrap.yml` + `roles/k8s_node`,
  or orchestrate externally with Kubespray
- **More environments**: copy `terraform/environments/homelab` → `environments/dev`,
  then `make deploy-all ENV=dev`
- **Remote state**: providers.tf ships commented pg / S3 backends; enable them for shared use