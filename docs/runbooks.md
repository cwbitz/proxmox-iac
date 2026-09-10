# Runbooks

## 0. First-Time Bootstrap (Day 0)

```bash
# 1) Prepare keys and credentials on the control node
#    - ~/.ssh/id_ed25519_ci.pub  (ansible automation user)
#    - ~/.ssh/id_ed25519.pub     (operator admin user, host + VMs)
#    - ~/.ssh/id_ed25519_tf.pub  (terraform provider SSH user)
#    Create the local inventory and per-host vars (hosts.yml + host_vars are
#    gitignored — only the *.example templates are committed):
cp ansible/inventory/hosts.yml.example ansible/inventory/hosts.yml   # set your host/IP
mkdir ansible/inventory/host_vars/pve-node-1
cp ansible/inventory/host_vars/example/main.yml \
   ansible/inventory/host_vars/pve-node-1/main.yml                  # fill vault_* key paths
cp ansible/inventory/host_vars/example/vault.yml.example \
   ansible/inventory/host_vars/pve-node-1/vault.yml
#   encrypt it: make ans-vault-edit FILE=ansible/inventory/host_vars/pve-node-1/vault.yml

# 2) Control-node prerequisites + vault password (once)
make ans-deps         # installs collections AND sshpass (for root-password login)
make ans-vault-init

# 3) First bootstrap on a fresh PVE host: fill root credentials ONCE, then run.
#    The playbook auto-detects a fresh host (localhost probe) and connects as
#    root (password first, then optional key). After hardening, root PASSWORD
#    login stops working — subsequent runs use the 'ansible' user.
make ans-vault-edit                  # add pve_root_password to group_vars/pve/vault.yml
#    optional: pve_root_ssh_key_file in group_vars/pve/vars.yml
make pve-day0

# 4) The run creates the terraform@pve API token and persists it to
#    terraform/ansible.auto.tfvars (gitignored, auto-loaded by Terraform).
#    Optionally export PROXMOX_VE_API_TOKEN to override it.
#    Then Terraform adopts the token: terraform import ...
```

> Root login policy on the target is the OPERATOR's responsibility: the project
> does not preset `PermitRootLogin`. PVE ships `PermitRootLogin yes` (root
> password works); stock Debian/Ubuntu default to `prohibit-password` (root key
> only, Ubuntu also locks root). The bootstrap hardens sshd to
> `PasswordAuthentication no` + `PermitRootLogin prohibit-password` only when
> the effective value already differs (file: `99-security-hardening.conf`).

## Per-Host Configuration

The PVE host keeps its user-facing variables in TWO files:

- `ansible/inventory/host_vars/<host>/main.yml` — the single per-host file the
  operator maintains: non-sensitive settings inline (`pve_admin_groups`, UIDs,
  `pve_sshd_harden_enable`) plus `{{ vault_* }}` references for the sensitive
  ones (`pve_admin_user`, `ansible_ssh_pubkey_file`,
  `admin_ssh_pubkey_file`, `terraform_ssh_pubkey_file`).
- `ansible/inventory/host_vars/<host>/vault.yml` — encrypted per-host
  vault (gitignored, NOT committed) holding the `vault_*` values
  (operator-set) and auto-generated `pve_admin_pass` / `ansible_password`.
  Copy `host_vars/example/vault.yml.example` to create it.

**Only the PVE host needs a `host_vars/<host>/main.yml`.** Terraform-managed
VMs are configured at creation via cloud-init user-data using the shared
`common_*` defaults + per-VM overrides in the `vms` map — no
`host_vars/<vm>/main.yml`.

Create `host_vars/<host>/main.yml` BEFORE the first bootstrap so the standard
users are provisioned with the right keys.

## Add a New VM

1. Pick a free IP / VMID and record it in your own IPAM
2. Add an entry to the `vms` map in `terraform/terraform.tfvars`
   (with `template` = a key of `templates`, plus optional per-VM `admin_*`
   overrides and a `backup` block)
3. `make tf-apply` (runs the template precheck, then creates the VM)

## Resize an Existing VM (vertical scaling)

Edit `cores` / `memory_mb` / `disk_size_gb`, then preview with `make tf-plan`:
- Memory / CPU changes -> effective after reboot
- Disk growth -> live resize on ZFS, then `growpart + resize2fs` inside the VM
  (qemu-guest-agent keeps the device topology visible)

## Run a Subset of Ansible

The single PVE playbook selects slices with tags (`--tags ...`):

