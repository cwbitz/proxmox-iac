# Terraform: VM fleet

Terraform (bpg/proxmox, driven by Terragrunt) owns every VM: lifecycle, image
import, cloud-init user-data and per-VM backup jobs. Layout/state design:
`design-terraform-env-terragrunt.md`; secrets & state: `design-secrets-state.md`.

## VM fleet model (image import, no PVE templates)

- **Operator schema mirrors raw PVE VM config fields**: the `vms` map in
  `terraform/envs/<unit>/terraform.tfvars` uses raw PVE key names/hierarchy:
  `vmid`, `node`, `cores`, `memory`, `balloon`, `scsihw`, `scsi0` (`storage`,
  `size`, `discard` `on|off`, `iothread`, `ssd`), `net0`..`net3` (`model`,
  `bridge`, `tag`, `mac`), `ipconfig0` (`ip`, `gw`), `nameserver`,
  `searchdomain`, `ostype`, `bios`, `machine`, `cpu`, `agent`, `onboot`,
  `startup` (`order=<n>`), `vga`, `serial0`, `tpmstate0`, `tags`. Guest-wide
  settings are all defaults inside `vm_defaults` (timezone, NTP, mirrors,
  user/identity `users` — `admin.username` / `password` / `ssh.public_key` /
  `uid`/`gid`/`groups`/`shell`, `root.password`/`ssh.public_key` — and `sshd`
  raw `PermitRootLogin` / `PasswordAuthentication` /
  `KbdInteractiveAuthentication`, plus nameserver,
  searchdomain, vga, serial0, node_exporter, upgrade_*, swap_size_gb). A VM
  overrides only the fields it needs under `vms.<name>` with the same key path;
  scalar values replace, nested maps (`users`, `sshd`, `vm_mirrors`) merge
  field-by-field. Project-only extensions are `image`/`nixos`, `packages`,
  `extra_runcmd`, `secure_boot`, `passthrough`, `hostpci`,
  `backup`. `passthrough` entries with
  `kind = "usb"` are soft-gated against the generated `usb_mappings`: a USB
  mapping that is absent from the table (never registered, or removed because
  the device was undeclared / `datacenter.resource_mappings.usb.enable: false`) drops the `usb`
  entry from the VM instead of failing the plan; a retained mapping for an
  unplugged declared device stays attached for runtime hotplug. PCI entries
  remain strict.
