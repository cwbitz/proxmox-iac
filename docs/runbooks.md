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
make ans-deps         # installs collections + sshpass + passlib (root-password login, password_hash)
make ans-vault-init
#    The control node's long-running ssh-agent is provided by Keychain 3
#    (auto-installed to ~/.local/bin/keychain; version+sha256 pinned in
#    keychain.pin). It is the ONLY ssh-agent solution this project uses.
#    Configure it once for your shell, then load the PVE users' keys:
#      make agent-setup        # idempotently adds the Keychain startup to ~/.bashrc
#      exec bash               # or: source ~/.bashrc
#      make ssh-agent-load     # loads the PVE keys (vault pubkey paths) into the agent
#    `make tf-apply`/`tf-destroy` start/reuse the Keychain agent themselves and
#    run `ssh-agent-load` + `check-ssh-agent` first, so no manual `eval` is
#    needed. To install only (no profile change):
#      make check-keychain     # download + SHA256 verify + install
#    NOTE (WSL /mnt/c keys): ssh-add rejects a private key readable by others;
#    /mnt/c is mode 755 by default and Keychain cannot bypass this. The
#    ssh-agent-load playbook loads such keys via stdin (`ssh-add - < key`), so
#    no copy/chmod is needed. Check the pinned asset with `make verify-keychain-pin`.
#    NixOS templates (make ans-nixos-templates) need nix + nixos-generators:
#    `make check-nix-deps`. Set `nix_install_enabled: true` in vars.yml to let
#    the playbook run the official Nix installer instead (opt-in, system-level).

# 3) First bootstrap on a fresh PVE host: fill root credentials ONCE, then run.
#    The playbook probes every host and picks root (password then agent key) if
#    reachable, otherwise the 'ansible' user (password then agent key). After
#    hardening, root PASSWORD login stops working — subsequent runs use the
#    'ansible' user (or a root key loaded in the Keychain ssh-agent).
make ans-vault-edit                  # add vault_host_root_pass to group_vars/pve/vault.yml
#    Keychain provides the agent; `make ssh-agent-load` loads the PVE keys.
make host-bootstrap

# 4) The run creates the terraform@pve API token and persists it to
#    terraform/ansible.auto.tfvars (gitignored, auto-loaded by Terraform).
#    Optionally export PROXMOX_VE_API_TOKEN to override it.
#    Terraform only CONSUMES the token (no import / RBAC management).
```

> The bootstrap applies sshd hardening when the effective value differs (file:
> `99-security-hardening.conf`): `PasswordAuthentication no` +
> `PermitRootLogin <permit_root_login>`, where the group var `permit_root_login`
> is `prohibit-password` (default, key-only root) or `no` (root SSH disabled).
> With `no`, the root public key is NOT installed. PVE ships
> `PermitRootLogin yes` (root password works); stock Debian/Ubuntu default to
> `prohibit-password` (root key only, Ubuntu also locks root).

## Per-Host Configuration

The PVE host keeps its user-facing variables in TWO files:

- `ansible/inventory/host_vars/<host>/main.yml` — the single per-host file the
  operator maintains: non-sensitive settings inline (`host_admin_groups`, UIDs,
  `host_sshd_hardening_enabled`) plus `{{ vault_* }}` references for the sensitive
  ones (`host_admin_user`, `host_ansible_ssh_pubkey_file`,
  `host_root_ssh_pubkey_file`, `host_admin_ssh_pubkey_file`,
  `host_terraform_ssh_pubkey_file`). Root SSH policy is the group var
  `permit_root_login` (`prohibit-password` default = key-only root |
  `no` = root SSH disabled, root key not installed) — **overridable per host**
  by setting `permit_root_login` in `host_vars/<host>/main.yml` (host_vars wins
  over group_vars); a configured root key under `no` is ignored with a warning.
  `vault_host_root_ssh_pubkey_file` is set to the same key as admin by
  convention.
- `ansible/inventory/host_vars/<host>/vault.yml` — encrypted per-host
  vault (gitignored, NOT committed) holding the `vault_*` values
  (operator-set) and auto-generated `host_admin_pass` / `host_ansible_pass`.
  Copy `host_vars/example/vault.yml.example` to create it.

**Only the PVE host needs a `host_vars/<host>/main.yml`.** Terraform-managed
VMs are configured at creation via cloud-init user-data using the top-level
`admin_user` / `admin_pass` shared defaults + the `vm_defaults` object + per-VM
overrides in the `vms` map — no
`host_vars/<vm>/main.yml`.

Create `host_vars/<host>/main.yml` BEFORE the first bootstrap so the standard
users are provisioned with the right keys.

## Add a New VM

1. Pick a free IP / VMID and record it in your own IPAM
2. Add an entry to the `vms` map in `terraform/terraform.tfvars`
   (with `image` = a key of the `vm_images` catalog in `terraform/images.tf`,
   plus optional per-VM `admin_*` overrides and a `backup` block)
3. `make tf-apply` (runs the image precheck + on-host preparation, then creates the VM)

> Copy-paste starting points: `terraform/examples/vms-by-os.tfvars.example`
> has one fully-commented block per supported OS (with suggested minimum disk
> sizes and the family-specific caveats).

## VM Console (noVNC / xterm.js / SPICE)

Three ways to reach a VM console; they differ in what they need and are NOT all
compatible with each other:

| Viewer | Transport | Needs | Guest side |
|---|---|---|---|
| **noVNC** | VGA framebuffer over VNC -> browser | a VGA display (`vga: std`) | tty1 getty for a text login |
| **xterm.js** | serial (ttyS0) byte stream -> browser | `serial0: socket` | `console=ttyS0` + `serial-getty@ttyS0` |
| **SPICE** | QXL display over the SPICE protocol -> native client | `vga: qxl` (+ SPICE audio) | `spice-vdagent` |

- **xterm.js is independent**: it uses the serial line, so it coexists with
  either noVNC or SPICE.
- **noVNC and SPICE are mutually exclusive**: both use THE display device, and
  PVE has only one (`vga`); `qxl` selects SPICE.
- PVE opens xterm.js by default when a VM has a serial device; pick noVNC/SPICE
  from the `Console` dropdown. noVNC's left-hand clipboard panel only does
  anything when the guest runs `spice-vdagent` with a graphical clipboard, so for
  text VMs use xterm.js (native browser copy/paste) instead.

Two booleans, configurable per VM (Terraform) with a fleet default:

```hcl
# terraform/terraform.tfvars
vm_defaults = { console = { xtermjs = true, spice = false } }  # fleet default
vms = {
  desktop = { ..., console = { spice = true } }  # per-VM override (SPICE)
}
```

Notes:
- `spice: true` is the only way to get the QXL/SPICE display. With the
  image-import model the guest does not get `spice-vdagent` baked in; install it
  in the VM if you need clipboard / dynamic resolution.
- The NixOS image keeps `console=ttyS0` plus `getty@tty1`/`serial-getty@ttyS0`
  (both `Restart=always`), so xterm.js and noVNC both work.
- The serial port is **single-client**: close other serial sessions (including a
  leftover `qm terminal`, exit with Ctrl+O) before opening xterm.js.

## Resize an Existing VM (vertical scaling)

Edit `cores` / `memory_mb` / `disk_size_gb`, then preview with `make tf-plan`:
- Memory / CPU changes -> effective after reboot
- Disk growth -> live resize on ZFS, then `growpart + resize2fs` inside the VM
  (qemu-guest-agent keeps the device topology visible)

## Run a Subset of Ansible

The single PVE playbook selects slices with tags (`--tags ...`):

```bash
make ans-pve                 # full PVE host (all slices)
ansible-playbook -i ansible/inventory/hosts.yml \
  ansible/playbooks/pve.yml --tags nut   # just the NUT slice