```bash
make ans-pve                 # full PVE host (all slices)
make ans-templates           # only cloud-init VM template creation
ansible-playbook -i ansible/inventory/hosts.yml \
  ansible/playbooks/pve.yml --tags nut   # just the NUT slice
ansible-playbook -i ansible/inventory/hosts.yml \
  ansible/playbooks/pve.yml --tags repo  # base: just the apt repos
```

## Automation Paths

Named end-to-end flows (one Make target each). PVE-host and VM lifecycles are
decoupled: `pve-day0` (Ansible, the PVE host) runs before `vm-fleet`
(Terraform, VM creation).

**Path A — PVE host day-0** (bare metal, BEFORE creating VMs)
```bash
make pve-day0    # ans-pve: base/users, guarded upgrade, NUT, PBS-local
                 # + PBS storage registration + cloud-init VM templates
```
- Connection user is auto-selected by a localhost probe: 'ansible' user if
  reachable (password then key), else root on a fresh host
  (`pve_root_password` in the vault / optional `pve_root_ssh_key_file` in
  vars.yml). `-e ansible_user=root ...` remains an override.
- Prints the `terraform@pve` API token secret once and persists it to
  `terraform/ansible.auto.tfvars` (gitignored; Terraform auto-loads it for Path B).

**Path B — VM lifecycle** (Terraform)
```bash
make vm-fleet    # tf-apply: create VMs + per-VM backup jobs + PVE RBAC
```
- Per-VM backup is declared in tfvars (`backup = { storage = "pbs-local" }`)
  and created by Terraform (`proxmox_backup_job`) — one job per VM.
- Users/groups/password/keys/sshd-hardening are injected at creation by the
  cloud-init user-data snippet (see below).

**Path C — operational**
```bash
make ans-upgrade   # PVE online dist-upgrade (guarded; forced variant warns)
make ans-templates # rebuild cloud-init VM templates
```

**Path D — full converge**
```bash
make deploy-all    # pve-day0 (PVE host) + vm-fleet (Terraform VMs)
```

## Cloud-Init VM user-data (users / groups / keys / hardening)

At VM creation, Terraform renders a `#cloud-config` snippet
(`terraform/user-data.yaml.tpl`) uploaded as a PVE snippet and
attached via `user_data_file_id`. It configures:

- `hostname` = VM name (`vms` map key) — set explicitly because custom
  user-data overrides the PVE-injected local-hostname.
- the admin user: username / password / groups / ssh pubkey / sudo.
- sshd hardening only when a public key is present AND
  `sshd_harden_enable` (or the shared `common_sshd_harden_enable`) is true.

Shared defaults (`common_admin_user` / `common_admin_pass` /
`common_admin_groups` / `common_ssh_pubkey_file` /
`common_sshd_harden_enable`) live in tfvars; each VM may override them with
`admin_user` / `admin_pass` / `admin_groups` / `ssh_pubkey_file` /
`sshd_harden_enable`. `common_admin_pass` is REQUIRED (password sudo). Omit a
pubkey → never harden (password-only login, security relies on the VM network
boundary).

## Cloud-Init VM Templates (pve role templates slice)

`make ans-templates` builds cloud-init templates from official images. Configure
`pve_templates` in `ansible/inventory/group_vars/pve/vars.yml`:

```yaml
pve_template_defaults:
  storage: local-lvm
  bridge: vmbr0
  ci_user: admin
pve_templates:
  - name: debian-13-generic   # base image debian/trixie/generic (downloaded once)
    os: debian
    os_version: trixie
    vm_id: 91000
  - name: debian-13-docker    # same base image, extra virt-customize pass
    os: debian
    os_version: trixie
    vm_id: 91001
    customize:
      extra_commands:
        - "run-command systemctl enable --now docker"
```

- Base packages for every image are set in `pve_template_base_packages`
  (group_vars/pve/vars.yml); `extra_commands` entries are raw virt-customize
  command lines (no leading `--`) appended to each template build.
- Base images are deduplicated per `(os, os_version, flavor)` in
  `pve_template_cache_dir`; each template runs its own `virt-customize` pass
  (timezone / NTP / mirror / qemu-guest-agent / packages / cleanup /
  machine-id; Debian-family also disables os-prober + update-grub + deb-src).
- `flavor` defaults to `generic` where a distro ships multiple flavors
  (family-friendly: includes USB kernel modules for passthrough).
