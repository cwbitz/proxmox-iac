# Runbooks

## 0. First-Time Bootstrap (Day 0)

```bash
# 1) Prepare a PVE Cloud-Init template (Debian 12 genericcloud + qemu-guest-agent)
#    https://pve.proxmox.com/wiki/Cloud-Init_Support  (VMID 9000 recommended)

# 2) Prepare keys and credentials
cp terraform/environments/homelab/terraform.tfvars.example \
   terraform/environments/homelab/terraform.tfvars   # fill in real values

# 3) Create a PVE API Token: Datacenter -> Permissions -> API Tokens
#    (privileges: PVEVMAdmin + Datastore.Allocate)

# 4) First bootstrap on a fresh PVE host: connect as root with EITHER the root
#    password or a root SSH key (preflight requires one of the two).
make ans-pve -e ansible_user=root -e ansible_password='<root-password>'
# or: make ans-pve -e ansible_user=root -e ansible_ssh_private_key_file=~/.ssh/id_ed25519

# 5) Subsequent runs use the 'ansible' user (key-only, created in step 4)
make deploy-all     # = tf-apply -> ans-site (PVE, PBS, OpenWrt, VMs)
```

> Root login policy on the target is the OPERATOR's responsibility: the project
> does not preset `PermitRootLogin`. PVE ships `PermitRootLogin yes` (root
> password works); stock Debian/Ubuntu default to `prohibit-password` (root key
> only, Ubuntu also locks root). The bootstrap hardens sshd to
> `PasswordAuthentication no` + `PermitRootLogin prohibit-password` only when
> the effective value already differs.

## Per-Host Configuration

Each managed host keeps its user-facing variables in ONE file:

- `ansible/inventory/host_vars/<host>/main.yml` — the single per-host file the
  operator maintains: `common_admin_user`, `ansible_pubkey_file`,
  `user_pubkey_file`, `common_sshd_harden` (copy the committed `example/`
  template). Reuse the same pubkey values on every host when sharing one key.
- `ansible/inventory/host_vars/<host>/vault_secrets.yml` — encrypted per-host
  secrets (`user_password`, `ansible_password` auto-generated; an operator-set
  `root_password` only when using password-first-login).

**Only unique bare-metal hosts (PVE, PBS) need a `host_vars/<host>/main.yml`.**
Terraform-managed VMs are configured identically via **group vars** on their
role group (`inventory/group_vars/<role>/vars.yml`) — no per-VM `main.yml`.
Every host still gets its auto-generated `host_vars/<host>/vault_secrets.yml`
from `ensure_secrets` (no operator action needed).

Create `host_vars/<host>/main.yml` for a host BEFORE its first bootstrap so the
standard users can be provisioned with the right keys. Values repeat shared
settings per host (there is no per-host merge from group_vars/all for these).

## Add a New VM

1. Register IP / VMID in `docs/ipam.md`
2. Add an entry to the `vms` map in `terraform.tfvars` (`role` selects the
   Ansible role group; there is NO catch-all `[vms]` group)
3. `make tf-apply && make ans-vm`

## Resize an Existing VM (vertical scaling)

Edit `cores` / `memory_mb` / `disk_size_gb`, then preview with `make tf-plan`:
- Memory / CPU changes -> effective after reboot
- Disk growth -> live resize on ZFS, then `growpart + resize2fs` inside the VM
  (qemu-guest-agent keeps the device topology visible)

## Run a Subset of Ansible

One playbook per managed device; device roles internally select slices with
tags (`--tags ...`):

```bash
make ans-pve                 # full PVE host (all slices)
make ans-vm                  # all Linux VMs (vm_baseline = union of VM role groups)
make ans-openwrt             # OpenWrt router
make ans-pbs                 # bare-metal PBS machine
ansible-playbook -i ansible/inventory/hosts.ini \
  ansible/playbooks/vm.yml --limit k8s-w-01
ansible-playbook -i ansible/inventory/hosts.ini \
  ansible/playbooks/pve.yml --tags nut   # just the NUT slice
ansible-playbook -i ansible/inventory/hosts.ini \
  ansible/playbooks/pve.yml --tags repo  # baseline: just the apt repos
```