ansible-playbook -i ansible/inventory/hosts.yml \
  ansible/playbooks/pve.yml --tags repo  # base: just the apt repos
```

## Automation Paths

Named end-to-end flows (one Make target each). PVE-host and VM lifecycles are
decoupled: `host-bootstrap` (Ansible, the PVE host) runs before `vm-fleet`
(Terraform, VM creation).

**Path A — PVE host bootstrap** (bare metal, BEFORE creating VMs)
```bash
make host-bootstrap    # ans-pve: base/users, guarded upgrade, NUT, PBS-local
                 # + PBS storage registration
```
- Connection user is selected PER HOST by a localhost probe, trying root first
  (`vault_host_root_pass`, then the root key via the Keychain ssh-agent) and
  then the `ansible` user (password then agent key). A host with no working
  credential fails loudly. `vault_host_root_pass` lives in
  `group_vars/pve/vault.yml`; KEY auth (root and ansible) uses the Keychain
  ssh-agent (keys loaded by `make ssh-agent-load`).
  `-e ansible_user=root ...` remains an override.
- Prints the `terraform@pve` API token secret once and persists it to
  `terraform/ansible.auto.tfvars` (gitignored; Terraform auto-loads it for Path B).

**Path B — VM lifecycle** (Terraform)
```bash
make vm-fleet    # tf-apply: create VMs + per-VM backup jobs
```
- Per-VM backup is declared in tfvars (`backup = { storage = "pbs-local" }`)
  and created by Terraform (`proxmox_backup_job`) — one job per VM.
- Users/groups/password/keys/sshd-hardening are injected at creation by the
  cloud-init user-data snippet (see below).

**Path C — operational**
```bash
make ans-upgrade          # PVE online dist-upgrade (guarded; forced variant warns)
make ans-nixos-templates  # NixOS images only (control-node Nix builder)
```

**Path D — full converge**
```bash
make deploy-all    # host-bootstrap (PVE host) + vm-fleet (Terraform VMs)
```

## SSH agent (Keychain 3)

The control node's long-running `ssh-agent` is provided by **Keychain 3** — the
only agent solution this project uses. PVE host and Terraform KEY auth read
`SSH_AUTH_SOCK` from it; the agent runs on the **control node**, never on the
PVE host or VMs.

- **Install (automatic):** `make check-keychain` downloads the pinned zipapp,
  verifies its SHA256 and installs it to `~/.local/bin/keychain`.
- **Pin:** version + SHA256 live in `keychain.pin` (single line), kept in sync by
  Renovate via the `github-release-attachments` datasource. Verify the pin
  without installing: `make verify-keychain-pin` (also a required CI check).
  Offline install: `make check-keychain KEYCHAIN_PYZ=/path/keychain-3.0.4.pyz`.
- **Per-shell startup:** `make agent-setup` idempotently appends a marked block
  to `~/.bashrc` that runs `eval "$(keychain agent start --eval --quiet)"`, so
  every new shell reconnects to the one long-running agent. Without the block,
  the relevant Make targets still start/reuse the agent themselves.
- **Load the PVE keys:** `make ssh-agent-load` loads the per-host keys derived
  from the vault pubkey paths into the Keychain agent. Keys are decrypted only
  into agent memory; they are never written in the clear.
- **Reboot / wipe:** the agent's keys are memory-only. After a reboot (or
  `keychain wipe`) run `make ssh-agent-load` again; the agent itself is restarted
  automatically on the next shell.
- **WSL `/mnt/c` keys:** Keychain calls `ssh-add <path>` and cannot bypass
  OpenSSH's permission check, so it cannot load a `0700/0755` key on `/mnt/c`.
  That is why key loading stays in the `ssh-agent-load` playbook, which falls
  back to `ssh-add - < key` (stdin). No key copy/chmod is required.
- **Troubleshoot:** `keychain list` (loaded identities), `keychain inspect`
  (state snapshot), `keychain agent stop --all` (stop), `keychain wipe` (evict
  identities).
- **Interop:** `make tf-apply` / `tf-destroy` / `ans-pve` / `host-bootstrap` /
  `ans-nixos-templates` start/reuse the agent in their own subshell, so they work even
  if your shell has not yet run the `.bashrc` block.

## Cloud-Init VM user-data (first-boot bootstrap)

At VM creation, Terraform builds a `#cloud-config` snippet per OS family
(`terraform/modules/node/user_data/<os>.yaml.tftpl`), uploaded as a PVE snippet
and attached via `user_data_file_id`. It now carries BOTH the first-boot
customization that the old PVE templates used to bake in (timezone, NTP, package
mirror, base packages, qemu-guest-agent, machine-id reset) AND the
users/keys/sshd-hardening that Terraform always injected:

- `hostname` = VM name (`vms` map key) — set explicitly because custom
  user-data overrides the PVE-injected local-hostname.
- `timezone` (top-level tfvars var), NTP (`ntp_servers`) and the package mirror
  (`vm_mirror_root`; apt + pacman families only — RHEL/SUSE/FreeBSD keep their
  official repos).
- base packages per OS family (override per VM with `packages = [...]`).
- the admin user: username / password / groups / ssh pubkey / sudo (only when
  `admin_user` is non-empty). Group/shell defaults are per OS family
  (sudo/wheel, `/bin/bash`, or `/bin/sh` for FreeBSD).
- root: password + ssh pubkey, with `disable_root: false` (`root_pass` empty and
  no root key => no root entry). When the effective `permit_root_login` is `no`,
  root's pubkey is NOT written (root stays console/sudo only).
- sshd hardening (PasswordAuthentication no + PermitRootLogin
  `<permit_root_login>`) when the VM has at least one authorized key AND the
  effective `sshd_hardening_enabled` is true.

FreeBSD is special: FreeBSD 15.1 ships **nuageinit** (not cloud-init), which only
understands cloud-init network-config **v2** and whose `write_files` cannot
create parent directories. The node module therefore supplies a v2 network-config
for FreeBSD VMs and writes the sshd hardening from `runcmd`.

Shared defaults live in tfvars: top-level `admin_user` / `admin_pass` /
`root_pass` (all `sensitive`; empty = no admin user / no root password) and the
`vm_defaults` object (`admin_groups` / `shell` / `ssh_pubkey_file` /
`root_ssh_pubkey_file` / `permit_root_login` / `sshd_hardening_enabled` / `dns` /
`console`; `root_ssh_pubkey_file` defaults to the admin key, `permit_root_login`
defaults to `prohibit-password`). Each VM may override any of them (`admin_user`
/ `admin_pass` / `root_pass` / `admin_groups` / `shell` / `ssh_pubkey_file` /
`root_ssh_pubkey_file` / `permit_root_login` / `sshd_hardening_enabled` / `dns`).
`sensitive` is display redaction only — values stay plaintext in the state. Omit
a pubkey → never harden (password-only login, security relies on the VM network
boundary).

**Password handling (B1)**: `admin_pass` / `root_pass` are never written to the
snippet as plaintext. Terraform hashes them at plan time (SHA-512 crypt, `$6$…`)
via `modules/node/scripts/hash_password.py` (needs `python3` + `openssl` on the
control node) with a deterministic per-VM salt, and the user-data uses
`hashed_passwd` (cloud-init) / `passwd` (FreeBSD nuageinit). The plaintext still
lives in `terraform.tfvars` and in the Terraform **state** — protect those with
state encryption (see "Secrets & State") and prefer SSH keys over passwords.

## VM base images (Terraform image catalog)

There are **no Ansible-built PVE templates** anymore (except NixOS, see below).
Terraform downloads the official cloud images and imports them directly as the
VM disk — no `qm template`, no clone. The catalog is `vm_images` in
`terraform/images.tf`; each VM picks one with `vms.<name>.image`.

```hcl
# terraform/terraform.tfvars
vms = {
  web-01 = { vm_id = 401, node_name = "pve-a", image = "debian-13-generic", cores = 2, memory_mb = 2048 }
  db-01  = { vm_id = 402, node_name = "pve-a", image = "debian-13-generic", cores = 4, memory_mb = 8192 }
}
```

Each catalog entry declares how the image is obtained:

- `method = "import"` — uncompressed qcow2/raw. Terraform downloads it as PVE
  `import` content and the VM imports it via `disk.import_from`.
- `method = "iso"` — the disk lives on an `iso`-content storage and is imported
  via `disk.file_id`. Used for archives prepared on the host or prebuilt images:
  - `prepare = "xz"` — download `.xz`, `xz -dc` on the host (FreeBSD).
  - `prepare = "tar-qcow2"` — download `.tar.xz`, untar + `qemu-img convert`
    (Kali).
  - `prepare = "none"` — the file is already on the host (NixOS).

Notes:
- The image storage (`image_storage_id`, default `local`) must expose both
  `Import` and `Iso` content; the node module prechecks this. Enabling `Import`
  is required (Datacenter > Storage > Content > Import).