- **Terraform-managed VMs (image import, no PVE templates)**: add an entry to
  the `vms` map in `terraform/envs/<unit>/terraform.tfvars` (keep your own IPAM; the
  `ipconfig0.ip` values in this file are the code-side source of truth — omit
  `ipconfig0` (or set `ip = "dhcp"`) for DHCP). Each VM MUST set `node` (the PVE node it runs on) and exactly one of
  `image` (a key of the Terraform-native `vm_images` catalog in
  `terraform/stacks/cluster/images.tf`) or `nixos` (per-VM NixOS build) — no
  defaults. There are NO Ansible-built PVE templates (except NixOS) and NO
  clone: Terraform downloads the official cloud image and imports it directly
  as the VM disk. The per-node topology is NOT
  hand-written: the host role's **base slice** generates the gitignored
  `terraform/envs/<unit>/inventory.auto.tfvars` (auto-loaded by Terraform) from the PVE
  inventory (`ansible_host`, per-host `datacenter.storage.vm_disks`), so Ansible
  stays the single source for host/storage and the operator never restates it.
  On the Ansible side the VM-disk storage is `datacenter.storage.vm_disks`
  (`host_vars/<host>/main.yml`, REQUIRED, no default). VM disk storage resolves
  as `vms.<name>.scsi0.storage` > `nodes.<node>.storage` (both empty =
  error). The image catalog declares how each image is obtained: `method =
  "import"` (uncompressed qcow2 -> `disk.import_from`) or `method = "iso"`
  (`disk.file_id`, with `prepare = "xz"` | `"tar-qcow2"` done on the host, or
  `"none"` for a prebuilt NixOS image). Shared guest defaults live in the
  `vm_defaults` object: `timezone`, `ntp_servers`, `vm_mirrors` (package /
  docker_registry / github), `users` (shared iac schema: `admin.username` /
  `password` / `ssh.public_key`, `root.password` / `ssh.public_key`; empty
  `admin.username` = no admin user, empty `root.password` = no root password;
  `admin.uid`/`admin.gid` default 5000:5000 — the shared data identity,
  matching the host `uid`/`gid`; Linux cloud-init families create/update the
  admin's primary group with `gid` in `bootcmd` and create the user with that
  `primary_group` + `uid`; FreeBSD applies `uid`/`gid` in `runcmd` via `pw`
  after nuageinit creates the user; Windows cloudbase-init has no POSIX
  uid/gid and ignores them; `os = "none"` has no cloud-init at all),
  `nameserver`, `searchdomain`, `vga`, `serial0`, `node_exporter`, `upgrade_*`
  and `swap_size_gb`. Terraform does
  NOT create the `iac` automation account: each iac project provisions its own
  guest account. `sshd` is set per VM (`vms.<name>.sshd`), not as a fleet
  default: `PermitRootLogin` (`yes` | `prohibit-password` | `no`) /
  `PasswordAuthentication` / `KbdInteractiveAuthentication`. Each identity uses
  ONLY its own explicitly configured key (`users.admin.ssh.public_key` for
  admin, `users.root.ssh.public_key` for root) — there is NO admin->root
  fallback; a missing key is not installed and a `check` warns when the sshd
  policy (key-only login) is active without it. Each VM may override the other
  defaults per-VM with the same key path under `vms.<name>` (`timezone`,
  `ntp_servers`, `vm_mirrors`, `users.<role>.<field>`, `sshd.<directive>`,
  `nameserver`, `searchdomain`, `vga`, `serial0`); nested maps merge
  field-by-field so only
  the specified leaves change. `groups` / `shell` default per OS family
  (sudo/wheel; `/bin/sh` for FreeBSD). The node module renders a per-OS-family
  cloud-init user-data (`modules/node/user_data/<os>.yaml.tftpl`) that carries
  the whole first-boot bootstrap (timezone / NTP / mirror / packages /
  qemu-guest-agent / a one-time machine-id) plus users/keys/hardening; FreeBSD
  instead uses nuageinit with a
  v2 network-config. The machine-id is reset ONCE via a guard file outside
  `/var/lib/cloud`; NEVER truncate `/etc/machine-id` on every boot — an
  empty/changing machine-id makes cloud-init treat each boot as a new instance
  and re-run (clobbering `/etc/docker/daemon.json` etc.). Hardware knobs default to `machine="q35"`,
  `cpu="host"`, `net0.model="virtio"`, `scsihw="virtio-scsi-pci"`,
  `scsi0.discard="on"`, `scsi0.iothread=false`, `scsi0.ssd=false`. Per-VM backup
  jobs are declared with
  `backup = { storage, schedule?, mode?, compress?, prune-backups? }` (raw PVE
  retention keys `keep-daily`/`keep-weekly`/`keep-monthly`) and created by
  Terraform (`proxmox_backup_job`); a fleet-wide `vm_backup_defaults` (default
  `enable=false`) can auto-add every VM without an explicit `backup` block.
  Omitting both `backup` and the fleet default means no backup job.
  Terraform NEVER clones; before creating a VM it runs
  `terraform_data.image_precheck` (asserts the image storage exposes `Import` and
  the host has `qemu-img`) and, for archives, `terraform_data.image_prepare`
  (untar/convert/xz on the host, via the `iac` user, host from
  `nodes.<node>.host`). The image storage (`image_storage`, default `local`)
  must expose both `Import` and `Iso` content.
- **Dynamic Ansible guest inventory (Terraform -> Ansible bridge)**: the
  optional guest layer (`make configure`, `ansible/playbooks/vms.yml`) uses the
  executable inventory script `scripts/vm_inventory_dynamic.py` directly, with no
  generated inventory file on disk. The script reads only the non-sensitive
  Terraform output `vm_inventory` (`vmid`, `node`, `ip`, `dhcp`, `tags`), never
  the full state. A VM is opted into the guest layer by creating
  `ansible/inventory/host_vars/<pve_host>/vms/<guest>/main.yml` (the PVE host's
  `vault.yml` must exist). Runtime-managed VMs must have a static `ipconfig0.ip` — a
  DHCP VM fails inventory parsing with an actionable error rather than emitting a
  bogus `ansible_host`. `pve_host` is the PVE node name, which must match the
  Ansible inventory host alias; if they differ set
  `VMS_NODE_HOST_MAP='<node>=<host>,...'` (the Makefile passes it through to
  `make configure`). A parse failure or an empty result is an error, never a
  silent empty inventory. Unit selection comes from `VMS_UNIT_DIRS`
  (comma-separated; default `terraform/envs/pve_cluster_1`).
