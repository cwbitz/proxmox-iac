# AGENTS.md

Guidelines for AI coding agents working in this repository.

## Commit Policy (Mandatory)

- **NEVER commit automatically.** Do not run `git add` / `git commit` / `git push`
  (or amend/rebase/force-push) unless the user explicitly asks you to.
- After finishing every code change, **stop and present the change for review**:
  - summarize what was modified and why
  - show `git diff` / `git status` so the user can review
- Wait for the user's explicit approval before committing.
- If a previous commit needs fixing, create a new commit; do not amend without asking.

## Workflow

1. Make changes.
2. Run available validation (e.g. `terraform fmt` / `terraform validate`, Ansible
   `--syntax-check` / `ansible-lint`).
3. Stop and report the diff for review — do not commit.

## Language Convention

- All source files, comments, and markdown docs must be **English**.
- Exception: only `README.md` (English) and `README-zh.md` (Chinese) are the
  bilingual README pair.

## Device Management Conventions (Mandatory)

These conventions exist so that future additions of managed devices — especially
bare metal machines — stay consistent. Extend this section whenever a new
converged convention is decided.

- **One playbook per managed device** (`pve.yml`, `pbs.yml`, `openwrt.yml`,
  `vm.yml`) — the managed host is the smallest unit. **NO numeric prefixes**
  and no function-split playbooks: a device's full configuration (users,
  baseline, upgrade, NUT, PBS, backup) runs in its single playbook; the
  device role's internal slices are selected with **tags** (umbrella
  `--tags baseline` runs the whole baseline; per-concern tags like
  `--tags repo` / `--tags nag` / `--tags nut` target one slice). New device
  types add one playbook + one role.
- **site.yml** imports playbooks in execution order and is the **single source
  of execution order**; filenames are never numbered so inserting a new phase
  never requires renaming existing playbooks.
- **Roles are organized by device** ("device-as-role"): one folder per device
  (`pve`, `pbs`, `openwrt`, `vm`), each a single role whose `tasks/main.yml`
  dispatches per-function task files via **static `import_tasks` + tags**
  (tag inheritance). Cross-device shared logic lives in the **single `common`
  role** — do NOT create per-device nested `common` roles or split `common`
  further; device-specific shared logic already lives as task files inside
  each device role. `common` is reused with `include_role`/`import_role`.
  Role variables are prefixed with the device name (`pve_*`, `openwrt_*`,
  `vm_*`, `common_*`).
- **`common` role task files are selected with `tasks_from`**:
  `include_role: { name: common, tasks_from: users | pbs | sshd_harden }`.
  Nothing runs unless explicitly invoked (no implicit full-call).
- **Standard users**: every standard-Linux managed host gets the `ansible`
  automation user (always, key-only, NOPASSWD sudo) and, when
  `common_admin_user` is set, an admin user (password sudo). Appliance OSes
  (OpenWrt, TrueNAS, HAOS) do NOT get these users.
  User-facing per-host values (`common_admin_user`, `ansible_pubkey_file`,
  `user_pubkey_file`, `common_sshd_harden`) are consolidated in
  `inventory/host_vars/<host>/main.yml` (operator-maintained; see the example);
  role defaults must NOT hardcode user paths/values.
  **Terraform-managed VMs do NOT get per-host `host_vars/<vm>/main.yml`** —
  they are configured identically via **group vars** on their role group
  (e.g. `group_vars/<role>/vars.yml`); only unique bare-metal hosts (PVE,
  PBS) need a per-host `main.yml`. Every host still gets its auto-generated
  `host_vars/<host>/vault_secrets.yml` from ensure_secrets.
- **Reusable secrets (`common/tasks/ensure_secrets.yml`)**: parameterized
  secret provisioning (shared `all/vault.yml` or per-host
  `host_vars/<host>/vault_secrets.yml`); generates missing secrets with
  openssl on the control node, never rotates existing values, and prints
  generated secrets at run end.
- **First-run root connection**: the first `pve.yml` run connects as `root`
  with EITHER `ansible_password` or `ansible_ssh_private_key_file`
  (operator's choice; the role's `preflight.yml` asserts at least one).
  Subsequent runs use the `ansible` user. The project does NOT preset
  `PermitRootLogin`; sshd hardening (`PasswordAuthentication no` +
  `PermitRootLogin prohibit-password`) is applied only when the effective
  value differs.
- **Adding a managed device**:
  - Terraform-managed VMs: add an entry to the `vms` map in
    `terraform/environments/<env>/terraform.tfvars` (IPAM is the source of
    truth); the inventory is re-rendered on `tf-apply`. Each VM may declare
    `hypervisor` (default `"pve"`, extension point for future hypervisors) and
    an optional `backup = { storage, schedule?, keep_* }` block (drives one
    PVE backup job per VM via the `vm` role). VMs land **only** in their
    functional role group (`groups`/`role` in tfvars) — there is **no
    catch-all `[vms]` group**; `[vm_baseline:children]` is the union of all VM
    role groups so the `vm` playbook still reaches every VM.
  - Bare metal machines: add them to the static inventory **explicitly** in
    `ansible/inventory/bare_metal.yml`; never invent implicit groups or
    default hosts. If unspecified, defaults are "none".
  - Appliance OSes that cannot be apt-managed (Home Assistant OS, TrueNAS
    Core/SCALE, ...) must **NOT** be forced into apt-based groups or roles.
    Manage them via their own UI/API and document them as self-managed
    consumers instead.