- For `method = "iso"` with `prepare != "none"` (`xz` / `tar-qcow2` /
  `vhdx-qcow2` / `vmdk-qcow2`) the archive is downloaded and converted **on the
  PVE host**, then the downloaded archive is **deleted** — only the final disk
  image is kept in `<image_storage_id>:iso/`.
- Images are cached per node; the base image is downloaded once and shared by all
  VMs on the node that use it.
- The VM disk (`disk_size_gb`) must be ≥ the image's virtual disk size (PVE
  cannot shrink).
- First boot installs packages and enables `qemu-guest-agent` for every family
  (the old templates baked this in). Set `agent_enabled = false` only for a
  guest that cannot run an agent, so plans do not block on the agent timeout.
- PVE's download-url rejects a `.qcow2`/`.xz` extension for iso content, so those
  files use `.img`; the import auto-detects the format (no `file_format` needed).

### Supported images (default catalog)

| `vms.<name>.image` | OS family | method / prepare | smoke-tested |
|---|---|---|---|
| `debian-13-generic` | debian | import | yes |
| `ubuntu-26.04-genericcloud` | debian | import | yes |
| `rocky-10-genericcloud` | rhel | import | yes |
| `almalinux-10-genericcloud` | rhel | import | yes |
| `fedora-44-generic` | rhel | import | yes |
| `centos-10-genericcloud` | rhel | import | yes |
| `opensuse-16.0` | suse | import | yes |
| `arch-latest` | arch | import | yes |
| `kali-2026.2-genericcloud` | kali | iso / `tar-qcow2` | yes |
| `freebsd-15.1-basic-cloudinit-ufs` | freebsd | iso / `xz` | yes |
| `nixos-generic` | nixos | iso / none (built by `make ans-nixos-templates`) | needs builder |
| `windows-11` | windows | iso / none (hand-built golden image, see design doc) | needs image |
| `truenas-scale` | none | iso / none (prebuilt; NO cloud-init) | place image |
| `openwrt` | none | iso / none (prebuilt; NO cloud-init) | place image |

Notes:

- **CentOS**: the catalog uses **CentOS Stream 10** (the actively maintained
  upstream of RHEL). Classic CentOS Linux (the RHEL rebuild) is EOL and is NOT
  supported. CentOS Stream uses the `rhel` family like Rocky/Alma/Fedora.
- **FreeBSD** uses `nuageinit` (not cloud-init): the node module supplies a v2
  network-config, writes the sshd hardening from `runcmd`, installs the base
  packages with `pkg` and enables `qemu-guest-agent`, so it behaves like the
  Linux families (`agent_enabled` can stay `true`).
- **Kali** ships only a `.tar.xz` containing `disk.raw`, so it is prepared on
  the host (`tar` + `qemu-img convert`); the provider's `zst` decompression
  cannot turn a tarball into a disk.
- The kernel/systemd customization for every family (timezone / NTP / mirror /
  packages / guest agent / machine-id) is in `modules/node/user_data/<os>.yaml.tftpl`.
- **Windows**: supported through a hand-built **cloudbase-init** golden image
  (PVE `citype=configdrive2`, `ostype=win11`, UEFI + TPM 2.0). Scaffolding is in
  place (`windows-11` catalog entry, `os=windows` user-data family, per-VM
  `tpm`/`bios=ovmf`, `prepare=vhdx-qcow2`, reference `packer/` build) — see
  `docs/design-windows-golden-image.md`. **macOS is NOT supported** (no
  cloud-init/cloudbase-init; OpenCore hackintosh boot is not a cloud-image
  workflow).
- **Non-cloud-init images (`os = "none"`)**: TrueNAS, OpenWrt, … are imported
  **verbatim** — no cloud-init drive and no user-data are injected; configure the
  guest internally. They use `method = "iso"` + `prepare = "none"`.
- **Prebuilt images must exist**: for `prepare = "none"` Terraform downloads
  nothing. `terraform_data.image_precheck` SSHes to the node and fails with an
  actionable error if `<image_storage_id>:iso/<file_name>` is missing (instead
  of a cryptic `qm importdisk` failure). Either place the file on the image
  storage or switch the catalog entry to a URL plus
  `prepare = "vhdx-qcow2"` / `"vmdk-qcow2"` / `"xz"` / `"tar-qcow2"`.

### NixOS images (opt-in, separate path)

NixOS has no official prebuilt cloud image, so it is the **only** image still
built outside Terraform: `make ans-nixos-templates` (`nixos-templates.yml`)
compiles it from a Nix flake on the **control node** (must have Nix +
`nixos-generators`; WSL Ubuntu / native Debian, NOT macOS), then places the
qcow2 on the PVE host's iso storage. Terraform imports it via `disk.file_id`
(catalog entry `nixos-generic`).

- **Nix bootstrap (opt-in, OFF by default)**: set
  `nix_install_enabled: true` in `group_vars/pve/vars.yml` and the playbook runs
  the official multi-user Nix installer (`--daemon`) with `become`, then installs
  `nixos-generators` into the user profile. This is a **system-level change** to
  the control node (creates `/nix`, the `nixbld` group and a `nix-daemon`
  systemd unit) and needs network + sudo. Leave it `false` to manage Nix
  yourself. `make check-nix-deps` allows the run through when the switch is on,
  otherwise it fails early with install instructions.

- Configure `nixos_templates` in `group_vars/pve/vars.yml` (`name` /
  `flake_ref`). `flake_ref` is a Nix flake reference
  (`<flake-dir-or-URL>#<attribute>`, e.g. `nixosConfigurations.template`); its
  base is a control-node path, so the value lives in the vault as
  `vault_nixos_flake_ref`. The repo ships a minimal template flake at
  `ansible/nix-flake` (nixpkgs pinned to `nixos-unstable`), so the default entry
  works out of the box.
