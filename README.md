# proxmox-iac

IaC for a personal homelab: manages the **PVE hypervisor host** (Ansible) and the
**VMs on it** (Terraform). Other physical devices (OpenWrt, TrueNAS, PBS, ...)
are out of scope and live in their own projects.

[English](README.md) | [简体中文](README.zh-CN.md)

## Tooling Split & Boundaries

| Layer | Tool | Responsibility |
|-------|------|----------------|
| PVE host (bare metal) | **Ansible** (role `pve`) | users, base, upgrade, NUT, PBS-local + storage |
| VMs | **Terraform** (bpg/proxmox) | VM lifecycle (image import) + cloud-init user-data + per-VM backup jobs |
| App stack | External `ansible-docker-stack-deployer` | Docker runtime & apps; this repo only delivers clean nodes |

## Architecture Overview

```
make deploy
  ├── host-bootstrap    ansible/playbooks/pve.yml        (hosts: pve, inventory/hosts.yml)
  │     └── roles/pve  base/users/sshd/repo/nag/rbac/network + upgrade + nut + pbs
  │           └── PVE RBAC: terraform@pve token + <host_ssh_identities.admin.user>@pam (Administrator)
  └── vm-fleet    terraform/                        (bpg/proxmox)
        ├── VM resource + user-data snippet   (for_each over the vms map)
        └── proxmox_backup_job  per-VM backup jobs
```

Core design decisions:
- **Two layers only**: the PVE host is the only Ansible-managed device; VMs are
  fully owned by Terraform and never Ansible-managed (no `ansible` user on VMs).
- **IPAM is the source of truth**: static IPs are declared only in
  `terraform/tfvars/terraform.tfvars` (`vms` map); the PVE host is
  static in `ansible/inventory/hosts.yml`. No inventory is rendered by
  Terraform.
- **cloud-init user-data snippet**: users/groups/password/ssh-key/sshd-hardening
  are injected at VM creation as a `#cloud-config` object (`yamlencode`) in
  `terraform/modules/node`; top-level `admin_user` / `admin_password` / `root_password`
  shared defaults + the `vm_defaults` object + per-VM overrides in the
  `vms` map (root is key-only; the root key defaults to the admin key).
- **VM base images (Terraform image import)**: Terraform downloads the official
  cloud images and imports them directly as VM disks (`vm_images` catalog in
  `terraform/images.tf`) — no PVE template, no clone. The first-boot
  customization (timezone / NTP / mirror / packages / qemu-guest-agent) is
  injected by the per-OS-family cloud-init user-data. The only exception is
  NixOS (control-node Nix builder).
- **One playbook + one role for PVE**: `pve.yml` (hosts `pve`) + `roles/pve`;
  slices are selected with tags (`--tags base`, `--tags nut`, ...).
- **Secret isolation**: terraform/tfvars/terraform.tfvars is gitignored; the vault password and
  the `terraform@pve` API token stay outside the repo (env vars /
  `~/.config/projects/proxmox-iac/`).

## Directory Layout

```
proxmox-iac/
├── terraform/                  # single flat module (no environments split)
│   ├── main.tf                 # VM resources (for_each over vms) + backup jobs
│   ├── variables.tf            # variable declarations
│   ├── providers.tf            # bpg/proxmox (ssh user = terraform)
│   ├── tfvars/                 # terraform.tfvars(.example) — operator IPAM/secrets
│   ├── templates/              # encryption.*.tofu.tpl (OpenTofu key providers)
│   ├── state/                  # local backend state + backups (gitignored)
│   ├── backends/               # S3 backend configs (*.tfbackend.example)
│   └── modules/node/           # per-node VM/snippet/backup module
├── ansible/
│   ├── inventory/             # hosts.yml (local, from .example) + group_vars/pve + host_vars/
│   ├── playbooks/             # pve.yml (the only playbook)
│   ├── roles/pve/             # device-as-role (the only role; common folded in)
│   ├── requirements.yml       # collections
│   └── ansible.cfg
├── docs/                      # runbooks / design docs
├── .github/workflows/         # ci.yml (checks) + release-please.yml (releases)
├── .tool-versions              # pinned control-node toolchain (asdf/mise)
├── Makefile                   # unified orchestration
├── README.md / README.zh-CN.md
```

## Quick Start

