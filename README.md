<div align="center">

# Proxmox IaC

IaC for a personal homelab: manages the PVE hypervisor host (Ansible) and the VMs on it (Terraform).

Ansible for the host, Terraform for the VMs

[![License](https://img.shields.io/badge/license-MIT-blue.svg?style=flat-square)](LICENSE)

</div>

Other physical devices (OpenWrt, TrueNAS, PBS, ...) are out of scope and live in
their own projects.

## Tooling Split & Boundaries

| Layer | Tool | Responsibility |
|-------|------|----------------|
| PVE host (bare metal) | **Ansible** (role `host`) | users, base, upgrade, NUT, PBS-local + storage |
| VMs | **Terraform** (bpg/proxmox) | VM lifecycle (image import) + cloud-init user-data + per-VM backup jobs |

## Architecture Overview

```
make deploy
  ├── pve               ansible/playbooks/bootstrap.yml + site.yml  (hosts: all_clusters, inventory/hosts.yml)
  │     ├── bootstrap.yml  probe root/iac + users (create iac)
  │     └── site.yml       roles/host: base/sshd/repo/nag/rbac/network + upgrade + nut + pbs
  │           └── PVE RBAC: iac@pve token + <datacenter.permissions.users.admin.userid> (Administrator)
  └── fleet             terragrunt -> terraform/envs/<CLUSTER>   (bpg/proxmox)
        ├── VM resource + user-data snippet   (for_each over the vms map)
        └── proxmox_backup_job  per-VM backup jobs
```

Core design decisions:
- **Two layers**: the PVE host is managed by Ansible; VM hardware, disks,
  cloud-init payload and lifecycle are owned by Terraform, with an **optional**
  Ansible guest layer (`make configure`, dynamic `vms` inventory) for idempotent
  post-boot runtime modules over SSH as `iac`.
- **Terraform is env-per-cluster (Terragrunt)**: each cluster (or single node)
  is one directory under `terraform/envs/<CLUSTER>/` with its own state; shared
  code lives once in `terraform/stacks/cluster/`. Adding a cluster = add its
  inventory cluster group + `group_vars/<group>/main.yml` and copy the cluster
  dir (all under the same cluster name). See
  `docs/design-terraform-env-terragrunt.md`.
- **Raw PVE operator schema**: Ansible host_vars and Terraform variables use
  raw PVE API/config field names and hierarchy (`datacenter.options.*`,
  `datacenter.permissions.users` (`root.enable`, `iac.{userid,enable}`,
  `admin.{userid,enable,acl}`),
  `datacenter.resource_mappings.pci`/`usb` with `id`/`map.id`/`map.path`,
  `datacenter.storage.vm_disks`, `webui.{language,theme}`, OS `users.<id>`,
  `system.sshd.PermitRootLogin` etc., `system.apt.*`, `host_network.interfaces`,
  `nut`, `pbs`, `nixos`; VM `vmid`, `node`, `cores`, `memory`, `scsi0`,
  `net0`..`net3`, `ipconfig0`, `nameserver`, `searchdomain`, `ostype`, `bios`,
  `machine`, `cpu`, `agent`, `onboot`, `startup`, `vga`, `serial0`,
  `tpmstate0`). Guest identities/policy use the shared iac `users` schema
  (`admin.username` / `password` / `ssh.public_key` plus `uid`/`gid`/`groups`/
  `shell`, `root.password`/`ssh.public_key`), with per-VM `sshd`
  (`PermitRootLogin`/`PasswordAuthentication`/`KbdInteractiveAuthentication`)
  under `vm_defaults` / `vms.<name>`. Terraform does not create the `iac`
  account; each iac project provisions its own. Project-only containers, gates
  and derivations (`vm_defaults`,
  `vm_backup_defaults`, `image`/`nixos`, `backup`, `upgrade_*`,
  `node_exporter`, `swap_size_gb`, `extra_runcmd`, `secure_boot`, `passthrough`,
  `hostpci`, guest `modules`) are documented extensions; adapters translate raw
  keys to provider/module arguments.
- **IPAM is the source of truth**: static IPs are declared only in
  `terraform/envs/<CLUSTER>/terraform.tfvars` (`vms` map); the PVE host is
  static in `ansible/inventory/hosts.yml`. No inventory is rendered by
  Terraform.
- **cloud-init user-data snippet**: users/groups/password/ssh-key/sshd-hardening
  are injected at VM creation via per-OS Go templates rendered as strings in
  `terraform/stacks/cluster/modules/node/locals.tf` and uploaded as snippets by
  `cloud_init.tf`; `vm_defaults` carries the shared `users` (`admin` / `root`),
  timezone, NTP and mirror defaults, and each VM sets its own `sshd` and
  overrides only the other defaults it needs under `vms.<name>` (nested maps
  merge field-by-field; each identity uses its own key; root uses
  `users.root.ssh.public_key`; root password login is off unless that VM sets
  `sshd.PermitRootLogin: yes`). Terraform does not create the `iac` account;
  each iac project creates its own.
- **VM base images (Terraform image import)**: Terraform downloads the official
  cloud images and imports them directly as VM disks (`vm_images` catalog in
  `terraform/stacks/cluster/images.tf`) — no PVE template, no clone. The first-boot
  customization (timezone / NTP / mirror / packages / qemu-guest-agent) is
  injected by the per-OS-family cloud-init user-data. The only exception is
  NixOS (disposable builder LXC on the PVE host, `nixos_templates.yml`).
- **Playbooks and roles**: PVE host (`bootstrap.yml`, `site.yml`, role `host`)
  plus the optional guest playbook `vms.yml` (role `vm`) and shared
  `helpers`/`users` roles; slices are selected with tags (`--tags base`,
  `--tags nut`, ...).
- **Secret isolation**: `terraform/envs/<CLUSTER>/terraform.tfvars` is gitignored; the vault password
  and state-encryption passphrase stay outside the repo
  (`~/.config/projects/proxmox-iac/`); the `iac@pve` token bridge is written by
  the host role to the gitignored `terraform/envs/<CLUSTER>/ansible.auto.tfvars`.

## Directory Layout

```
proxmox-iac/
├── terraform/                  # env-per-cluster (Terragrunt); one cluster = one state
│   ├── root.hcl                # Terragrunt root: generate per-cluster backend + encryption
│   ├── stacks/cluster/         # shared stack (run as each cluster's root config)
│   │   ├── versions.tf         # required_version + required_providers
│   │   ├── providers.tf        # bpg/proxmox (ssh user = iac)
│   │   ├── variables.tf        # operator variables
│   │   ├── variables.bootstrap.tf  # generated plumbing inputs (DO NOT SET)
│   │   ├── images.tf           # vm_images catalog
│   │   ├── main.tf             # module "node" for_each over var.nodes
│   │   ├── outputs.tf
│   │   └── modules/node/       # per-node VM/snippet/backup module (+ tests/, README.md)
│   ├── envs/pve_cluster_1/         # ONE cluster: terragrunt.hcl + terraform.tfvars(.example)
│   ├── templates/              # encryption.*.tofu.tpl (OpenTofu key providers)
│   ├── backends/               # S3 backend configs (*.tfbackend.example)
│   └── examples/               # per-OS vms copy-paste examples
├── ansible/
│   ├── inventory/            # hosts.yml (local, from .example) + group_vars/{all,pve_cluster_N} + host_vars/
│   ├── playbooks/             # bootstrap.yml, site.yml, vms.yml, host_keys.yml, nixos_templates.yml, ssh_agent_load.yml, validate_knobs.yml
│   ├── roles/                 # host (PVE host), vm (optional guest modules), users, helpers
│   ├── requirements.yml       # collections
│   └── ansible.cfg
├── docs/                      # runbooks, topic docs (Ansible/Terraform/passthrough), design docs
├── .github/workflows/         # ci.yml (checks) + release-please.yml (releases)
├── .tool-versions              # pinned control-node toolchain (asdf/mise)
├── Makefile                   # unified orchestration
├── AGENTS.md                  # rules for AI agents (conventions, commands, doc index)
├── README.md
```

## Quick Start

```bash
# 0) Control-node toolchain: asdf/mise pin python + ansible-core +
#    terraform/opentofu in .tool-versions. Install them once:
mise install           # or: asdf install

# 1) Inventory + PVE host scaffold in one step: creates the local hosts.yml from
#    the example, the host_vars/<host>/ pair (main.yml + encrypted vault), the
#    cluster policy (group_vars/<CLUSTER>/main.yml) and registers the host in its
#    cluster group.
#    HOST defaults to the single inventory host, else pve-node-1; CLUSTER to
#    pve_cluster_1; an omitted IP writes
#    the CHANGE_ME_HOST_IP placeholder, which the PVE preflight rejects until you
#    set the real address (edit ansible/inventory/hosts.yml or re-run with IP=).
make prep HOST=pve-node-1 IP=192.0.2.11

# 2) Fill in your real values: the SSH identity account names/key paths in
#    host_vars/<host>/main.yml and the fresh-run root password in the vault
#    (HOST selects the host vault; required when several hosts exist):
make edit HOST=pve-node-1

# 3) Operator cluster values (one cluster = one Terraform state).
#    The endpoints/nodes and iac@pve API token are generated by Ansible
#    (inventory.auto.tfvars / ansible.auto.tfvars, gitignored), not set here.
cp terraform/envs/pve_cluster_1/terraform.tfvars.example \
   terraform/envs/pve_cluster_1/terraform.tfvars   # edit cluster/vms/operator values

make install         # install collections + control-node prereqs (sshpass, passlib, Keychain)
make key             # create the OpenTofu state-encryption passphrase (outside the repo)
#    The vault password is created by the first prep/edit and kept in
#    ~/.config/projects/proxmox-iac/ansible_vault_password — back it up.
make agent-setup     # ssh-agent = Keychain 3 (auto-installed); wire it into ~/.bashrc

# 4) PVE day-0 (auto-connects as root on a fresh host, 'iac' otherwise):
#    fill root credentials ONCE:
make edit      # add vault_user_root_pam_password to host_vars/<host>/vault.yml
#    Keychain provides the ssh-agent; load the PVE keys into it:
make ssh-agent-load
make deploy
#    creates the iac@pve API token and persists it to
#    terraform/envs/<CLUSTER>/ansible.auto.tfvars (gitignored, auto-loaded by Terraform)

# 5) VM lifecycle (Terraform): create VMs + backup jobs
make fleet
```

> A localhost probe picks the connection user **per host**, trying `iac`
> password, then the `iac` explicit private-key path (and agent fallback), then
> `root` password, then the root key; a host with no working credential fails
> loudly. `vault_user_root_pam_password` lives in `host_vars/<host>/vault.yml`.
> It
> creates the standard OS users — `iac` (the single automation account:
> key-first, NOPASSWD sudo, used by Ansible AND the provider) and an optional
> `admin` user (`users.admin.username`, password sudo) — and hardens sshd only
> when the effective value differs. PVE GUI/API identities live under
> `datacenter.permissions.users`: fixed `root@pam` explicitly disabled
> (`enable: false`), fixed `iac@pve` token-only, and optional `<admin>@pam`
> created with its configured ACLs as the only PAM GUI login (empty
> `admin.userid` creates no PVE GUI user).
> Both use the fixed UID:GID allocation scheme (defaults admin=5000:5000,
> iac=6000:6000): 5000:5000 is the
> shared data identity (the admin user — the SAME uid:gid on the PVE host and
> inside every VM, so shared data keeps consistent ownership), and 6000..6499 is
> reserved for service/automation accounts (host-only). Per-host user values are
> set in
> `ansible/inventory/host_vars/<host>/main.yml`. `bootstrap.yml` probes the
> working credential; `site.yml` uses the static `iac` account. The control-node
> toolchain (`python` + `ansible-core`) is pinned in `.tool-versions`
> (`mise install` or `asdf install`); `sshpass`, `passlib` and `Keychain` are
> installed by `make install`.

## Makefile Targets

| Command | Purpose |
|---------|---------|
| `make prep` | Scaffold one host: `hosts.yml` entry + `host_vars/<host>/` + the cluster policy |
| `make bootstrap` | Probe iac/root and create/repair the `iac` account (`bootstrap.yml`) |
| `make fleet` | **Path B**: create VMs (Terraform) + per-VM backup jobs |
| `make configure` | Optional guest runtime modules (network, zfs, samba, exporters, houston, gpu, honk, region) over SSH; `HOST=<pve-host>` and/or `VM=<guest>` narrow the selection; dynamic guest inventory from Terraform `vm_inventory` output, module list in `host_vars/<pve-host>/vms/<guest>/main.yml` |
| `make pve` | **Path A** PVE host only: bootstrap + users, base, upgrade, NUT, PBS-local + storage |
| `make plan/fleet/destroy` | Terraform plan / create / destroy for `CLUSTER=<name>` (default `pve_cluster_1`) |
| `make nixos-images` | Build NixOS images for Terraform import (disposable builder LXC) |
| `make upgrade` | PVE online dist-upgrade (forced; reboots interrupt running VMs) |
| `make deploy` | End-to-end: pve + fleet. `HOST=<name>` narrows the Ansible half, e.g. `make deploy HOST=pve-1` |
| `make edit` / `view` | Edit / view one host's vault (`HOST=<name>`); a save is refused when the vault changed during the edit |
| `make rotate [SECRET...] HOST=<name>` | Rotate only keys declared eligible in `rotate_policy.yml` (default: `vault_honk_ui_secret`, `vault_pve_exporter_token_secret`), back up the vault, then apply with `pve` |
| `make set <VAULT>... HOST=<name>` | Replace vault secrets from a hidden prompt, back up and atomically write the vault, then apply with `pve`; keys declared `set: manual` (including persistent state) are refused |

`make lint` (Ansible `--syntax-check` + `ansible-lint`, yamllint, example/knob
audits, host-key/privacy checks, script-mode check, and working-tree `gitleaks`)
is an **internal** target invoked by CI; it is intentionally hidden from
`make help`, but developers can still run it. A separate CI job repeats
`gitleaks` over the full git history.

## CI & Releases

- **CI** (`.github/workflows/ci.yml`): `terraform` fmt/validate, Ansible
  syntax-check + ansible-lint + yamllint, the repository privacy check,
  working-tree and full-history `gitleaks`, the helper unit suite (`make test`),
  the Keychain pin check, and (on Renovate PRs) the per-tool provider-lock
  refresh jobs.
- **Releases** (`.github/workflows/release-please.yml`): release-please opens a
  release PR (version + `CHANGELOG.md`) on `main`; merge it after CI passes to
  tag `vX.Y.Z`. It authenticates with a three-level fallback — GitHub App
  (`RELEASE_PLEASE_APP_ID` + `RELEASE_PLEASE_APP_PRIVATE_KEY`) → PAT
  (`RELEASE_PLEASE_TOKEN`) → `GITHUB_TOKEN`; an App/PAT is needed so the release
  PR actually triggers CI. The current version is `VERSION` (`0.1.0`).

## Growth Path (smooth scaling)

- **More PVE hosts**: add them to `ansible/inventory/hosts.yml` under the
  cluster's child group (a child of `all_clusters`, e.g. `pve_cluster_1`);
  per-host knobs go in `host_vars/<host>/main.yml`, and the cluster policy
  (`terraform_env`, API endpoint, cluster mode) lives in
  `group_vars/pve_cluster_<N>/main.yml`.
- **More VMs**: add an entry to the `vms` map in `terraform/envs/<CLUSTER>/terraform.tfvars` (per-VM `admin_*`
  overrides + optional `backup` block), then `make fleet`.
- **More clusters**: add a sibling cluster group (`pve_cluster_<N>`) to
  `hosts.yml` with its own `group_vars/pve_cluster_<N>/main.yml` (set
  `terraform_env` to a copy of `terraform/envs/pve_cluster_1/`), then
  `make fleet CLUSTER=<new-cluster>`; each cluster has its own
  state/backend. The shared
  code in `terraform/stacks/cluster/` is used by every cluster — no copy.
- **Remote state**: set `STATE_BACKEND=s3` (copy `terraform/backends/s3.tfbackend.example`
  to `terraform/backends/s3.tfbackend` and fill it in);
  `terraform/root.hcl` generates the per-cluster backend.