- `format` defaults to `openstack` — the image ships **cloud-init**, so the
  Terraform cloud-init user-data injection (admin user / keys / sshd hardening)
  works unchanged.
- The Nix **binary-cache substituter** on the build machine is set from the
  same `package_mirror_provider` / `package_mirror_base_url`
  (`substituters = <mirror>/nix-channels/store https://cache.nixos.org/`).
  This is build-machine config, NOT baked into the image.
- The built qcow2 is placed in `vm_image_iso_dir` (`/var/lib/vz/template/iso`)
  and Terraform imports it via the `nixos-generic` catalog entry
  (`vms.<name>.image = "nixos-generic"`).

## Terraform: choosing an image per VM + precheck

Terraform never builds templates — it imports cloud images directly. The per-node
topology is NOT hand-written: the pve role's base slice generates the gitignored
`terraform/inventory.auto.tfvars` (auto-loaded by Terraform) and
`terraform/nodes.auto.tf` (provider aliases + one module per node) from the PVE
inventory (`ansible_host`, `vm_storage_id`).

- Each VM declares `vms.<name>.image` (a key of `vm_images`) and
  `vms.<name>.node_name` (the PVE node) — both REQUIRED, no defaults.
- Disk storage resolves as `vms.<name>.disk_storage_id` >
  `nodes.<node_name>.storage_id`; both empty is an error.
- On apply, `terraform_data.image_precheck` SSHes to the node (host from
  `nodes.<node>.host`; via the `terraform` user) and asserts the image storage
  exposes `Import` (for `import` images) and that `qemu-img` + a directory path
  exist (for prepared images). `terraform_data.image_prepare` then prepares
  archives on the host before the VM imports them.

The generated `terraform/inventory.auto.tfvars` (do not edit) looks like:

```hcl
# standalone mode
node_endpoint = {
  "pve-a" = "https://192.0.2.10:8006/"
}
# cluster mode instead emits: cluster_endpoint = "https://192.0.2.10:8006/"

nodes = {
  "pve-a" = {
    host       = "192.0.2.10"
    storage_id = "local-lvm"
  }
}
```

And `terraform.tfvars` only keeps the per-VM business data (see "VM base images"
above for the full example).

## Secrets & State (Terraform / OpenTofu)

The `admin_user` / `admin_pass` / `root_pass` variables are `sensitive` (display
redaction **only**): they stay plaintext in the gitignored `terraform.tfvars` and
in the local state. `ephemeral` + write-only cannot be used here because
bpg/proxmox has no write-only attribute for the cloud-init snippet / VM user
fields. See
`docs/design-secrets-state.md` for the full analysis. The repo supports the two
tools as follows:

**OpenTofu — client-side state/plan encryption (recommended).**

- `make encryption` (run automatically by `make tf-init`) renders the gitignored
  `terraform/encryption.auto.tofu` from the committed
  `terraform/encryption.pbkdf2.tofu.tpl` template. It enables AES-GCM
  state/plan encryption with a PBKDF2 key. Because it is a `.tofu` file,
  OpenTofu loads it while **Terraform ignores it entirely** — same config tree,
  no conditional logic. Select another key provider with `ENCRYPTION=<name>`;
  the default is `pbkdf2` (local passphrase). The **opt-in, non-default**
  `openbao` provider is available too (see below).
- Create the passphrase once (kept OUTSIDE the repo, like the Ansible vault
  password; never overwrites):

  ```bash
  make state-key        # ~/.config/projects/proxmox-iac/state_encryption_passphrase
  ```

  Override the path with `TF_VAR_state_encryption_passphrase_file`. **Back it
  up**: without the passphrase the state cannot be decrypted.
- Run everything with `TF=tofu`:

  ```bash
  make tf-plan TF=tofu
  make tf-apply TF=tofu
  ```
- **Migrating an existing plaintext state** (one-time): use the dedicated
  fallback template, then switch back to the enforced one. `make` regenerates
  `encryption.auto.tofu` from the selected template, so a hand-edit would be
  clobbered — always select a template via `ENCRYPTION`:

  ```bash
  make tf-init TF=tofu ENCRYPTION=pbkdf2-migrate
  make tf-apply TF=tofu ENCRYPTION=pbkdf2-migrate   # writes the state encrypted
  make tf-init TF=tofu                              # back to enforced pbkdf2
  ```

  Teardown is the reverse: `ENCRYPTION=pbkdf2-rollback` writes the state back to
  plaintext (then run Terraform, or re-migrate later). See the OpenTofu
  "Initial setup" docs for the method/fallback semantics.

**OpenBao key provider (optional, non-default).** Instead of a local passphrase,
state/plan data keys can be wrapped by an **OpenBao Transit** named key, which
gives key versioning/rotation (no AES-GCM key saturation) at the cost of a
runtime dependency (OpenBao down = state unreadable). OpenBao runs **outside
this repo** (separate project / container stack) — this repo only ships the
Terraform-side key provider option. Server-side prerequisites:

```bash
bao secrets enable transit
bao write -f transit/keys/proxmox-iac-state
# token/policy must allow:
#   update on transit/datakey/plaintext/proxmox-iac-state   (generate data key)
#   update on transit/decrypt/proxmox-iac-state             (unwrap on read)
```

Then export the connection and select the provider:

```bash
export BAO_ADDR=https://bao.example.lan:8200
export BAO_TOKEN=<token with datakey + decrypt on the key>
# first time over an existing plaintext state:
make tf-init  TF=tofu ENCRYPTION=openbao-migrate
make tf-apply TF=tofu ENCRYPTION=openbao-migrate
make tf-init  TF=tofu ENCRYPTION=openbao
```