- **Env-per-unit with Terragrunt**: Terraform is organised as **units** — each
  independent PVE unit (a cluster, or a single node) is a directory
  `terraform/envs/<unit>/` with its **own state** (local backend under
  `envs/<unit>/state/`), driven by Terragrunt. The shared code lives once in
  `terraform/stacks/cluster/` (run AS each unit's root configuration via
  `terraform { source }`); `terraform/root.hcl` generates the per-unit
  `backend.tf` (+ the OpenTofu `encryption.auto.tofu`). The host role generates,
  per unit, `terraform/envs/<unit>/inventory.auto.tfvars` (the unit's single
  `endpoint` + its `nodes` map) — the unit name is `terraform_env`, declared in that
  cluster's `group_vars/pve_cluster_<N>/main.yml`. All VM/snippet/backup resources live in
  `terraform/stacks/cluster/modules/node`. PVE RBAC is entirely Ansible-owned
  (see `docs/ansible-pve.md` -> PVE RBAC). Adding a host to an existing unit:
  `hosts.yml` (its cluster group) +
  `host_vars/<host>/`; adding a new independent unit: add a sibling cluster group
  (`pve_cluster_<N>`) with its own `group_vars/pve_cluster_<N>/main.yml` and point
  `terraform_env` at a copy of `terraform/envs/pve_cluster_1/`
  (each unit then has its own state/backend; no HCL copy). See
  `docs/design-terraform-env-terragrunt.md` for the layout + migration.

## Power state (`started` / `onboot`)

Terraform does **not** own the VM power state; it only picks the state at
creation. Two independent knobs:

| Knob | Values | Effect |
|---|---|---|
| `onboot` | `true` / `false` | PVE `onboot`: autostart the VM when the **PVE host** boots |
| `started` | `"true"` / `"false"` / `"ignored"` (default) | state requested **at creation** (`"false"` = created stopped, `"true"`/`"ignored"` = created running). Never reconciled afterwards |

Because the resource ignores `started` after creation (a static
`ignore_changes` entry, so it applies to every VM), a VM started or stopped by
hand — in the UI or with `qm start/stop` — is left alone by `make fleet`. A
rebuild (`vmid`/image change) applies `started` again, as creation.

Use `onboot = false` + `started = "ignored"` for a VM the operator switches on
on demand (e.g. a build host): it stays off across host reboots and out of
Terraform's control.

## Tags (format-validated, free-form vocabulary)

- **Format is always validated; the vocabulary is free-form**: `vms.<name>.tags`
  may be omitted or `[]`, and every entry must be a valid PVE tag
  (`a-z0-9`, `_`, `-`, `+`, `.`; lowercase; first char not `-`; `:`/`=` are
  rejected by PVE) with no duplicates. That is the whole rule, so a tag you
  invent is **never rejected**. Validated in both `stacks/cluster/variables.tf`
  and `modules/node/variables.tf`.
- **No naming discipline is enforced**: there is no prefix knob and no tag-name
  list in Terraform or Ansible; a tag exists because a `vms.<name>.tags` entry
  declares it. The vocabulary below is a recommendation for humans filtering the
  GUI, not a constraint:

  | Dimension | Meaning | Examples |
  |---|---|---|
  | `role-<x>` | what the guest **is** (single purpose) | `role-storage`, `role-docker`, `role-dev`, `role-builder`, `role-nas`, `role-desktop` |
  | `env-<x>` | lifecycle | `env-prod`, `env-dev` |
- **One definition, no duplicate lists**: a tag exists because a
  `vms.<name>.tags` entry declares it; Terraform holds no name list, and Ansible
  and Terraform never share a hand-maintained tag table. Presentation lives in
  Ansible only (`datacenter.options.tag-style` in `host_vars/<pve-host>/main.yml`, see
  `docs/ansible-pve.md`): it colors the tags you curate and leaves every other
  tag on PVE's text-derived color, so adding a tag costs zero Ansible edits and
  forgetting a color is cosmetic, never an error.
- **Display order is alphabetical, not declarative**: PVE keeps the order it
  receives, but the Terraform provider sorts a guest's tag list before sending
  it, so the GUI always shows `env-*` before `role-*` no matter how the list is
  written in tfvars (a `tfvars` list sorted role-first still lands as
  `env-prod;role-storage`). `tag-style.ordering=config` therefore behaves like
  alphabetical here. Fixing a different order would mean renaming a dimension so
  it sorts differently — a vocabulary change, not a style setting.