- Checksums are verified when published.
- **No users / password / sshd hardening here** — that happens at VM creation
  via the Terraform cloud-init user-data snippet.

### NixOS templates (opt-in, separate path)

NixOS has no official prebuilt cloud-init image and is not virt-customize
friendly, so it uses a **separate** builder: `make ans-nixos-templates`
(`nixos-templates.yml`) compiles each image from a Nix flake on the **control
node** (must have Nix + `nixos-generators`; WSL Ubuntu / native Debian, NOT
macOS), then imports it on the PVE host.

- Configure `pve_nixos_templates` in `group_vars/pve/vars.yml`
  (`name` / `vm_id` / `flake`, e.g. `"/path/to/flake#nixosConfigurations.x"`).
- `format` defaults to `openstack` — the image ships **cloud-init**, so the
  Terraform cloud-init user-data injection (admin user / keys / sshd
  hardening) works unchanged.
- The Nix **binary-cache substituter** on the build machine is set from the
  same `mirror_provider` / `mirror_base_url`
  (`substituters = <mirror>/nix-channels/store https://cache.nixos.org/`).
  This is build-machine config, NOT baked into the image.
- Terraform references the built template exactly like any other
  (`templates` map + `vms.<name>.template`).

## Terraform: choosing a template per VM + precheck

Terraform never builds templates — it clones templates built by `make
ans-templates`. Template references live in `terraform/terraform.tfvars`:

- `templates` map: each key is a **logical template** short name (matches
  `pve_templates[].name`) mapped to the **per-node entries** that exist on each
  PVE node: `[{ node, vm_id, datastore_id, retries }, ...]`. Two nodes can each
  carry their own copy of the same logical template.
- Each VM declares `vms.<name>.template` = one of those logical names
  (**REQUIRED, no default** — Terraform errors if it is missing/unknown).
  The entry whose `node` matches the VM's `node_name` is cloned, so the same
  logical template can be used by VMs living on different nodes.
- On apply, `terraform_data.template_precheck` SSHes to each referenced node
  (host from `proxmox_nodes`, or `proxmox_host` fallback; via the `terraform`
  user) and asserts the node's referenced template `vm_id` exists; if a template
  was not built on that node yet it fails with `run 'make ans-templates' first`
  instead of a confusing clone error.

```hcl
templates = {
  debian-13-generic = [
    { node = "pve-a", vm_id = 91000, datastore_id = "local-lvm" },
    { node = "pve-b", vm_id = 91000, datastore_id = "local-lvm" },
  ]
}
vms = {
  web-01 = { vm_id = 401, node_name = "pve-a", template = "debian-13-generic", ... }
  db-01  = { vm_id = 402, node_name = "pve-b", template = "debian-13-generic", ... }
}
```

## PVE Online Upgrade (minor version, dist-upgrade)

Proxmox minor-version upgrades are performed with `apt dist-upgrade` (never
plain `apt upgrade`), followed by a reboot when a new kernel was installed.
This is part of the pve playbook (upgrade slice):

- Playbook: `ansible/playbooks/pve.yml` (hosts: `pve`)
- Role: `ansible/roles/pve` (upgrade slice, guarded)

Recommended timing — **fresh install, before creating any VM**:

```bash
make pve-day0    # bootstrap -> base -> upgrade -> NUT -> PBS -> templates
```

The upgrade step is gated by a **fresh-install guard** (default on): if the
node has any RUNNING guests it is skipped.

On-demand upgrade of existing (production) nodes:

```bash
make ans-upgrade                 # FORCED; prints a risk warning first
ansible-playbook -i ansible/inventory/hosts.yml \
  ansible/playbooks/pve.yml --limit pve-node-1 -e pve_upgrade_require_fresh_install=false
```

Behavior:
- `apt update && apt dist-upgrade -y` (equivalent: `ansible.builtin.apt upgrade: dist`, non-interactive `force-confold/confdef`)
- Optionally `apt autoremove` orphaned packages
- Detects kernel change by comparing the newest `/boot/vmlinuz-*` image with the
  running kernel (`uname`); reboots automatically when they differ
  (`pve_upgrade_reboot_on_kernel: true`)
- **Old-kernel cleanup** (`pve_upgrade_remove_old_kernels: true`): once the
  newest kernel is booted, Proxmox kernels older than the RUNNING one are
  purged (the running + newest are always kept)
- Prints `pveversion -v` at the end
- Guard variable `pve_upgrade_require_fresh_install` (default `true`) toggles
  the fresh-install check; `make ans-upgrade` sets it to `false`