The key name defaults to `proxmox-iac-state` (override with
`TF_VAR_state_encryption_openbao_key_name`). The server's TLS certificate must
be trusted by the control node.

**Switching between providers / tools.** The OpenTofu key provider is
interchangeable via one-time transition templates (each keeps the old provider
as a `fallback`, so nothing is lost; all verified end-to-end):

| From → To | one-time transition | then enforce |
|---|---|---|
| plaintext → PBKDF2 | `ENCRYPTION=pbkdf2-migrate` | `ENCRYPTION=pbkdf2` |
| PBKDF2 → plaintext (Terraform) | `ENCRYPTION=pbkdf2-rollback` | — |
| plaintext → OpenBao | `ENCRYPTION=openbao-migrate` | `ENCRYPTION=openbao` |
| OpenBao → plaintext (Terraform) | `ENCRYPTION=openbao-rollback` | — |
| PBKDF2 → OpenBao | `ENCRYPTION=pbkdf2-to-openbao` | `ENCRYPTION=openbao` |
| OpenBao → PBKDF2 | `ENCRYPTION=openbao-to-pbkdf2` | `ENCRYPTION=pbkdf2` |

Run `make tf-init TF=tofu ENCRYPTION=<transition>` then
`make tf-apply TF=tofu ENCRYPTION=<transition>` for the transition, then
`make tf-init TF=tofu ENCRYPTION=<target>` to enforce the target. A mismatch
(e.g. the enforced PBKDF2 config against an OpenBao-encrypted state) fails
decryption by design — use the transition template. Terraform can only consume
a **plaintext** state, hence the rollback templates.

**Terraform — no client-side encryption.** Terraform does not support it; the
state is protected only by a backend with encryption at rest (e.g. S3 `encrypt`
+ access control). Keep secrets out of Git and prefer a remote backend.

**State backend (optional).** Default is `local`; remote is opt-in:

```bash
cp terraform/backends/s3.tfbackend.example terraform/backends/s3.tfbackend  # fill in
make tf-init  TF_BACKEND=s3     # generates terraform/backend.auto.tf, then init
make tf-apply TF_BACKEND=s3
```

`TF_BACKEND=s3` covers AWS S3 **and** any S3-compatible store (MinIO, Ceph RGW,
Cloudflare R2, Backblaze B2, Wasabi, ...) via `endpoint` / `use_path_style` in
the `.tfbackend`. Migrate with `init -migrate-state`. Set `TF_BACKEND=local` to
go back. `gcs` / `azurerm` are future additions.

**Provider lock files are per tool.** The active `terraform/.terraform.lock.hcl`
is gitignored; `make tf-lock-restore` restores the correct one for `TF`
(`.terraform.lock.hcl.terraform` / `.terraform.lock.hcl.opentofu`) and
`make tf-lock-save` records the active one after `init`.

## PVE Online Upgrade (minor version, dist-upgrade)

Proxmox minor-version upgrades are performed with `apt dist-upgrade` (never
plain `apt upgrade`), followed by a reboot when a new kernel was installed.
This is part of the pve playbook (upgrade slice):

- Playbook: `ansible/playbooks/pve.yml` (hosts: `pve`)
- Role: `ansible/roles/pve` (upgrade slice, guarded)

Recommended timing — **fresh install, before creating any VM**:

```bash
make host-bootstrap    # bootstrap -> base -> upgrade -> NUT -> PBS -> templates
```

The upgrade step is gated by a **fresh-install guard** (default on): if the
node has any RUNNING guests it is skipped.

On-demand upgrade of existing (production) nodes:

```bash
make ans-upgrade                 # FORCED; prints a risk warning first
ansible-playbook -i ansible/inventory/hosts.yml \
  ansible/playbooks/pve.yml --limit pve-node-1 -e require_fresh_install=false
```

Behavior:
- `apt update && apt dist-upgrade -y` (equivalent: `ansible.builtin.apt upgrade: dist`, non-interactive `force-confold/confdef`)
- Optionally `apt autoremove` orphaned packages
- Detects kernel change by comparing the newest `/boot/vmlinuz-*` image with the
  running kernel (`uname`); reboots automatically when they differ
  (`reboot_on_kernel_upgrade: true`)
- **Old-kernel cleanup** (`remove_old_kernels: true`): once the
  newest kernel is booted, Proxmox kernels older than the RUNNING one are
  purged (the running + newest are always kept)
- Prints `pveversion -v` at the end
- Guard variable `require_fresh_install` (default `true`) toggles
  the fresh-install check; `make ans-upgrade` sets it to `false`

## PVE Web/API RBAC (Ansible-owned)

The pve role's `rbac` slice (day-0, `pveum`) owns ALL PVE-side RBAC:

- the **`terraform@pve` bootstrap API token**, granted a least-privilege
  **custom role** (`TerraformProvisioner`: all VM.* + Datastore.* + `Sys.Audit`;
  the provider manages no RBAC, so no `Permissions.Modify`), persisting the
  secret to the gitignored `terraform/ansible.auto.tfvars` (auto-loaded by
  Terraform) and printing it once. Terraform only consumes it.
- the operator **`<host_admin_user>@pam`** identity -> Administrator (ACL at `/`),
  created only when `host_admin_user` is set (its OS user is created by the
  `users` slice first). The `ansible` OS user deliberately gets NO PVE identity.

## PCIe/GPU passthrough