```bash
# 0) Control-node toolchain: asdf/mise pin python + ansible-core +
#    terraform/opentofu in .tool-versions. Install them once:
mise install           # or: asdf install

# 1) Inventory: create the local hosts.yml from the example and set your
#    PVE host name + IP (a matching host_vars/<host>/ dir is required too).
cp ansible/inventory/hosts.yml.example ansible/inventory/hosts.yml

# 2) PVE host: copy host_vars example, fill key paths (rename to your host)
cp ansible/inventory/host_vars/example/main.yml \
   ansible/inventory/host_vars/pve-node-1/main.yml
cp ansible/inventory/host_vars/example/vault.yml.example \
   ansible/inventory/host_vars/pve-node-1/vault.yml
#    encrypt the per-host vault:
#    make vault-edit VAULT_FILE=ansible/inventory/host_vars/pve-node-1/vault.yml

# 3) Credentials
cp terraform/tfvars/terraform.tfvars.example \
   terraform/tfvars/terraform.tfvars   # fill token / keys / addresses

make install         # install collections + control-node prereqs (sshpass, passlib, Keychain)
make vault-init      # one-time: vault password (back it up)
make agent-setup     # ssh-agent = Keychain 3 (auto-installed); wire it into ~/.bashrc

# 4) PVE day-0 (auto-connects as root on a fresh host, 'ansible' otherwise):
#    fill root credentials ONCE:
make vault-edit      # add vault_host_root_password to group_vars/pve/vault.yml
#    Keychain provides the ssh-agent; load the PVE keys into it:
make ssh-agent-load
make host-bootstrap
#    creates the terraform@pve API token and persists it to
#    terraform/ansible.auto.tfvars (gitignored, auto-loaded by Terraform)

# 5) VM lifecycle (Terraform): create VMs + backup jobs
make vm-fleet
```

> A localhost probe picks the connection user **per host**, trying `root` first
> (password, then the root key via the Keychain ssh-agent) and then the `ansible`
> automation user (password then agent key); a host with no working credential
> fails loudly. `vault_host_root_password` lives in `group_vars/pve/vault.yml`; KEY
> auth (root and ansible) uses the Keychain ssh-agent. It
> creates the standard users — `ansible` (key-first, NOPASSWD sudo), `terraform`
> (key-only, NOPASSWD sudo, for the provider), and an optional `admin` user
> (`host_admin_enabled` + the admin identity's `user`, password sudo) — and hardens sshd
> only when the effective value differs.
> All three use the fixed UID:GID allocation scheme (defaults
> admin=5000:5000, ansible=6000:6000, terraform=6001:6001): 5000:5000 is the
> shared data identity (the admin user — the SAME uid:gid on the PVE host and
> inside every VM, so shared data keeps consistent ownership), and 6000..6499 is
> reserved for service/automation accounts (host-only). Per-host user values are
> set in
> `ansible/inventory/host_vars/<host>/main.yml`. `-e ansible_user=root
> -e ansible_password=...` remains a supported alternative. The control-node
> toolchain (`python` + `ansible-core`) is pinned in `.tool-versions`
> (`mise install` or `asdf install`); `sshpass`, `passlib` and `Keychain` are
> installed by `make install`.

## Makefile Targets

| Command | Purpose |
|---------|---------|
| `make plan/apply/destroy` | Terraform plan / apply / destroy (no inventory render) |
| `make host-bootstrap` | **Path A**: PVE host bootstrap — base, upgrade, NUT, PBS-local + storage |
| `make vm-fleet` | **Path B**: create VMs (Terraform) + per-VM backup jobs; alias of `apply` |
| `make pve` | PVE host (users, base, upgrade, NUT, PBS-local + storage) |
| `make nixos-images` | Build NixOS images for Terraform import (control-node Nix builder) |
| `make upgrade` | PVE online dist-upgrade (forced; reboots interrupt running VMs) |
| `make deploy` | End-to-end: host-bootstrap + apply |

`make lint` (Ansible `--syntax-check` + `ansible-lint`) is an **internal** target
invoked by CI; it is intentionally hidden from `make help`, but developers can
still run it.

## CI & Releases

- **CI** (`.github/workflows/ci.yml`): `terraform` fmt/validate, Ansible
  syntax-check + ansible-lint + yamllint, `gitleaks`, the Keychain pin check,
  and (on Renovate PRs) the per-tool provider-lock refresh jobs.
- **Releases** (`.github/workflows/release-please.yml`): release-please opens a
  release PR (version + `CHANGELOG.md`) on `main`; merge it after CI passes to
  tag `vX.Y.Z`. It authenticates with a three-level fallback — GitHub App
  (`RELEASE_PLEASE_APP_ID` + `RELEASE_PLEASE_APP_PRIVATE_KEY`) → PAT
  (`RELEASE_PLEASE_TOKEN`) → `GITHUB_TOKEN`; an App/PAT is needed so the release
  PR actually triggers CI. The current version is `VERSION` (`0.1.0`).

## Growth Path (smooth scaling)

- **More PVE hosts**: add them to `ansible/inventory/hosts.yml` `[pve]`
  (`group_vars/pve` is shared across hosts).
- **More VMs**: add an entry to the `vms` map in `terraform/tfvars/terraform.tfvars` (per-VM `admin_*`
  overrides + optional `backup` block), then `make apply`.
- **More environments**: for a separate state/backend, copy `terraform/` to a
  new directory (e.g. `terraform-dev/`) and run the Makefile targets with
  `TF_DIR=terraform-dev`; the code has no environment coupling.
- **Remote state**: providers.tf ships commented pg / S3 backends; enable them for shared use.