## PVE Web/API RBAC (split by tool)

- **Terraform** manages `ansible@pam` -> PVEAdmin and
  `<pve_admin_user>@pam` -> Administrator (ACL at `/`) via
  `proxmox_virtual_environment_user` / `proxmox_acl`.
- **Ansible** (pve role `rbac` slice, day-0) creates the **`terraform@pve`
  bootstrap API token** (`pveum`), persisting the secret to the gitignored
  `terraform/ansible.auto.tfvars` (auto-loaded by Terraform) and printing it once.
  Terraform then adopts it via `terraform import`.

## PCIe/GPU passthrough

The pve role has an opt-in **passthrough** slice (`--tags passthrough`,
`pve_pcie_passthrough_enabled` in `group_vars/pve/vars.yml`). BIOS
prerequisites are detected BEFORE any change:

- CPU virtualization (`vmx`/`svm` in `/proc/cpuinfo`)
- IOMMU groups present (`/sys/kernel/iommu_groups`) + `dmesg` shows `DMAR:`
  (Intel VT-d) or `AMD-Vi`

If any prerequisite is missing the slice **prints a warning and skips** the
entire setup (no kernel cmdline / VFIO changes) — enable VT-d/AMD-Vi and
VT-x/AMD-V in the BIOS and reboot first. When prerequisites pass it appends
`<intel|amd>_iommu=on` (+`iommu=pt` with `pve_iommu_passthrough_mode`) to the
GRUB cmdline, loads `vfio_pci`, pins `pve_pci_device_ids` and blacklists
`pve_vfio_blacklist_drivers`. A reboot is required for vfio to take effect.

Targets for this homelab: the **TrueNAS SCALE VM gets an HBA passthrough**
(TrueNAS manages all ZFS — the PVE host runs NO ZFS/ZED by default; the only
opt-in PVE-host ZFS is a `pbs_datastore_fs: zfs` datastore) and the
**docker-host VM gets the GPU**. Which device goes to which VM is decided at
the VM layer (Terraform/PVE), not by this slice.

## NUT (UPS power) — master only

Playbook: `ansible/playbooks/pve.yml` (hosts: `pve`).
Role: `ansible/roles/pve` (nut slice; `--tags nut` for a solo run).

- The **PVE host is the only NUT master** (netserver) for the single UPS
  (e.g. APC Back-UPS via `usbhid-ups`).
- **Hardware pre-detection**: `nut-scanner` probes the USB bus; if no supported
  UPS is found the UPS configuration is skipped (no failure).
- **Passwords**: `nut_admin_password` and `nut_slave_password` are
  auto-generated (unless present) into the encrypted project vault
  (`group_vars/pve/vault.yml`) and **printed at the end of the run**.
- **Slaves are SELF-MANAGED** — this repo does NOT run a `nut_slave` role.
  Every protected machine configures itself and connects to the master:

  | Device | How it consumes the master |
  |--------|----------------------------|
  | Raspberry Pi (RPi OS/Debian) | manual `nut-client` (netclient) or monitoring script |
  | Home Assistant OS | built-in NUT integration (read-only + automations) or a community add-on |
  | TrueNAS Core/SCALE | Services → UPS → Mode: **Slave** (its own UI/API) |

  Connection recipe for all slaves:
  `ups@<pve-ip>` on TCP `3493`, account **`slave`**, password =
  `nut_slave_password` (printed at run end / readable from the vault).

## PBS (backup) — local on the PVE host

Proxmox Backup Server runs **locally on the PVE host** (pve role pbs slice).
Datastore path defaults to `/mnt/pbs_datastore`; the filesystem
`pbs_datastore_fs` (default `ext4`, allowed: `ext4` / `xfs` / `zfs`) selects the
backing model:

- **`ext4` / `xfs`** — block-device filesystem. Set `pbs_datastore_device_uuid`
  (the enable switch); the role mounts the device by UUID via fstab with
  `defaults,noatime,nofail`.
- **`zfs`** — pre-mounted dataset. Leave `pbs_datastore_device_uuid` empty and
  point `pbs_datastore_path` at an already-mounted ZFS dataset (create the
  zpool/dataset yourself); the role skips the fstab mount and asserts the path
  is really a mounted ZFS dataset.