The pve role has an opt-in **passthrough** slice (`--tags passthrough`,
`pcie_passthrough_enabled` in `host_vars/<host>/main.yml`). BIOS
prerequisites are detected BEFORE any change:

- CPU virtualization (`vmx`/`svm` in `/proc/cpuinfo`)
- IOMMU groups present (`/sys/kernel/iommu_groups`) + `dmesg` shows `DMAR:`
  (Intel VT-d) or `AMD-Vi`

If any prerequisite is missing the slice **prints a warning and skips** the
entire setup (no kernel cmdline / VFIO changes) — enable VT-d/AMD-Vi and
VT-x/AMD-V in the BIOS and reboot first. When prerequisites pass it appends
`<intel|amd>_iommu=on` (+`iommu=pt` with `iommu_passthrough_enabled`) to the
GRUB cmdline, loads `vfio_pci`, binds the declared devices to vfio-pci and
blacklists `vfio_blacklist_drivers`. A reboot is required for vfio to take effect.

Devices are declared once, per host, in `host_vars/<host>/main.yml`:

```yaml
pcie_passthrough_devices:
  - name: gpu            # PVE resource-mapping name (used by Terraform)
    vendor_device: "10de:2582"
    pci_address: "0000:01:00.0"
  - name: gpu-audio
    vendor_device: "10de:2291"
    pci_address: "0000:01:00.1"
  - name: hba
    vendor_device: "1000:0072"
    pci_address: "0000:02:00.0"
```

For each entry the slice (a) derives the host vfio binding from `vendor_device`
and (b) creates/updates a **PVE resource mapping** named `name` via `pvesh`
(`/cluster/mapping/pci`). VMs then reference the **mapping name** (not a raw
BDF), so a card moving slots only touches this one list:

```hcl
hostpci = [
  { device = "hostpci0", mapping = "gpu", pcie = true },
  { device = "hostpci1", mapping = "gpu-audio", pcie = true },
]
```

> Use `mapping`, not `id`: `hostpci.id` requires the provider to run as root
> (`api_token` is incompatible), and a raw BDF breaks on HW/HA changes.

Targets for this homelab: the **TrueNAS SCALE VM gets the HBA mapping**
(TrueNAS manages all ZFS — the PVE host runs NO ZFS/ZED by default; the only
opt-in PVE-host ZFS is a `pbs_datastore_fs: zfs` datastore) and the
**docker-host VM gets the GPU** (`gpu` + `gpu-audio` mappings).

## NUT (UPS power) — master only

Playbook: `ansible/playbooks/pve.yml` (hosts: `pve`).
Role: `ansible/roles/pve` (nut slice; `--tags nut` for a solo run).

- The **PVE host is the only NUT master** (netserver) for the single UPS
  (e.g. APC Back-UPS via `usbhid-ups`).
- **Hardware pre-detection**: `nut-scanner` probes the USB bus; if no supported
  UPS is found the UPS configuration is skipped (no failure).
- **Passwords**: `vault_nut_admin_pass` and `vault_nut_slave_pass` are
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
  `vault_nut_slave_pass` (printed at run end / readable from the vault).

## PBS (backup) — local on the PVE host

Proxmox Backup Server runs **locally on the PVE host** (pve role pbs slice).
Datastore path defaults to `/mnt/pbs_datastore`; the filesystem
`pbs_datastore_fs` (default `ext4`, allowed: `ext4` / `xfs` / `zfs`) selects the
backing model:

- **`ext4` / `xfs`** — block-device filesystem. Set `pbs_datastore_device_id`
  (the enable switch) to the disk's stable `/dev/disk/by-id` name; the role
  resolves it and mounts that path via fstab with `defaults,noatime,nofail`.
- **`zfs`** — pre-mounted dataset. Leave `pbs_datastore_device_id` empty and
  point `pbs_datastore_path` at an already-mounted ZFS dataset (create the
  zpool/dataset yourself); the role skips the fstab mount and asserts the path
  is really a mounted ZFS dataset.

- **Recommended repository**: a dedicated internal disk or an external PSSD,
  **never the system disk** (system-disk failure would destroy the backups).
  Manual one-time prep: attach disk → `lsblk -f` → `mkfs.ext4` (or `mkfs.xfs`
  matching `pbs_datastore_fs`) → `ls -l /dev/disk/by-id/` → set
  `pbs_datastore_device_id` in `host_vars/<host>/main.yml` to that disk's stable
  by-id name (prefer the `wwn-*` link; `ata-*` / `nvme-*` / `usb-*` are the
  fallback; for a partition use the `-partN` link). The filesystem UUID is NOT
  used — it changes on every `mkfs`, so the by-id name is the durable locator.
  For `zfs`: create the pool/dataset first and make sure it is mounted at
  `pbs_datastore_path` instead.
- **Formatting is opt-in and destructive; by default the role never writes to
  the disk.** On every run the pbs slice **detects** the current state and
  reacts:
  - the by-id device is missing → fails with `ls -l /dev/disk/by-id/` guidance;
  - the device exists but its filesystem differs from `pbs_datastore_fs` → by
    default fails with the detected vs configured type (no silent reformat);
  - the device exists and the filesystem matches → skips and mounts it
    idempotently by the by-id path.

  To let the role format the device instead of doing it by hand, pass the
  opt-in knobs — **prefer a one-shot `-e`, not a value persisted in
  `host_vars`**:

  | Knob | Default | Effect |
  |------|---------|--------|
  | `pbs_datastore_format` | `false` | Allow the role to create the filesystem (`mkfs.<pbs_datastore_fs>`) when the device is unformatted or holds a different one; an already-correct filesystem is skipped (idempotent). |
  | `pbs_datastore_format_force` | `false` | Also **re**format a device that already holds `pbs_datastore_fs` (unconditional wipe). Requires `pbs_datastore_format` too. |

  Examples (both destroy data on the datastore device):

  ```bash
  make ans-pve -e pbs_datastore_format=true                            # format if not already correct
  make ans-pve -e pbs_datastore_format=true -e pbs_datastore_format_force=true  # force rebuild
  ```

  The slice always **refuses to format a mounted device** and prints a warning
  before writing. There is deliberately **no interactive "format this disk?"
  prompt**: a question mid-run breaks idempotency (and `--check`, CI,
  `deploy-all`) and cannot protect a non-interactive operator from
  fat-fingering the wrong disk; the explicit opt-in variable is the safe
  automation path.