- **Why not a constant marker**: tags that are identical on every guest (an
  earlier `vm_base`) and tags that restate the guest type (`host`) carry no
  information; PVE tags only exist as GUI filters, the tag view/bulk-action
  selectors, and API `?tags=` queries. Nothing in this repo keys behaviour off
  a tag: **backup selection is per-VM jobs** (`proxmox_backup_job`), RBAC is
  path/pool-based, and PVE cannot select backup guests by tag at all. So a tag
  earns its place only if it splits the fleet into groups a human filters by.
- **GUI styling is Ansible-owned**: the host role's `datacenter` slice writes
  `tag-style` into `/etc/pve/datacenter.cfg` from the per-host `datacenter.options.tag-style`
  knob (`host_vars/<pve-host>/main.yml`). `shape=full` is deliberate: a dot-only
  (`circle`) encoding cannot be read in both the light and the dark GUI theme — a dot needs
  >=3:1 contrast against `#fff` **and** against the dark UI background, which
  only a narrow mid-luminance band satisfies, while a chip carries its own
  explicit text color.

## Network

- **Primary NIC (`net0`)**: `vms.<name>.net0` is the raw PVE net0 property
  object: `model` (default `virtio`), `bridge` (default `vmbr0`), optional VLAN
  `tag` and optional `mac`.
- **Extra NICs (`net1`..`net3`)**: optional raw PVE netN objects in order
  (`model`, `bridge`, `tag`, `mac`); `mac` is optional (PVE generates one when
  omitted). Use a fixed MAC when the guest-side name must be pinned:

  ```hcl
  vms = {
    docker-01 = {
      net0 = { model = "virtio", bridge = "vmbr0", tag = 40 }
      net1 = { model = "virtio", bridge = "vmbr0", tag = 70, mac = "02:00:00:00:00:01" }
    }
  }
  ```

  The guest layer's `network` module pins the guest-side name (netplan raw
  fields `set-name`/`macaddress`) and asserts the link is up; keep it aligned
  with the Terraform entry:

  ```yaml
  modules: [network]
  network:
    extra_nics:
      - { set-name: eth1, macaddress: "02:00:00:00:00:01" }
  ```

## Provider endpoint (Ansible -> Terraform bridge)