## Automation Paths

Named end-to-end flows (one Make target each). PVE-host and VM lifecycles are
decoupled: the PVE host phase never deals with VMs, and each VM carries its own
creation → initialization → backup job chain.

**Path A — PVE host day-0** (bare metal, BEFORE creating VMs)
```bash
make pve-day0    # ans-pve: baseline/users, guarded upgrade, NUT, PBS-local
                 #           + PBS storage registration (Ansible, same run)
```
- First run connects as root (`-e ansible_user=root -e ansible_password=...`
  or a root SSH key); subsequent runs use the `ansible` user.

**Path B — VM lifecycle** (per VM, atomic)
```bash
make vm-fleet    # tf-apply (create VMs + register storage + render inventory
                 #          incl. hypervisor/vm_id/backup_* host vars)
                 # ans-vm    (per-VM init + per-VM PVE backup job)
make ans-backup-prune  # optional: reconcile/remove orphaned backup jobs
```
- Per-VM backup is declared in tfvars (`backup = { storage = "pbs-local" }`)
  and created by the vm role — one job per VM, atomically with its init.

**Path C — operational**
```bash
make ans-upgrade   # PVE online dist-upgrade (guarded; forced variant warns)
make ans-pbs       # standalone bare-metal PBS machine
make ans-openwrt   # OpenWrt router
```