- The dedicated **`backup@pbs`** user (`pbs_user`) gets a `DatastoreBackup`
  ACL (`pbs_role`) on the datastore; its password is auto-generated into
  `group_vars/pve/vault.yml` (`vault_pbs_backup_pass`) and printed at run end.

### Finding `pbs_datastore_device_id` (hardware names are error-prone)

`pbs_datastore_device_id` is the **name under `/dev/disk/by-id/`** — never
`/dev/sdX` (its letters are assigned in kernel probe order and change), never
`/dev/dm-N` (device-mapper/LVM node numbered at creation), and never a
filesystem UUID (changes on every `mkfs`). Derive it on the PVE host, starting
from the disk you just formatted:

```bash
# 1) Confirm the datastore filesystem on the device you created it on:
blkid -o value -s TYPE /dev/sdX1     # expect ext4 or xfs
blkid -o value -s UUID /dev/sdX1     # the filesystem UUID you intend to use

# 2) List every by-id name that points at that exact device node:
find /dev/disk/by-id/ -samefile /dev/sdX1

# 3) Choose the most stable name, in this preference order:
#    wwn-*  >  nvme-eui.*
#      >  ata-<MODEL>_<SERIAL> / nvme-<MODEL>_<SERIAL> / usb-<VENDOR>_<MODEL>_<SERIAL>-0:0
#      >  /dev/disk/by-path/*   (last resort: bound to a PCI/USB port)
```

Cross-check model/serial/transport without decoding the long name:

```bash
lsblk -o NAME,MODEL,SERIAL,TRAN,SIZE,MOUNTPOINTS
udevadm info --query=property --name /dev/sdX1 | grep -E 'ID_(SERIAL|WWN|MODEL|PATH)'
```

**Edge cases**

| Situation | Guidance |
|---|---|
| USB enclosure with no (or a duplicate) serial | `usb-…-0:0` can change across ports or be non-unique. Prefer a `wwn-*`/`ata-*` if present; otherwise pin the physical port with `/dev/disk/by-path/…`. |
| External PSSD (e.g. Samsung T7) | Named `usb-<VENDOR>_<MODEL>_<SERIAL>-0:0`; it has **no** `wwn-*`. |
| Several identical disks (same model) | Differentiate by the serial embedded in the `ata-*`/`wwn-*` name — never by `/dev/sdX` letters. |
| NVMe | Two aliases exist: `nvme-eui.<hex>` (most hardware-stable) and `nvme-<MODEL>_<SERIAL>` (with an `_1` variant); any works. |
| Partition vs whole disk | If the filesystem is on `sdX1`, use the `-part1` link; use the whole-disk link only when the FS was created on the raw disk. A wrong pick fails the role's block-device / filesystem assertion (no data is touched). |
| LVM / device-mapper | `/dev/dm-N`, `/dev/mapper/*` and `/dev/sdX` are unstable identifiers; do not use them for the datastore locator. Use the physical disk's by-id. |
| Disk replaced | Update `pbs_datastore_device_id` to the new disk's by-id. Re-formatting changes the UUID anyway, so the by-id name is the durable locator. |

After the PBS side is ready:

1. **Register the repository as PVE storage** (Ansible, pve role pbs slice):
   the local datastore is registered AUTOMATICALLY as PVE storage id
   `pbs-local` (fingerprint read from the local PBS cert) — nothing to fill.
   Then `make ans-pve`.

2. **Per-VM backup jobs** (Terraform, `proxmox_backup_job`): declare a
   `backup = { storage = ..., schedule?, keep_daily?, keep_weekly?,
   keep_monthly? }` block on the VM in `terraform/terraform.tfvars`
   (`vms` map). Use `pbs-local` for the local datastore. Defaults: snapshot/zstd,
   nightly `0 2 * * *`, GFS retention (`keep_daily=7`, `keep_weekly=4`,
   `keep_monthly=3`). Omit the block → no backup job for that VM.

## Package mirror (TUNA / USTC / custom)

The same `mirror_*` settings cover BOTH the PVE host and every VM template:
the PVE host's **Debian base** sources (deb.debian.org / security.debian.org,
one-line and deb822) are redirected by the pve role's `mirror` slice (before
any apt operation), and the same mirror is baked into cloud-init VM templates
during Part B. Configure in `group_vars/pve/vars.yml`:

- `package_mirror_provider` — `tuna` (Tsinghua) | `ustc`.
- `package_mirror_base_url` — optional custom mirror ROOT
  (e.g. `https://mirrors.aliyun.com`); each OS's repository is served under its
  sub-path (`/debian`, `/ubuntu`, `/freebsd-pkg`, ...).
- The mirror is **enabled** when `package_mirror_provider` is a known preset OR
  `package_mirror_base_url` is set; when both are empty the official repositories are
  kept as-is. `package_mirror_base_url` takes precedence over `package_mirror_provider`.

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