- **VM baseline (`vm` role)**: dispatches per **OS family** via
  `install_<family>.yml` task files (`install_debian.yml`, `install_archlinux.yml`)
  — adding an OS = add one task file + extend the support assert. Shared
  concerns (users, sshd) come from the `common` role. node-exporter is
  **host-installed on every node by default** (`vm_install_node_exporter: true`,
  incl. the Docker host); the container stack provides container-level metrics
  via its own Alloy + Docker socket proxy and must NOT expect a node_exporter
  container.
- **Automation paths** are named end-to-end flows, one Make target each
  (`pve-day0`, `vm-fleet`, `ans-backup-prune`, `deploy-all`), documented in
  docs/runbooks.md -> Automation Paths. PVE-host and VM lifecycles are
  decoupled: the PVE host phase (Ansible: baseline + PBS storage) never deals
  with VMs; each VM carries its own create → init → per-VM backup-job chain.
- **PVE RBAC (pve role baseline slice)**: the standard PAM users created by the
  `common` role get PVE Web/API roles via `pvesh` (user metadata + ACL at `/`):
  `ansible@pam` -> **PVEAdmin** (automation: VMs/storage, cannot touch
  user/ACL/realm or host system config), `<common_admin_user>@pam` ->
  **Administrator** (operator daily-driver) when set. pvesh never creates PAM
  users (OS-layer, `common` role does).
- **PVE online upgrade (pve role upgrade slice)**: guarded dist-upgrade
  (fresh-install guard) + kernel-change reboot; once the newest kernel is
  booted it also purges Proxmox kernels older than the running one
  (`pve_upgrade_remove_old_kernels`).
- **PVE host networking (pve role baseline slice)**: every `vmbr*` bridge is
  made VLAN-aware (re-rendered idempotently). Applying is intentionally left
  to the operator — `ifreload -a` from the console or at reboot — NEVER
  reloading the management bridge mid-play (that would drop the SSH session).
- **PCIe/GPU passthrough (pve role passthrough slice, opt-in)**: BIOS
  prerequisites (vmx/svm CPU virt + `/sys/kernel/iommu_groups` + dmesg
  DMAR/AMD-Vi) are detected BEFORE any change; if missing it **warns and
  skips** the whole setup (no kernel cmdline / VFIO changes). Targets:
  **TrueNAS SCALE VM (HBA passthrough) manages all ZFS** — the PVE host does
  NOT run ZFS/ZED, and no ZFS module is added; the **docker-host VM gets the
  GPU**. Device->VM assignment happens at the VM layer, not in this slice.
- **Deferred PVE features (extension interface reserved, NOT implemented)**:
  cluster / multi-node / corosync / Ceph / HA groups / watchdog (IPMI/NMI).
  `pve/tasks/main.yml` documents the reserved tags and the add-one-import wiring
  so they can be introduced later without restructuring. ZFS is intentionally
  NOT managed on the PVE host (TrueNAS SCALE owns it via passthrough).
- **NUT (power)**: single-UPS master-slave model. Only the PVE host runs the
  `pve` role's **nut** slice (netserver). NUT slaves are **self-managed** on
  their own devices (HAOS integration, TrueNAS UI/API, manual RPi config) and
  connect to the master over TCP 3493 with the low-privilege `slave` account
  defined in `upsd.users`. The shared `nut_slave_password` is auto-generated,
  stored in the encrypted vault, and printed at the end of the run so operators
  can distribute it to slaves.
- **Secrets**: project secrets are committed as **encrypted** ansible-vault
  files; the vault password stays OUTSIDE the repo at
  `~/.config/projects/homelab-iac/vault_pass`. Auto-generated secrets (e.g.
  NUT passwords) are written by the role on the controller, accumulated in a
  `generated_secrets` fact, and printed in a unified summary at the end of the
  run.
- **Debian base apt mirror (common role `apt_mirror` slice)**: every
  apt-managed Debian host (PVE, Debian VMs, bare-metal PBS) redirects its
  **Debian archive** sources (deb.debian.org / security.debian.org, one-line
  and deb822) to a CN mirror — TUNA by default (`apt_mirror_provider: tuna`
  in `group_vars/all/vars.yml`), selectable `ustc` or a custom
  `apt_mirror_base_url`. Only the standard Debian repos are rewritten;
  Proxmox repositories (enterprise / no-subscription) are NEVER redirected.
  Opt out with `apt_mirror_enabled: false`. The slice is invoked by the
  `pve` baseline (repo), `vm` Debian install, and `pbs` role before any apt
  operation.