- **Provider endpoint (bridge)**: the operator does NOT set the endpoint in
  tfvars. The host role derives each unit's single `endpoint =
  "<scheme>://<host>:<port>/"` from the inventory — the cluster leader (cluster
  mode), or the sole node (single-node unit). A domain is NOT required — TLS
  verification can be skipped (`insecure`) for the self-signed PVE cert. The
  SSH precheck host comes from `nodes.<node>.host` (`ansible_host`). The bpg
  provider resolves node SSH addresses from the API by default; an optional
  `ssh { node { name, address } }` block is only needed behind NAT / non-standard
  ports. Prefix note:
  the Terraform connection settings are `insecure` / `api_token`; we avoid a
  generic `proxmox_*` prefix because the Proxmox product line also includes
  PBS/PMG; `*_storage` = the PVE storage holding VM disks, while the PBS
  backup repository keeps the term `datastore`. The node SSH user is the fixed
  `iac` automation account (not configurable).

## Cloud-init user-data (snippet-based)

- **Cloud-init VM user-data (Terraform, snippet-based)**: users/groups/
  password/ssh-key/sshd-hardening are injected at VM creation via per-OS Go
  templates rendered as strings in
  `terraform/stacks/cluster/modules/node/locals.tf` and uploaded as a PVE snippet
  by `cloud_init.tf`, attached with `user_data_file_id`; the cloud-init drive is
  created on the VM disk storage (`vms.<name>.scsi0.storage` /
  `nodes.<node>.storage`). The config MUST set `hostname: <vm_name>` explicitly
  (custom user-data overrides the PVE-injected local-hostname). PVE raw
  `ipconfig0`/`nameserver`/`searchdomain` stay inline on the VM resource. Debian/
  Kali templates create the `admin` user (`vm_defaults.users.admin.username` /
  `password`, empty => no admin user) AND root
  (`vm_defaults.users.root.password` + the resolved root key), with
  `disable_root: false`, and apply the VM's per-VM `sshd` policy. The admin
  account uses `users.admin.uid`/`gid`: Linux cloud-init templates pre-create
  or update the admin group with `gid` in `bootcmd` and set
  `primary_group: <admin>` on the user; FreeBSD's nuageinit has no numeric
  uid/gid field, so the template's `runcmd` applies `pw groupmod/groupadd`,
  `pw usermod -u/-g`, and chowns the home directory. Windows uses Windows SIDs
  (cloudbase-init cannot set POSIX uid/gid), and `os = "none"` has no
  cloud-init. The root SSH
  login policy is `vms.<name>.sshd.PermitRootLogin` (`yes` | `prohibit-password`
  | `no`); with `no`, root's authorized key is not written and root's password,
  if any, stays console-only; with `yes`, root password login is allowed. The
  Terraform does NOT create the `iac` account — each iac project creates its own
  automation account. The `users` passwords and the root/admin keys are
  Terraform-only and fully decoupled from the PVE host's `users` in Ansible.
  The sshd policy (`PermitRootLogin` / `PasswordAuthentication` /
  `KbdInteractiveAuthentication`) is applied only when the VM has at least one
  authorized key (admin or root). This is the ONLY place VM users/hardening are
  configured — never in an image build.
  - **Per-instance `extra_runcmd`**: `vms.<name>.extra_runcmd` (optional
    `list(string)`) appends ad-hoc first-boot shell commands to the base
    template's `runcmd` **inside the same cloud-config document** (wrapped in
    `locals.tf`, using the base templates' `${extra_runcmd_yaml}` hook). It MUST NOT be a separate
    cloud-init document/MIME part: cloud-init's cross-document merge treats
    `runcmd` as **last-wins**, so a second part silently DROPS the base's
    `runcmd` (mirror write / package install / guest agent) — verified on a live
    VM. cloud-init concatenates ALL runcmd items into ONE script, so a bare
    `set -e`/`exit` in one item would abort the rest: each item is therefore
    wrapped in a SUBSHELL by the renderer (`cloud_init.tf`), a failure records
    `/run/proxmox-iac-runcmd.failed` (and stderr), and the base templates append
    a sentinel that fails the runcmd if the marker exists (isolation + visibility
    — a failing step does not block the other steps or the base setup).
    Cloud-init families only (debian/rhel/suse/arch/kali/nixos); `none` /
    `freebsd` (nuageinit) / `windows` (cloudbase-init) are rejected by a
    plan-time validation. **Idempotent guest runtime configuration belongs in
    the optional guest layer** (`make configure`, `ansible/roles/vm`, modules selected
    per VM in `host_vars/<pve-host>/vms/<guest>/main.yml`), not in
    `extra_runcmd`. The `gpu` module owns the verified NVIDIA RTX 3050
    [10de:2582] recipe on Debian (driver + nvidia-smi + nvidia-container-toolkit
    + a durable Docker runtime registration; reboot required; `--gpus all` works
    with the current Docker Engine, and `--runtime=nvidia -e
    NVIDIA_VISIBLE_DEVICES=all` remains the explicit equivalent). AMD/Intel and
    other OS/vendor examples are illustrative only.

## Secrets & state protection (Terraform / OpenTofu)

- **Secrets & state protection (Terraform / OpenTofu)**: the repo runs the same
  `terraform/` tree under either tool (`make … TF_BACKEND=terraform|tofu`).
  - **OpenTofu** gets client-side state/plan encryption from the generated
    `encryption.auto.tofu`. Because it is a `.tofu` file, OpenTofu
    loads it and **Terraform ignores it** — no conditional HCL. `terraform/root.hcl`
    generates it (in the unit's Terragrunt working copy) from the committed
    `terraform/templates/encryption.<provider>.tofu.tpl` (selected with
    `STATE_ENC=<name>`, default `pbkdf2`); the generated file is gitignored.
    The **default** provider is `pbkdf2` (local passphrase + AES-GCM,
    `enforced`); `pbkdf2-migrate` / `pbkdf2-rollback` convert state to/from
    plaintext. The passphrase lives OUTSIDE the repo
    (`~/.config/projects/proxmox-iac/state_encryption_passphrase`), created once
    by `make key` (never overwritten; back it up). **`openbao`** (remote
    self-hosted KMS via the Transit engine) is an **available but opt-in,
    non-default** alternative — `templates/encryption.openbao.tofu.tpl` plus transition
    templates (`openbao-migrate` / `openbao-rollback` /
    `pbkdf2-to-openbao` / `openbao-to-pbkdf2`), selected with `STATE_ENC=<name>`
    (`BAO_ADDR` / `BAO_TOKEN`; the OpenBao server itself is OUTSIDE this repo).
    All plaintext/PBKDF2/OpenBao transitions are verified (see
    `docs/runbooks.md`).
    **Terraform** has no client-side encryption and relies on a remote backend
    with encryption at rest. `vm_defaults.users.admin.password` and
    `vm_defaults.users.root.password` stay redacted in plan/apply output via
    `sensitive()` (display redaction only; values are plaintext in gitignored
    tfvars and state). **Passwords are hashed before reaching
    the cloud-init snippet** for cloud-init/nuageinit families:
    `modules/node/scripts/hash_password.py` computes a deterministic-salt
    SHA-512 crypt hash at plan time (needs `python3` + `openssl`) and the
    user-data uses `hashed_passwd` (cloud-init) / `passwd` (FreeBSD nuageinit) —
    the snippet does not contain the plaintext there. The Windows cloudbase-init
    template intentionally passes the admin password as plaintext; treat that
    snippet storage and state as sensitive. The plaintext remains in
    `terraform/envs/<unit>/terraform.tfvars` and state, so state encryption
    still matters.
  - **State backend is the operator's choice** (`STATE_BACKEND=local|s3`, default
    `local`; never forced). `terraform/root.hcl` generates the gitignored
    `terraform/envs/<unit>/backend.tf` (the `local` backend keeps state under the
    unit's `state/` dir); `s3` covers AWS S3 and any S3-compatible store
    via `terraform/backends/s3.tfbackend.example` (copy it without the suffix).
    Full design:
    `docs/design-secrets-state.md`.
  - **Provider locks are per tool** (`.terraform.lock.hcl.terraform` /
    `.opentofu`); the active `.terraform.lock.hcl` is gitignored and restored by
    `make restore` (`make save` records after `init`).

## Per-VM backup jobs

  - **Per-VM backup jobs are created by TERRAFORM** (`proxmox_backup_job`):
    each VM declares `backup = { storage, schedule?, mode?, compress?,
    prune-backups? }` in the `vms` map of
    `terraform/envs/<unit>/terraform.tfvars`, where `prune-backups` uses raw
    PVE retention keys `keep-daily`, `keep-weekly`, `keep-monthly`. Defaults:
    snapshot/zstd, nightly `02:00` (PVE systemd-calendar event, NOT cron), GFS
    retention (`keep-daily=7`, `keep-weekly=4`, `keep-monthly=3`).

## VM images (image import catalog)

- **VM images (Terraform image import — NO Ansible templates)**: Terraform owns
  the whole image lifecycle. The catalog is `vm_images` in
  `terraform/stacks/cluster/images.tf`; each VM selects one via `vms.<name>.image`. Supported
  OSes: Debian / Ubuntu / Rocky / Fedora / CentOS Stream / openSUSE /
  Arch / Kali / FreeBSD, plus NixOS (separate builder). `method = "import"`
  downloads an uncompressed qcow2 and imports it via `disk.import_from`; `method
  = "iso"` imports via `disk.file_id` and optionally prepares the archive on the
  host (`prepare = "xz"` for FreeBSD's `.qcow2.xz`, `"tar-qcow2"` for Kali's
  `.tar.xz`) or uses a prebuilt image (`prepare = "none"`, NixOS). The image
  storage (`image_storage`, default `local`) must expose `Import` + `Iso`
  content; PVE download-url rejects `.qcow2`/`.xz` names for iso content, so
  those files use `.img`. There is NO
  `virt-customize` / `qm template` / clone; the first-boot customization
  (timezone / NTP / mirror / packages / qemu-guest-agent / a one-time machine-id)
  from `vm_defaults` (per-VM overrides under `vms.<name>`) lives in the
  per-OS-family cloud-init user-data. The family default package list is the
  8 base tools (`wget` / `curl` / `sudo` / `vim` / `htop` / `rsync` /
  `qemu-guest-agent` / `ca-certificates`) only. Docker and its compose/builder
  CLI are operator-supplied on the VM; this project does not install or pin
  them, and the Debian cloud-init does not add a Docker repository. The RHEL and
  FreeBSD families keep their podman packages. NixOS is declarative: its image
  bakes the base tools in
  `ansible/nix-flake`, so its Terraform-side `packages` list is intentionally
  empty (ignored — NixOS packages come from the image; use the first-class
  `vms.<name>.nixos` block (described above) for per-VM packages). A per-VM
  `packages = [...]` overrides the family list. FreeBSD 15.1 uses **nuageinit** (not
  cloud-init): it needs a v2 network-config and writes the sshd hardening from
  `runcmd`; its base packages are installed with `pkg` and `qemu-guest-agent` is
  enabled (so `agent` is `true` like the other families). Never add a
  new device role/playbook for a VM OS — extend the Terraform catalog instead.
  NixOS is the only image still built by Ansible
  (`make nixos-images`, `nixos_templates.yml`): it is COMPILED with
  nixos-generators inside a **dedicated, disposable builder LXC** on the PVE
  host (`nixos.builder` knobs; the LXC template is chosen by PATTERN so no
  point-release is pinned), which keeps `/nix`, the `nixbld` users and the
  build off the hypervisor, bind-mounts `vm_image_iso_dir` (zero transfer) and
  is destroyed after the build unless `nixos.builder.keep`. Nix +
  `nixos-generators` are installed automatically INSIDE that container (no
  control-node Nix toolchain). Images land in `vm_image_iso_dir` for Terraform
  import. TWO modes: the **shared fallback**
  (`vms.<name>.image = "nixos-generic"`, one image from the `nixos.templates`
  shared flake output) and a **dedicated per-VM image** declared with the
  first-class `vms.<name>.nixos = { packages }` block (image
  `<name>.img`, built from the generated bridge
  `ansible/nix-flake/generated/vms.json`, which `make nixos-sync` writes
  from `terraform console`). Each VM MUST set EXACTLY ONE of
  `vms.<name>.image` / `vms.<name>.nixos` (validated). The flake ref MUST be a
  local `path:` ref (the generated bridge is gitignored, so a git-based ref
  cannot see it); the playbook copies the shipped flake (`ansible/nix-flake`,
  nixpkgs pinned to `nixos-unstable`) into the container and builds
  `path:/root/nix-flake/nix-flake#<attr>`
  (`nixos.templates[].attr`, default `template`; the bare name under
  `nixosConfigurations`). No sshd hardening / users / password
  in any image — those belong to the Terraform cloud-init user-data at VM
  creation.