- **Recommended repository**: a dedicated internal disk or an external PSSD,
  **never the system disk** (system-disk failure would destroy the backups).
  Manual one-time prep: attach disk → `lsblk -f` → `mkfs.ext4` (or `mkfs.xfs`
  matching `pbs_datastore_fs`) → `blkid` for
  the UUID → set `pbs_datastore_device_uuid` in `group_vars/pve/vars.yml`.
  For `zfs`: create the pool/dataset first and make sure it is mounted at
  `pbs_datastore_path` instead.
- The dedicated **`backup@pbs`** user (`pve_pbs_user`) gets a `DatastoreBackup`
  ACL (`pve_pbs_role`) on the datastore; its password is auto-generated into
  `group_vars/pve/vault.yml` (`pbs_backup_password`) and printed at run end.

After the PBS side is ready:

1. **Register the repository as PVE storage** (Ansible, pve role pbs slice):
   `pve_pbs_storage_entries` in `ansible/inventory/group_vars/pve/vars.yml`
   (one entry per repository: `id`/`server`/`datastore`/`fingerprint`;
   `username` defaults to `pve_pbs_user` (`backup@pbs`), the password comes
   from the vault `pbs_backup_password`). The `fingerprint` is shown in each
   PBS dashboard (`https://<pbs-host>:8007` → Server Fingerprint) or via
   `proxmox-backup-manager cert info | grep Fingerprint`. Then `make ans-pve`.

2. **Per-VM backup jobs** (Terraform, `proxmox_backup_job`): declare a
   `backup = { storage = ..., schedule?, keep_daily?, keep_weekly?,
   keep_monthly? }` block on the VM in `terraform/terraform.tfvars`
   (`vms` map). Defaults: snapshot/zstd, nightly
   `0 2 * * *`, GFS retention (`keep_daily=7`, `keep_weekly=4`,
   `keep_monthly=3`). Omit the block → no backup job for that VM.

## Package mirror (TUNA / USTC / custom)

The same `mirror_*` settings cover BOTH the PVE host and every VM template:
the PVE host's **Debian base** sources (deb.debian.org / security.debian.org,
one-line and deb822) are redirected by the pve role's `mirror` slice (before
any apt operation), and the same mirror is baked into cloud-init VM templates
during Part B. Configure in `group_vars/pve/vars.yml`:

- `mirror_provider` — `tuna` (Tsinghua) | `ustc`.
- `mirror_base_url` — optional custom mirror ROOT
  (e.g. `https://mirrors.aliyun.com`); each OS's repository is served under its
  sub-path (`/debian`, `/ubuntu`, `/freebsd-pkg`, ...).
- The mirror is **enabled** when `mirror_provider` is a known preset OR
  `mirror_base_url` is set; when both are empty the official repositories are
  kept as-is. `mirror_base_url` takes precedence over `mirror_provider`.

Proxmox repositories (enterprise / no-subscription) are **never** redirected —
they are configured by the `pve` role.

## Vault (ansible-vault)

- Vault password: `~/.config/projects/proxmox-iac/vault_pass` (**outside the
  repo**, chmod 600); decryption is automatic via
  `ANSIBLE_VAULT_PASSWORD_FILE` (exported by the Makefile).
- Vault files are **gitignored (NOT committed)** — secrets stay local-only:
  `group_vars/pve/vault.yml` (project secrets) and per-host
  `host_vars/<host>/vault.yml`. Only the `*.example` templates are committed
  (e.g. `host_vars/example/vault.yml.example`).

```bash
make ans-vault-init   # generate the 256-bit vault password (once)
# BACK UP the password: cat ~/.config/projects/proxmox-iac/vault_pass
make ans-vault-view FILE=ansible/inventory/group_vars/pve/vault.yml
```

Safety notes:
- NEVER commit the password file or plaintext values.
- Vault files are excluded from git; back them up manually (the vault password
  is the only recovery key — AES-256 + PBKDF2, offline brute force is
  infeasible with a strong password).
- Losing the password file loses the vault: keep a backup in a password manager.

## Troubleshooting

| Symptom | Action |
|---------|--------|
| SSH refused right after VM creation | Check Cloud-Init ran (PVE: Cloud-Init status) and key format |
| Ansible can't find a host | The PVE host is in `ansible/inventory/hosts.yml` (`[pve]`); VMs are NOT in the Ansible inventory |
| No qemu-agent data in PVE | Guest agent enabled in VM options (module sets it); service must be started inside the VM |
| Subscription popup reappears | Re-run `make ans-pve` (or `--tags nag`) after a PVE upgrade (replace keeps a backup) |