- **PVE apt sources**: repository configuration (enterprise removal +
  no-subscription enable) is owned by the **`pve` role's baseline slice**,
  which also provides `proxmox-backup-server` from the `pve-no-subscription`
  repo — so the `pve` role's pbs slice installs PBS without adding a separate
  PBS repository or key.
- **PBS (backup)**: Proxmox Backup Server is deployed in two modes:
  - **`pve` role (pbs slice)** — `apt install proxmox-backup-server` on the PVE
    host (playbook `pve.yml`, hosts `pve`).
  - **`pbs` role** — a dedicated bare metal machine from the PBS ISO (playbook
    `pbs.yml`, hosts `pbs`, defined in `bare_metal.yml`).
  - Both delegate the datastore/mount/service logic to the shared **`common`**
    role (single source of truth).
  - PBS runs **only** when `pbs_datastore_device` is explicitly set; otherwise
    it skips. Default datastore path is
    `/mnt/pbs_datastore`; mounts use `defaults,noatime,nofail`. Repositories
    should live on a dedicated internal disk or external PSSD — never on the
    system disk by default.
  - Both modes can run **simultaneously** (different host groups) so different
    backup jobs can target different repositories.
  - The dedicated **`backup@pbs`** user (DatastoreBackup ACL on the
    datastore) is created by the `common` role; its password is auto-generated
    into `all/vault.yml` (`pbs_backup_password`) and printed at run end.
  - **PVE-side storage registration is Ansible** (pve role pbs slice): one
    entry per repository in `group_vars/pve/vars.yml`
    (`pve_pbs_storage_entries`: `id`/`server`/`datastore`/`fingerprint`).
    The password comes from the vault (`pbs_backup_password`), the username
    defaults to `backup@pbs`; no tfvars mirroring.
  - **Per-VM backup jobs are created by the `vm` role** (atomic with the VM's
    init, delegated to the PVE host): each VM declares `backup = { storage,
    schedule?, keep_daily?, keep_weekly?, keep_monthly? }` in the `vms` map of
    `terraform.tfvars`, which is rendered into the inventory as `vm_backup_*`
    host vars. Defaults: snapshot/zstd, nightly `0 2 * * *`, GFS retention
    (`keep_daily=7`, `keep_weekly=4`, `keep_monthly=3`). The `pve` role's
    `backup` tag only **prunes** orphaned jobs (`make ans-backup-prune`).

## Roadmap / Future Work (decided, not yet implemented)

- **Container stacks on Docker host VMs — ownership split**: Terraform owns
  the **clean node** (VM lifecycle, static IP, cloud-init, guest agent); the
  Docker container stack (networks, volumes, images, compose files,
  config/secrets) is deployed by Ansible (`community.docker.docker_compose`)
  or the external project `ansible-docker-stack-deployer` — NOT by adding
  per-container Terraform resources.
- **NetBox sync (Direction A — one-way from tfvars)**: decision made. Keep
  `terraform.tfvars` as the single source of truth (IPAM). When a NetBox
  instance exists (future, running inside the container stack), Terraform
  writes IPAM/DCIM objects **one-way** into NetBox
  (`netbox-community/netbox` provider) from the same `vms` map. Ordering in
  `deploy-all`: tf-apply (creates VMs) → Ansible deploys NetBox → second
  Terraform pass syncs NetBox objects. DNS record sync is covered by the
  "DNS authoritative layer" item below. Direction B (NetBox as the actual
  source of truth driving tfvars/inventory) is explicitly deferred for now.
- **DNS authoritative layer (options pending decision)**: the OpenWrt
  dnsmasq and AdGuard Home forwarders do NOT support RFC 2136 dynamic
  updates, so "DNS records as code" requires an authoritative node. Two
  candidate options, NOT yet decided:
  - **Option A — RFC 2136**: run **Bind9/NSD** as the authoritative `.lan`
    master (in the container stack); dnsmasq/AdGuard become pure forwarders;
    Terraform manages records via `panubo/dns` / `hashicorp/dns`
    (RFC 2136 + TSIG, incl. PTR).
  - **Option B — REST**: run **PowerDNS** (authoritative) and manage zones
    and records via `pan-net/powerdns` (REST, auto-PTR via `set_ptr`).
  - Either way, AdGuard Home keeps its own REST API / Ansible management for
    its rewrites. Decide when NetBox sync is implemented.
- **PBS provider migration (TODO)**: evaluate moving PBS-side object
  management from Ansible CLI to a community PBS provider (`yavasura/pbs`):
  migrate **`pbs_user` (`backup@pbs`) + `pbs_acl` (DatastoreBackup)**
  first (non-destructive), optionally `pbs_datastore` registration. Keep
  OS-level work (datastore device mount/fstab, systemd services) and the
  PVE-side per-VM backup jobs in Ansible. Ordering stays "Ansible (mount +
  services + PVE storage registration) → Terraform"; the vault→Terraform
  password flow must be solved. Adopt only after the NetBox two-pass
  Terraform flow works.