## Guest metrics, upgrade policy, swap, console

- **VM node_exporter (prometheus-node-exporter)**: installed + enabled by
  default in every cloud-init VM (debian / kali / rhel / suse / arch / freebsd)
  from the per-OS cloud-init user-data; NixOS bakes it declaratively into the
  image (`services.prometheus.exporters.node.enable`, fed through the same
  generated bridge). Controlled by `vm_defaults.node_exporter` (default
  **true**) with a per-VM `vms.<name>.node_exporter` override; `false` omits the
  cloud-init block entirely (nothing installed, no service). `os = "none"`
  (TrueNAS/OpenWrt) and `windows` are skipped (no cloud-init). FreeBSD installs
  the port origin **`sysutils/node_exporter`**; the service is
  `node_exporter`. The Debian/Kali first boot also enables the collectors the
  central Grafana node-exporter dashboard reads (interrupts, processes,
  qdisc/softnet, sysctl/sockstat and the whole `tcpstat` row) — the package
  ships them disabled — and the guest upgrade-policy script carries every
  non-textfile flag through when it rewrites the textfile arg. The PVE
  host's own node_exporter stays Ansible-owned (`monitoring.node_exporter.enable`). The
  NixOS image **pins node_exporter's single listen address** to the VM's static
  address (the `ipconfig0.ip` source of truth, carried through the generated
  Terraform→Nix bridge as `ip`): no `0.0.0.0` listener. A DHCP VM has nothing to
  pin and keeps nixpkgs' `0.0.0.0` default, as does the shared fallback image
  (one image serves every VM, so its address is unknown at build time) — declare a
  first-class `nixos` block for a per-VM image. The cloud-init families install
  the distro package and keep its default listen address (all interfaces). GPU
  metrics are NOT node_exporter's job and are out of scope here — the external
  container-stack project owns any GPU exporter container.
