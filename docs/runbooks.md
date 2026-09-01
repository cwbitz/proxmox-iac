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

# 4) One-shot delivery
make deploy-all     # = tf-apply -> ans-bootstrap -> ans-baseline
```

## Add a New VM

1. Register IP / VMID in `docs/ipam.md`
2. Add an entry to the `vms` map in `terraform.tfvars` (role selects the Ansible group)
3. `make tf-apply && make ans-baseline`

## Resize an Existing VM (vertical scaling)

Edit `cores` / `memory_mb` / `disk_size_gb`, then preview with `make tf-plan`:
- Memory / CPU changes -> effective after reboot
- Disk growth -> live resize on ZFS, then `growpart + resize2fs` inside the VM
  (qemu-guest-agent keeps the device topology visible)

## Run a Subset of Ansible

```bash
make ans-baseline                              # full baseline
ansible-playbook -i ansible/inventory/hosts.ini \
  ansible/playbooks/03-vm-baseline.yml --limit k8s-w-01 -t baseline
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
This repo provides a dedicated playbook for it:

- Playbook: `ansible/playbooks/01-pve-upgrade.yml` (hosts: `pve`)
- Role: `ansible/roles/pve_upgrade`

Recommended timing — **fresh install, before creating any VM**:

```bash
# 1) right after PVE installation: bootstrap repos, then upgrade everything
make ans-site          # 00 bootstrap -> 01 upgrade (guarded) -> 02 network -> 03 baseline
```

The upgrade step is gated by a **fresh-install guard** (default on in
`site.yml`): if the node has any RUNNING guests it is skipped, so running
`ans-site` on a node that already hosts VMs is safe.

On-demand upgrade of existing (production) nodes:

```bash
make ans-upgrade                 # FORCED; prints a risk warning first
# or target a single node to limit blast radius:
ansible-playbook -i ansible/inventory/hosts.ini \
  ansible/playbooks/01-pve-upgrade.yml --limit pve-02 -e pve_upgrade_require_fresh_install=false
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
- Prints `pveversion -v` at the end
- Guard variable `pve_upgrade_require_fresh_install` (default `true`) toggles
  the fresh-install check; `make ans-upgrade` sets it to `false`

## Alternative State Handoff (Dynamic Inventory)

Default: OpenTofu renders a static inventory via `local_file`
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
| Subscription popup reappears | Re-run `make ans-bootstrap` after a PVE upgrade (replace keeps a backup) |