**Path D — full converge** (requires PVE already day-0'd)
```bash
make deploy-all    # tf-apply + ans-site
```

## OpenWrt Vault (ansible-vault)

OpenWrt PPPoE credentials live in an ansible-vault-encrypted group_vars file,
safe to commit to git.

- Vault file: `ansible/inventory/group_vars/openwrt/vault.yml` (encrypted, committed)
- Vault password: `~/.config/projects/homelab-iac/vault_pass` (**outside the repo**, chmod 600)
- Decryption is automatic via `ANSIBLE_VAULT_PASSWORD_FILE` (exported by the Makefile)

First-time setup:
```bash
make ans-vault-init   # generates a random 256-bit vault password + encrypted vault
# BACK UP the password:  cat ~/.config/projects/homelab-iac/vault_pass  -> password manager
make ans-vault-edit   # fill in vault_openwrt_pppoe_username / vault_openwrt_pppoe_password
```

Day-to-day:
```bash
make ans-vault-edit    # edit credentials (vi)
make ans-vault-view    # read-only peek
# direct ansible: ansible-playbook --vault-password-file ~/.config/projects/homelab-iac/vault_pass ...
```

Safety notes:
- NEVER commit the password file or plaintext values.
- `vault.yml` is safe to commit: AES-256 + PBKDF2, and with the auto-generated
  256-bit password offline brute force is infeasible.
- Losing the password file loses the vault: keep a backup in a password manager.

## PVE Online Upgrade (minor version, dist-upgrade)

Proxmox minor-version upgrades are performed with `apt dist-upgrade` (never
plain `apt upgrade`), followed by a reboot when a new kernel was installed.
This is part of the pve playbook (upgrade slice):

- Playbook: `ansible/playbooks/pve.yml` (hosts: `pve`)
- Role: `ansible/roles/pve` (upgrade slice, guarded)

Recommended timing — **fresh install, before creating any VM**:

```bash
# 1) right after PVE installation: full pve playbook (bootstrap, then upgrade)
make ans-pve          # baseline -> upgrade -> NUT -> PBS -> backup jobs
```

The upgrade step is gated by a **fresh-install guard** (default on): if the
node has any RUNNING guests it is skipped, so running `make ans-pve` on a node
that already hosts VMs is safe.

On-demand upgrade of existing (production) nodes:

```bash
make ans-upgrade                 # FORCED; prints a risk warning first
# or target a single node to limit blast radius:
ansible-playbook -i ansible/inventory/hosts.ini \
  ansible/playbooks/pve.yml --limit pve-02 -e pve_upgrade_require_fresh_install=false
```

> **Risk**: rebooting a node with running VMs interrupts those VMs. `make
> ans-upgrade` forces the run and only prints a warning — it does not stop
> guests for you. Prefer the fresh-install flow, or `--limit` one node at a
> time on production.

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

## PVE Web/API RBAC (standard users)

The standard PAM users created by the `common` role get PVE Web/API roles
(pve role `baseline` slice, `--tags rbac`):

- **`ansible@pam` -> PVEAdmin**: automation (manage VMs/storage/pools/backups),
  cannot touch user/ACL/realm or host system config.
- **`<common_admin_user>@pam` -> Administrator** (when set): operator
  daily-driver with full access. `pvesh` only registers PVE-side metadata +
  ACL — the Linux users themselves are created by the `common` role.

Re-run `make ans-pve` (or `--tags rbac`) to reconcile; grants are idempotent.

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
(TrueNAS manages all ZFS — the PVE host runs NO ZFS/ZED) and the
**docker-host VM gets the GPU**. Which device goes to which VM is decided at
the VM layer (Terraform/PVE), not by this slice.

## NUT (UPS power) — master only

Playbook: `ansible/playbooks/pve.yml` (hosts: `pve`).
Role: `ansible/roles/pve` (nut slice; `--tags nut` for a solo run).

- The **PVE host is the only NUT master** (netserver) for the single UPS
  (e.g. APC Back-UPS via `usbhid-ups`).
- **Hardware pre-detection**: `nut-scanner` probes the USB bus; if no supported
  UPS is found the UPS configuration is skipped (no failure). The recommended
  driver is adopted automatically unless `nut_master_driver` is set explicitly.
- **Passwords**: `nut_admin_password` and `nut_slave_password` are
  auto-generated (unless present) into the encrypted vaults
  (`all/vault.yml`, `pve/vault.yml`) and **printed at the end of the run**.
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
  TrueNAS SCALE can additionally be automated via its REST API
  (api key + `ansible.builtin.uri`), which is out of scope for this repo.

## PBS (backup) — two deployment modes + PVE-side wiring

PBS is deployed in two modes; both share the `common` role for the
datastore/mount/service logic and the dedicated backup user (single source of
truth). Both modes can run **simultaneously** (different host groups) so
different backup jobs can target different repositories.

**Mode 1 — local on the PVE host** (part of `make ans-pve`)

- Playbook: `ansible/playbooks/pve.yml` (hosts: `pve`).
- Role: `ansible/roles/pve` (pbs slice: `apt install proxmox-backup-server` —
  the PVE apt sources are owned by the same role's baseline slice, which also
  supplies the package from the `pve-no-subscription` repo; datastore logic
  lives in the `common` role).
- The role runs **only** when `pbs_datastore_device` is
  explicitly set (e.g. `UUID=...` of a dedicated disk or PSSD); otherwise it
  skips. Datastore path defaults to `/mnt/pbs_datastore` and is mounted with
  `defaults,noatime,nofail`.
- **Recommended repository**: a dedicated internal disk or an external PSSD,
  **never the system disk** (system-disk failure would destroy the backups).
  Manual one-time prep: attach disk → `lsblk -f` → `mkfs.ext4` → `blkid` for
  the UUID → set `pbs_datastore_device` in `group_vars/pve/vars.yml`.
- Sizing: PBS deduplicates at block level, so the repository needs roughly
  `1.5-2x` the **total used** VM data; run `verify` + `gc` periodically.

**Mode 2 — standalone bare metal PBS machine** (`make ans-pbs`)

- Playbook: `ansible/playbooks/pbs.yml` (hosts: `pbs`).
- Role: `ansible/roles/pbs` (thin wrapper over `common`).
- Target machine: a dedicated bare metal box installed from the **PBS ISO**
  (server pre-installed; no package/repo setup needed here).
- Register the machine in `ansible/inventory/bare_metal.yml` under `[pbs]`
  and configure `group_vars/pbs/vars.yml` (datastore device/path). Same
  the same "device explicitly set" gate and mount options as Mode 1.

**After the PBS side is ready** (`common` creates the datastore and the
dedicated `backup@pbs` user with a `DatastoreBackup` ACL on it):

1. **Register the repository as PVE storage** (Ansible, pve role pbs slice):
   `pve_pbs_storage_entries` in `ansible/inventory/group_vars/pve/vars.yml`
   (one entry per repository: `id`/`server`/`datastore`/`fingerprint`;
   `username` defaults to `backup@pbs`, the password comes from the vault
   `pbs_backup_password`). The `fingerprint` is shown in each PBS dashboard
   (`https://<pbs-host>:8007` → Server Fingerprint). Then `make ans-pve`.
   Multiple entries → multiple PVE storage ids → per-VM jobs can target each.

2. **Per-VM backup jobs** (Ansible, vm role — created per VM during `ans-vm`):
   declare a `backup = { storage = ..., schedule?, keep_daily?, keep_weekly?,
   keep_monthly? }` block on the VM in `terraform/environments/<env>/
   terraform.tfvars` (`vms` map). It is rendered into the inventory as host
   vars, and the vm role delegates one `pvesh create /cluster/backup --vmid
   <id>` job to the PVE host (atomic with the VM's initialization; defaults
   snapshot/zstd, GFS retention `keep_daily=7`, `keep_weekly=4`,
   `keep_monthly=3`). Omit the block → no backup job for that VM.

3. **Prune orphaned jobs** (`make ans-backup-prune`): the pve role's
   `backup` tag reconciles PVE backup jobs against the current VM fleet and
   deletes jobs whose vmid no longer exists (e.g. after `terraform destroy`).

> Both modes together: e.g. `pve_pbs_storage_entries = [pbs-local, pbs-standalone]`
> and VMs with `backup = { storage: pbs-local }` / `backup = { storage: pbs-standalone }`
> gives two independent repositories with different per-VM schedules/retention.

## Debian apt mirror (TUNA / USTC / custom)

Every apt-managed Debian host (PVE, Debian VMs, bare-metal PBS) redirects its
**Debian base** sources (deb.debian.org / security.debian.org, one-line and
deb822) to a CN mirror via the shared `common` role's `apt_mirror` slice,
which runs before any apt operation. Configure in `group_vars/all/vars.yml`:

- `apt_mirror_enabled` — `true` (default) rewrites Debian base sources;
  `false` keeps the OS-provided official repos.
- `apt_mirror_provider` — `tuna` (default, Tsinghua) | `ustc`.
- `apt_mirror_base_url` — optional custom mirror ROOT (must mirror both
  `/debian` and `/debian-security`, e.g. `https://mirrors.aliyun.com`).

Proxmox repositories (enterprise / no-subscription) are **never** redirected —
they are configured by the `pve` role.

## Alternative State Handoff (Dynamic Inventory)

Default: Terraform renders a static inventory via `local_file`
(deterministic, diffable, no extra dependency).

Alternative (community plugin `community.general.proxmox` + constructed groups):
```yaml
# ansible/inventory/pve.yml
plugin: community.general.proxmox
url: https://pve-01.lan:8006
user: terraform@pve
token_id: homelab
token_secret: "{{ lookup('env', 'PROXMOX_VE_API_TOKEN_SECRET') }}"
keyed_groups:
  - key: proxmox_tags_parsed | default([])
    prefix: tag_
```
- Pros: live view of PVE state (IP drift, manual changes); scales to larger fleets
- Cons: depends on API reachability; SSH connection info needs extra mapping;
  limited benefit under a static-IPAM scheme
- Verdict: **static rendering first for homelab scale**; switch above ~100 nodes
  or when manual changes become common

## Troubleshooting

| Symptom | Action |
|---------|--------|
| SSH refused right after VM creation | Check Cloud-Init ran (PVE: Cloud-Init status) and key format |
| Ansible can't find a host | Confirm `tf-apply` regenerated `ansible/inventory/hosts.ini` |
| No qemu-agent data in PVE | Guest agent enabled in VM options (module sets it); service must be started inside the VM |
| Subscription popup reappears | Re-run `make ans-pve` (or `--tags nag`) after a PVE upgrade (replace keeps a backup) |