- **Guest OS upgrade policy (`unattended-upgrades`-class + node_exporter metrics)**:
  `vm_defaults.upgrade_policy` (per-VM `vms.<name>.upgrade_policy`) selects
  `off` (default; nothing installed), `notify` (install the checker + write
  metrics, never apply/reboot), `upgrade` (also auto-apply SECURITY updates
  excluding the blacklist, never reboot) or `upgrade-reboot` (also reboot when
  required). `vm_defaults.upgrade_time` (per-VM override) is the preferred
  upgrade/reboot window (`HH:MM`, default `03:00`). `vm_defaults.upgrade_blacklist`
  (per-VM override) is a list of package-name regexes (default
  docker/containerd/runc/kernel/nvidia) excluded from auto-apply AND counted
  separately so the operator still sees the pending manual items. Implemented
  per family: debian/kali (`unattended-upgrades`), rhel (`dnf-automatic`),
  suse (zypper patch timer), arch (full `pacman -Syu` timer — rolling, no
  security subset), freebsd (`freebsd-update cron` + `pkg upgrade`), nixos
  (declarative `system.autoUpgrade`, rendered into the image via the generated
  bridge). `os = "none"` / `windows` must stay `off` (validated loudly). Each
  guest writes `node_os_upgrades_pending`, `node_os_upgrades_excluded`,
  `node_os_security_upgrades`, `node_os_reboot_required` to the node_exporter
  textfile dir; `notify` never applies. The alarm rules / scrape targets live in
  the external container-stack project (file_sd). NOTE (apt): Debian 13's
  `mirror+file://` sources make `apt list --upgradable` show "unknown" (suite
  lost), so the apt script derives the security count from the built-in
  node_exporter `apt` collector (`apt_upgrades_pending{origin=~".*security.*"}`),
  which still knows the origin (see docs/runbooks.md). The apt `needrestart` is
  pinned to list-only
  (`$nrconf{restart} = 'l'`) so an interactive apt run never restarts the
  container runtime.
