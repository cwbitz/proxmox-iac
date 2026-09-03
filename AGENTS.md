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

- **Playbook naming**: `<machine-prefix>-<function>.yml` — **NO numeric prefix**.
  The prefix is the bare metal machine the playbook acts on:
  - `pve-` → the PVE hypervisor, or VMs running on it
  - `openwrt-` → the OpenWrt router
  - other prefixes as new device types appear (e.g. switches, storage)
- **site.yml** imports playbooks in execution order and is the **single source
  of execution order**; filenames are never numbered so inserting a new phase
  never requires renaming existing playbooks.
- **Roles are organized by device** ("device-as-role"): one folder per device
  (`pve`, `pbs`, `openwrt`, `vm`), each a single role whose `tasks/main.yml`
  dispatches per-function task files via **static `import_tasks` + tags**
  (tag inheritance). Cross-device shared logic lives in the `common` role and
  is reused with `include_role`/`import_role`. Role variables are prefixed
  with the device name (`pve_*`, `openwrt_*`, `vm_*`, `common_*`).
- **Adding a managed device**:
  - Terraform-managed VMs: add an entry to the `vms` map in
    `terraform/environments/<env>/terraform.tfvars` (IPAM is the source of
    truth); the inventory is re-rendered on `tf-apply`.
  - Bare metal machines: add them to the static inventory **explicitly** in
    `ansible/inventory/bare_metal.yml`; never invent implicit groups or
    default hosts. If unspecified, defaults are "none".
  - Appliance OSes that cannot be apt-managed (Home Assistant OS, TrueNAS
    Core/SCALE, ...) must **NOT** be forced into apt-based groups or roles.
    Manage them via their own UI/API and document them as self-managed
    consumers instead.
- **NUT (power)**: single-UPS master-slave model. Only the PVE host runs the
  `pve` role's **nut** slice (netserver). NUT slaves are **self-managed** on
  their own devices (HAOS integration, TrueNAS UI/API, manual RPi config) and
  connect to the master over TCP 3493 with the low-privilege `slave` account
  defined in `upsd.users`. The shared `nut_slave_password` is auto-generated,
  stored in the encrypted vault, and printed at the end of the run so operators
  can distribute it to slaves.
- **Secrets**: project secrets are committed as **encrypted** ansible-vault
  files (Option A); the vault password stays OUTSIDE the repo at
  `~/.config/projects/homelab-iac/vault_pass`. Auto-generated secrets (e.g.
  NUT passwords) are written by the role on the controller, accumulated in a
  `generated_secrets` fact, and printed in a unified summary at the end of the
  run.
- **PVE apt sources**: repository configuration (enterprise removal +
  no-subscription enable) is owned by the **`pve` role's bootstrap slice**,
  which also provides `proxmox-backup-server` from the `pve-no-subscription`
  repo — so the `pve` role's pbs slice installs PBS without adding a separate
  PBS repository or key.
- **PBS (backup)**: Proxmox Backup Server is deployed in two modes:
  - **`pve` role (pbs slice)** — `apt install proxmox-backup-server` on the PVE
    host (playbook `pve-pbs.yml`, hosts `pve`).
  - **`pbs` role** — a dedicated bare metal machine from the PBS ISO (playbook
    `pbs-standalone.yml`, hosts `pbs`, defined in `bare_metal.yml`).
  - Both delegate the datastore/mount/service logic to the shared **`common`**
    role (single source of truth).
  - PBS runs **only** when `pbs_datastore_device` is explicitly set
    (criterion A); otherwise it skips. Default datastore path is
    `/mnt/pbs_datastore`; mounts use `defaults,noatime,nofail`. Repositories
    should live on a dedicated internal disk or external PSSD — never on the
    system disk by default.
  - Both modes can run **simultaneously** (different host groups) so different
    backup jobs can target different repositories.
  - The dedicated **`pbs-backup@pbs`** user (DatastoreBackup ACL on the
    datastore) is created by the `common` role; its password is auto-generated
    into `all/vault.yml` (`pbs_backup_password`) and printed at run end.
  - **PVE-side storage registration is declarative (Terraform)**: one
    `proxmox_storage_pbs` resource per entry from the `pbs_storage_entries`
    tfvars list. The password must mirror the vault `pbs_backup_password`;
    the fingerprint comes from each PBS dashboard.
  - **Backup jobs are managed by Ansible** (`pve` role's backup slice,
    `pvesh create /cluster/backup`): `pbs_backup_jobs` list in
    `group_vars/pve/vars.yml`. Defaults: all VMs, nightly `0 2 * * *`,
    snapshot/zstd, GFS retention (`keep_daily=7`, `keep_weekly=4`,
    `keep_monthly=3`).