- **Guest swap (`swap_size_gb`)**: `vm_defaults.swap_size_gb` (per-VM
  `vms.<name>.swap_size_gb`) sets the guest swap size in GiB (default `0` =
  disabled). PVE has NO swap field for KVM VMs (the WebUI "Swap" applies to LXC
  containers only), so swap is a guest-side `/swapfile` created at first boot:
  a POSIX `dd`-backed swapfile + `/etc/fstab` entry for the cloud-init families
  (debian/kali/rhel/suse/arch), a `md(4)` vnode swapfile for freebsd
  (nuageinit), and a declarative NixOS `swapDevices` entry rendered into the
  per-VM image via the generated bridge (`gen_vms.py` + `flake.nix`). `chattr +C`
  keeps it btrfs-safe. `os = "none"` / `windows` must stay `0` (validated
  loudly). Like every other first-boot knob, it only runs on a fresh VM; an
  ALREADY-RUNNING VM keeps whatever swap it had (create/edit the swapfile in the
  guest, or re-run cloud-init). Memory (`memory`) is separate and takes
  effect on the next VM reboot. `balloon` adds the balloon device
  with that minimum (PVE `balloon`; omitted/0 = no balloon) and uses PVE's
  default `shares` weight for auto-ballooning, so the host can reclaim guest
  memory under pressure; the device also becomes active on the next reboot. A
  floor equal to `memory` keeps the balloon device (PVE then reports the
  guest's real memory usage instead of the KVM RSS) while disabling reclaim —
  the right setting for guests whose working set does not fit a smaller floor,
  such as a container host with a large ZFS ARC or a build host mid-build.
- **VM console (noVNC / xterm.js / SPICE)**: raw PVE display/serial keys,
  set per VM (`vm_defaults.vga` / `vm_defaults.serial0` + per-VM
  `vms.<name>.vga` / `vms.<name>.serial0`). `vga = "std"` (default) is
  **noVNC**; `vga = "qxl"` selects **SPICE** — noVNC and SPICE are mutually
  exclusive. `serial0 = "socket"` enables the serial device for **xterm.js**,
  independent of the display; `serial0 = ""` disables it. `serial0` defaults to
  `"socket"` for OS families with a serial console and `""` for `windows`
  (whose client OS has no usable interactive serial console). noVNC is built
  into PVE and needs only the VGA display. The image-import model does not bake
  `spice-vdagent`; install it in the guest if you need GUI clipboard / dynamic
  resolution (SPICE audio is added automatically). The NixOS flake keeps
  `console=ttyS0` plus `getty@tty1`/`serial-getty@ttyS0` (both
  `Restart=always`) so both consoles are usable. The serial line is
  **single-client**: a leftover `qm terminal` (Ctrl+O to exit) or a second
  serial viewer blocks xterm.js.
