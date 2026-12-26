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

## Commit Messages & Releases (Mandatory)

Commits must follow **Conventional Commits**; release-please derives the next
SemVer version and the CHANGELOG from them. Config lives in
`release-please-config.json` + `.release-please-manifest.json`; the current
version is `VERSION` (bootstrapped at `0.1.0`).

- Format: `<type>(<scope>)?: <description>`; types: `feat`, `fix`, `chore`,
  `docs`, `refactor`, `test`, `ci`, `build`, `perf`.
- Version mapping: `fix:` → patch; `feat:` → minor; `feat!:` /
  `BREAKING CHANGE:` → major (while `<1.0.0`, breaking bumps the minor, per
  `bump-minor-pre-major`). Renovate's `chore(deps):` commits map to patch.
- Release flow: merges to `main` → release-please opens/updates a **release PR**
  (version + `CHANGELOG.md`) → merge it **only after the required CI checks pass**
  (branch protection; `ci` runs on every PR) → release-please tags `vX.Y.Z` and
  creates the GitHub Release (workflow runs on `main` pushes only).
- `VERSION`, the manifest, and `CHANGELOG.md` are owned by release-please; only
  edit them manually to bootstrap. The first release is bootstrapped as
  `v0.1.0` (`initial-version: "0.1.0"` + an empty `.release-please-manifest.json`);
  once released, the manifest records `{".": "0.1.0"}` (it now does).
- release-please authenticates with a **three-level token fallback** (first
  configured wins): GitHub App (`secrets.RELEASE_PLEASE_APP_ID` +
  `secrets.RELEASE_PLEASE_APP_PRIVATE_KEY`, via `actions/create-github-app-token`)
  → PAT (`secrets.RELEASE_PLEASE_TOKEN`) → `secrets.GITHUB_TOKEN`. A
  non-`GITHUB_TOKEN` (App or PAT) is REQUIRED in practice: `GITHUB_TOKEN`-authored
  events do not recurse, so the release PR would not trigger the `ci` workflow and
  branch protection's required checks would never run. `secrets` cannot be used in
  a step `if`, so the App ID is surfaced through a job-level `env` to gate the
  optional App-token step.

## Workflow

1. Make changes.
2. Run available validation: `make lint` (Ansible `--syntax-check` +
   `ansible-lint`, yamllint, `scripts/audit_example_knobs.py` which keeps
   `ansible/inventory/host_vars/example/main.yml` carrying every declared
   per-host knob, `scripts/audit_tfvars.py` which keeps
   `terraform/envs/*/terraform.tfvars.example` covering every declared operator
   variable, `scripts/check_host_keys.py`, `scripts/check_repo_privacy.py`
   (rejects tracked local-only trees, credential files, real addresses or host
   names; project constants go in `.privacy-allowlist`),
   `scripts/check_script_modes.py` and `gitleaks dir . --config .gitleaks.toml`),
   `make test` (the helper unit suite), and `terraform fmt` / `terraform validate`.
3. Stop and report the diff for review — do not commit.

## Language Convention

- All source files, comments, and markdown docs are **English** (a single
  `README.md`; no translated copies).

## Project Scope (Mandatory)

This project manages EXACTLY TWO layers:

1. **PVE hypervisor host** (bare metal, `ansible/inventory/hosts.yml` under
   `all_clusters`) —
   the only Ansible-managed device. Playbooks `bootstrap.yml` (probe + `iac` account) and `site.yml` (static `iac` connection), role `host`.
2. **VMs on that host** (created by Terraform) — hardware, disks, cloud-init
   payload and lifecycle are owned by Terraform. An OPTIONAL Ansible guest layer
   (`ansible/playbooks/vms.yml`, `scripts/vm_inventory_dynamic.py`, role
   `vm` (modules under `roles/vm/tasks/<module>/`)) owns only idempotent
   post-boot runtime config (modules `network`, `zfs`, `samba`, `exporters`,
   `houston`, `gpu`, `honk`) over SSH as the `iac` account. The VM inventory is dynamic: `scripts/vm_inventory_dynamic.py`
   reads Terraform output `vm_inventory` on demand and stays address-only;
   `inventory/group_vars/vms/main.yml` carries the shared guest identity and
   reuses the PVE host's `users.iac.ssh.private_key`. cloud-init injects the
   operator user at creation; guest config that must change without a rebuild
   belongs in the guest layer, never in `extra_runcmd`.

All other physical devices (bare-metal PBS, OpenWrt, TrueNAS, HAOS, RPi, ...)
are **out of scope** and managed in their own separate projects. Do NOT add
new device roles/playbooks to this repo.


## Conventions (Mandatory)

Shared contracts for both tool domains. Per-topic detail lives in `docs/`
(see `## Detailed documentation` at the end); keep the two in sync.

### Variable ownership & generated bridges

- **Variable naming across the two tool domains**: Ansible (`inventory/`) and
  Terraform (`terraform/envs/<unit>/terraform.tfvars`) are separate namespaces that never share a
  **hand-maintained** file. Ansible variables are named naturally **without a
  blanket `pve_` prefix** (the role only manages the PVE host, so there is no
  in-domain collision); prefix only to avoid a real collision with a Terraform
  variable name. Terraform's VM-fleet shared defaults live in the `vm_defaults`
  object (guest identities and sshd policy in its `users` / `sshd` nested
  maps); its PVE connection settings are `insecure`, `api_token`, `endpoint`
  and `nodes` (no `proxmox_*`/`pve_*` prefix).
- **Operator schema mirrors raw upstream PVE field names/tree**: PVE-backed
  operator keys use the actual PVE API / `/etc/pve` / pvesh config field names
  and hierarchy — never collection/module aliases or flattened project names.
  Examples: PVE datacenter (`datacenter.options.{console,keyboard,tag-style.color-map}`,
  `datacenter.permissions.users.<id>.{userid,enable,acl}`,
  `datacenter.resource_mappings.pci`/`usb` with `id`/`map.id`/`map.path`,
  `datacenter.storage.vm_disks`), Web UI (`webui.{language,theme}`), OS users
  (`users.<id>.ssh`, `uid`/`gid`/`groups`, `users.admin.username`), host system
  (`system.timezone`, `system.sshd.{PermitRootLogin,PasswordAuthentication,KbdInteractiveAuthentication}`,
  `system.apt.{debian.uri,pve-enterprise.enable,pve-no-subscription.enable,pbs-no-subscription.enable}`,
  `system.subscription_nag`, `system.packages`, `system.upgrade.*`,
  `system.kernel.{iommu,kvm}`), host network (`host_network.interfaces` with
  `iface`, `bridge-ports`, `bridge-vlan-aware`, `bridge-vids`, `address`,
  `gateway`, `vlan-raw-device`, `vlan-id`), NUT (`nut.driver`, `port`, `desc`,
  `ups`, `default.battery.charge.low`, `override.battery.charge.low`),
  monitoring (`monitoring.node_exporter.enable`, `monitoring.pve_exporter.enable`),
  PBS (`pbs.datastore.{device_id,path,fs,format,format_force,gc-schedule}`,
  `pbs.verification.{id,schedule,outdated-after}`), NixOS images
  (`nixos.templates`, `nixos.builder.*`), and VM config (`vmid`,
  `node`, `cores`, `memory`, `balloon`, `scsihw`, `scsi0`, `net0`..`net3`,
  `ostype`, `ipconfig0`, `nameserver`, `searchdomain`, `bios`, `machine`, `cpu`,
  `agent`, `onboot`, `startup`, `tags`, `vga`, `serial0`, `tpmstate0`). Guest
  cloud-init identities follow the shared iac `users` schema under
  `vm_defaults.users` (`admin.username`/`password`/`ssh.public_key` plus
  `uid`/`gid`/`groups`/`shell`, `root.password`/`ssh.public_key`). Terraform
  does not create the `iac` account; each iac project provisions its own. Each
  VM sets its own `sshd` (`PermitRootLogin` `yes`/`prohibit-password`/`no`,
  `PasswordAuthentication`, `KbdInteractiveAuthentication`) and may override
  other defaults under `vms.<name>`. Internal role/stack adapters may translate
  these to provider/module arguments. Keep only structural/project-only
  containers, enable gates, cross-resource derivations and project controls
  outside that rule (e.g. `vm_defaults`,
  `vm_backup_defaults`, `image`/`nixos`, `backup`, VM `upgrade_*`,
  VM `node_exporter`, `swap_size_gb`, `extra_runcmd`, `secure_boot`, `passthrough`,
  `hostpci`, guest module `modules`), and document every extension in
  `docs/ansible-pve.md` / `docs/terraform-vms.md`.

- **Cross-domain data exchange (generated bridge, MANDATORY)**: derived data may
  cross the Ansible <-> Terraform boundary ONLY through a **generated bridge**: a
  file produced idempotently from a single source of truth by its owning tool,
  labeled generated, gitignored, never hand-edited, and consumed (not authored)
  by the other domain. Each bridge documents its source and direction.
  Existing bridges: Ansible -> Terraform per unit
  `terraform/envs/<unit>/{inventory,ansible}.auto.tfvars` +
  `terraform/envs/<unit>/passthrough.auto.tfvars.json` (the inventory bridge
  carries the unit's single `endpoint` + `nodes`); Terraform
  -> build bridge `terraform console` (JSON of per-VM NixOS settings) ->
  generated Nix under `ansible/nix-flake/generated/` for the per-VM NixOS
  images; Terraform -> Ansible bridge `vm_inventory` output (name/vmid/node/IP/
  DHCP/tags, non-sensitive) -> dynamic inventory script
  `scripts/vm_inventory_dynamic.py` (per-guest
  `host_vars/<pve-host>/vms/<guest>/main.yml` presence opts a VM into the guest
  layer). Validate references at plan/build time and keep a raw escape hatch.

### Variable placement (`defaults/` vs `vars/`, operator knobs)

- **Role `defaults/` vs `vars/` (placement convention)**: `roles/host/defaults/main.yml`
  holds ONLY fallback values for **operator knobs** (`nut_listen_ips`,
  `nut_config_group`); UID/GID defaults are inline in the role tasks and the
  structured per-domain defaults live in `group_vars/all/<domain>.yml`.
  **Role-internal constants /
  derived values** live in `roles/host/vars/main.yml` and are never
  operator-overridable: static presets / deployment-independent lookup tables
  (`package_repo_profiles`,
  `vm_image_iso_dir`, `pbs_supported_fs`, `pbs_mkfs_tool_packages`,
  `pbs_services`), generated-bridge directories (`terraform_envs_dir`), the vault path
  (`vault_file`), the PVE RBAC definitions (`pve_api_*`), and path
  bases derived from `playbook_dir`. **Operator knobs** are
  split by scope: **per-host knobs** (repo toggles, node_exporter, NixOS builder +
  templates, PBS GC/verify schedules, timezone, mirror, UPS, PBS datastore disk,
  PCIe/GPU passthrough devices + blacklist, per-host user/sshd settings) live in
  `host_vars/<host>/main.yml` (template under `host_vars/example/`); the
  **per-cluster policy** (`terraform_env`, `api_endpoint_*`,
  `cluster_mode_enable` / `cluster_mode_leader`) lives in that cluster's
  `group_vars/pve_cluster_<N>/main.yml` (local only, `*.example` committed) and is
  read ONCE per unit — never per host; the committed
  `group_vars/all/main.yml` holds only the identity wiring, while the committed
  per-domain files (`group_vars/all/<domain>.yml`) own the nested operator
  defaults. The role MUST NOT restate their default values in `defaults/`. Every
  task that reads a role-facing knob supplies its own safe fallback inline
  (`datacenter_mappings_pci_enable | default(false)`,
  `vfio_blacklist_drivers | default([])`, `sshd_cfg.PermitRootLogin | default('no')`)
  or resolves it once via a task-level `set_fact` with a default, so the role
  still runs when the knob is absent.
  **Nested operator domains**: knobs of one subsystem are grouped into a single
  mapping in `host_vars/<host>/main.yml` (`datacenter`, `webui`, `users`,
  `system`, `host_network`, `monitoring`, `nut`, `pbs`, `nixos`)
  plus the user wiring (`users`) in `roles/users/defaults` and
  `group_vars/all/main.yml`. The committed
  `group_vars/all/<domain>.yml` owns that domain's fallbacks
  (`<domain>_defaults`), merges the operator mapping once (`<domain>_cfg =
  <domain>_defaults | combine(<domain> | default({}, true), recursive=True)`),
  and maps the result back to the flat variable names the role reads.
  Required inputs instead fail loudly via `assert`. Concretely, `system.timezone`
  defaults to `UTC` and the base slice's `time` task applies it to the PVE
  **host** OS; a per-host `system.timezone` in `host_vars/<host>/main.yml`
  overrides the group value. VM guest timezones are the separate Terraform
  `timezone` var (cloud-init, default `UTC`), NOT this one. Rationale: one
  authoritative source for operator settings, no duplicated default values.

### Vault files: quoting & null/empty handling (MANDATORY)

- **Vault quoting + null/empty handling (MANDATORY)**: in the vault files
  (`host_vars/<host>/vault.yml`) every empty string
  MUST be written `""` — never a bare `key:` (that is YAML null, which defeats
  `| default(...)` and can render `None` into templates/requests). Non-empty
  hand-written strings use double quotes (`"..."`) to avoid YAML type coercion
  (`yes`/`no`/`true`/numbers/`*`/`&`/`!`/`%`/`@`/`:`/`#`); numbers and booleans
  stay unquoted. The helpers write each generated secret as
  `key: "value"` to match. Operator knobs in `host_vars/<host>/main.yml` are
  instead resolved
  with `| default('', true)` so a null falls back to `""`, and "missing" checks
  treat null and empty alike (`| default('', true) | string | trim | length > 0`).
  List/object knobs likewise use `| default([], true)` / `| default({}, true)`
  (a bare `key:` is null, not an empty list), and a knob read via `is defined`
  must also guard `is not none`. An empty string emitted by a YAML serializer
  (`''`) is equivalent to `""` and accepted.

## Commands (automation paths)

- **Automation paths** are named end-to-end flows, one Make target each
  (`pve`, `fleet`, `configure`, `deploy`), documented in
  docs/runbooks.md -> Automation Paths. PVE-host and VM lifecycles are
  decoupled: `pve` (Ansible: base + upgrade + NUT + PBS) runs before `fleet`
  (Terraform: VMs + per-VM backup jobs); `configure` then applies the guest
  runtime modules over SSH. `deploy` = `pve` + `fleet`. The Ansible half
  (`bootstrap`, `pve`, `deploy`, `nixos-images`) accepts `HOST=<name>`
  (comma-separated for several) and passes `--limit '<HOST>:localhost'`, so
  `make deploy HOST=pve-1` reaches one PVE host while `fleet` still runs the
  Terraform part; `hostkeys` follows the same selection. `configure` accepts
  `HOST=<pve-host>` (all guests of those PVE hosts) and/or `VM=<guest>[,<guest>]`
  (specific runtime-managed guests; e.g. `make configure VM=honk-prod-1`).
  `CLUSTER=<name>` (default `pve_cluster_1`) names the cluster: it selects both
  `terraform/envs/<CLUSTER>/` and the Ansible inventory group
  `group_vars/<CLUSTER>/`, and `prep HOST=<host> CLUSTER=<cluster>` scaffolds a
  host into that cluster. `make install` is the single control-node dependency
  entry point and calls the internal `ensure-*` targets (`ensure-python` /
  `ensure-sshpass` / `ensure-passlib` / `ensure-ansible-collections` /
  `ensure-keychain`), failing loudly if a dependency cannot be provisioned.
- **One target per action, no aliases.** Keep a single name (and a single knob)
  per behaviour: a rename replaces the old name in the same change instead of
  leaving an equivalent target or variable behind. `make help` lists only the
  operator's main path — `install`, `prep`, `edit`, `view`, `rotate`, `set`,
  the flows `pve` / `fleet` / `configure` / `deploy`, and `help`; Terraform
  primitives (`init`, `plan`, `destroy`, `restore`, `save`), one-shot
  administration (state key, SSH-agent setup) and destructive targets stay
  runnable but hidden, documented in docs/runbooks.md. Provisioning is `fleet`
  (Terraform); post-boot configuration is `configure` (Ansible) — not
  `provision` and not `config`.
- Every SSH-consuming target is wrapped by the shared
  `scripts/run-with-ssh-agent.sh`: it sources the prepared agent (internal
  `agent-prepare`, forced for Terraform and gated on the `agent-needed`
  permission probe for Ansible) and retries once on a refused-key failure. The
  agent is started/reused by the Make targets themselves (`keychain agent
  start --eval`), so no manual `eval` is needed.

## Secrets & Local Files (Mandatory)

- **Secrets**: all `vault*.yml` files are **gitignored** (NOT committed) —
  secrets stay local-only on the control node; only the `*.example` templates
  (`host_vars/example/vault.yml.example`) are committed. The vault password
  stays OUTSIDE the repo at `~/.config/projects/proxmox-iac/ansible_vault_password`.
  Auto-generated secrets (e.g. NUT/PBS passwords) are written into the
  encrypted per-host vault on the controller and read with `make view` (no
  generated-secrets summary is printed). `vault_pbs_backup_password` stays
  Ansible-generated (vault) — Terraform's backup jobs reference storage IDs only
  (see the PBS provider migration TODO in the roadmap).
- **Operator config**: `host_vars/<host>/main.yml` holds every per-host knob —
  **including every non-secret value** (SSH account names and key paths,
  hostnames, URLs, paths, toggles) — and is **gitignored (NOT committed)** like
  `hosts.yml`; its committed template is `host_vars/example/main.yml`. Copy it
  per host for new setups. Only credentials belong in the vaults; a non-secret
  value is never mirrored through the vault. `group_vars/pve_cluster_<N>/main.yml`
  (per cluster: `terraform_env` + API endpoint + cluster mode) is likewise
  local-only with a committed `*.example`, while the shared
  `group_vars/all/main.yml` (identity wiring) IS committed.

## Roadmap / Future Work (decided, not fully implemented)

- **Secrets & state protection — remaining work (design:
  `docs/design-secrets-state.md`)**: additional backends (`gcs` / `azurerm`) and
  optional `bitwarden-secrets` / `vault` providers for app secrets — note those do
  **not** keep values out of state. `ephemeral` + write-only remains blocked by
  bpg/proxmox (no write-only attribute for the cloud-init snippet / VM admin
  fields).
- **Windows guests via cloudbase-init (partially implemented)**:
  Windows is not cloud-init native; PVE uses **cloudbase-init** with
  `citype=configdrive2` (the default for Windows ostypes). The Linux
  image-import + cloud-init first-boot model does NOT apply: there is no free
  ready-made Windows cloud image and no offline (preprocessor-time) way to
  install cloudbase-init / the guest agent. Build the golden image by hand
  (Windows install + VirtIO drivers + cloudbase-init + qemu-guest-agent, then
  sysprep), convert it to `.img` (e.g. on Hyper-V), upload it to the PVE `iso`
  storage, and import it by Terraform (`method = "iso"` + `prepare = "none"`,
  disk placed as `<name>.img`; the content may be qcow2/raw/vhdx/vmdk — PVE's
  `qm disk import` auto-detects it, no conversion). Implemented: the `windows`
  user-data family + `windows-11` catalog entry, per-VM
  `tpmstate0 = { version = "v2.0" }` (TPM 2.0), `bios = "ovmf"` with opt-in `secure_boot = true`
  (OVMF pre-enrolled keys; OFF by default — Win11 installs/boots without it).
  Still open: an end-to-end test with a hand-built image. macOS is out of scope
  (no cloud-init/cloudbase-init; OpenCore hackintosh boot is not a cloud-image
  model).
- **Non-cloud-init images (`os = "none"`)**: TrueNAS / OpenWrt / ... are
  imported verbatim by the same image catalog (`method = "iso"`,
  `prepare = "none"`, no cloud-init drive and no user-data). Build the installed
  disk by hand (e.g. install on Hyper-V/VMware), convert it to `.img`, and
  upload it to the PVE `iso` storage (TrueNAS Scale included). These guests ship
  unsigned EFI bootloaders, so `secure_boot` must stay `false` (the per-VM
  default) — with Secure Boot on the firmware rejects them
  ("Access Denied -- rejected probably by Secure Boot"). For any
  `prepare = "none"` image, `terraform_data.image_precheck` asserts the file
  exists at `<image_storage>:iso/<file_name>` on the node and fails with an
  actionable message (instead of a cryptic disk-import error). `prepare` is only
  needed for ARCHIVES (`"xz"` / `"tar-qcow2"`, downloaded + unpacked on the
  host); a prebuilt disk is placed as `.img` (content auto-detected).
- **Container workloads on Docker host VMs are OUT OF SCOPE**: this repo owns the
  **clean node** only (VM lifecycle, static IP, cloud-init user-data, guest
  agent). Runtime/app layers (networks, volumes, images, compose files,
  config/secrets) are NOT managed here — do not add per-container Terraform
  resources.
- **PBS provider migration (TODO)**: evaluate moving PBS-side object
  management from Ansible CLI to a community PBS provider (`yavasura/pbs`):
  migrate **`pbs_user` (`backup@pbs`) + `pbs_acl` (DatastorePowerUser)**
  first (non-destructive), optionally `pbs` datastore registration. Keep
  OS-level work (datastore device mount/fstab, systemd services) and the
  PVE-side storage registration in Ansible. **The vault→Terraform password
  flow must be solved FIRST** (extract a shared secret generation layer) before
  any Terraform-side PBS resource that needs `vault_pbs_backup_password`. Adopt only
  after the NetBox two-pass Terraform flow works.
- **ZFS-backed PBS datastore**: opt-in via `pbs.datastore.fs: zfs` (see the PBS
  convention bullet); the datastore path must be an operator-created,
  **pre-mounted ZFS dataset**.
- **PVE HA (future, design doc only)**: goal = real failure self-healing across
  multiple PVE hosts (shared storage + PVE cluster + `ha-manager`). NOT
  implemented — see `docs/design-pve-ha.md` for the full phased design. Planned
  path (reserved slice names `cluster` / `ha` / `watchdog` / `ceph` exist
  only in `docs/design-pve-ha.md`, NOT implemented):
  - **Phase 0 — multi-node WITHOUT cluster** (usable today): add a second PVE
    host to `ansible/inventory/hosts.yml` + a `host_vars/<host>/` pair; gives
    capacity + per-VM placement. Already supported end-to-end: per-host role
    runs, the per-node `nodes`/provider aliases in `terraform/`, VM `node`,
    `nodes.<node>.host` SSH prechecks. No live migration, no self-heal.
  - **Phase 1 — `cluster` slice** (corosync): ordered orchestration play
    `pve-cluster.yml` (probe leader, `pvecm create` on leader, `pvecm add` on
    the rest, idempotent via `pvecm status`), gated default-off
    (`cluster_mode_enable`), run during day-0 BEFORE creating VMs (joining
    nodes must be clean to avoid storage/VMID conflicts). Prereqs: `/etc/hosts`
    interop, consistent NTP, unicast on the management network.
  - **Phase 2 — `ha` + `watchdog`**: `ha-manager` groups/resources (Terraform
    `proxmox_virtual_environment_haresource`) + fencing watchdog.
  - **Phase 3 — `ceph` slice (accepted major change)**: shared storage for
    live migration. Deliberate conflict with the "PVE host runs NO ZFS / the
    storage VM `storage-1` owns storage via HBA passthrough" convention —
    resolve in the design (see doc). Ceph itself prefers >= 3 monitors/OSD hosts.
  - **Quorum constraint**: a 2-node corosync cluster is NOT HA — needs a 3rd
    vote (corosync-qdevice) or a 3rd PVE node. Decide in the design doc.

## Testing and verification

Two layers, and only one of them is executable:

- **Automated** — `make lint` (playbook syntax check, `ansible-lint`, yamllint,
  the knob-schema/example audits, host-key/repository-privacy and script-mode
  checks, and `gitleaks` on the working tree), a separate CI full-history
  `gitleaks` job, and `make test` (the helper suite under `tests/`). All run in
  CI on every change.
- **Manual** — the cases that need a disposable host and destructive steps; they
  are a checklist in `docs/runbooks.md` and are re-run when a role, the bootstrap
  or the backup path changes. `tests/` covers the helpers, not a live SSH session
  or a running stack.

### Environment and safety boundaries

- **Live hosts are read-only.** Inspect them with `ansible-inventory -i
  ansible/inventory/hosts.yml --host <name>`, `docker inspect`, `systemctl status`
  and external probes. No deploy, bootstrap, backup, restore or hardening run
  targets a live host.
- **Every state-changing or destructive case runs on a disposable PVE host** (or a
  throwaway cluster unit) with its own Terraform state backend. `terraform
  destroy` on a live cluster is out of scope: destroy only what the test created.
- **The provider token stays a test credential**: a dedicated `iac@pve` token for
  the disposable host, never the production one.
- **Isolate the test environment**: its own inventory (never the real
  `inventory/hosts.yml`) and its own vault password file.
- **Ask before creating resources** — hosts, DNS records, storage paths — and
  before anything that costs money or touches a system outside the test host.
- **Order of work**: read-only checks first, then state-changing cases, then
  destructive ones; snapshot or back up before every destructive step.
- **Never print, paste or commit secrets.** Redact evidence before quoting it; a
  secret in a log or a report is itself a defect to record.

### Execution rules

- Write the expected result before running a case; never backfill it.
- Cases are independently runnable; declare prerequisites where order matters.
- A defect gets a reproducing case before anything else happens.
- Separate product defects from environment failures, and state the evidence for
  that call.
- Skip only with a recorded reason; never count an unexecuted case as a pass.
- No change to the product to make a case pass; no drive-by fixes.

### Recording and defects

- Keep raw logs, `-vvv` output, `docker inspect`, `systemctl status` and probe
  responses under `/tmp/opencode/test-run-<UTC stamp>/artifacts/<case>/`; never
  store a decrypted vault, and redact before quoting.
- Severity: `blocker` (data loss, outage, security), `major` (feature unusable, or
  docs contradict behaviour), `minor`, `nit`. Each entry carries a minimal
  reproduction, expected vs actual, impact, evidence path and a suggested fix;
  merge entries that share a root cause.

### Definition of done

- `make lint` and `make test` green;
- the manual checklist passes on the disposable host, and a second run at the
  same desired state reports `changed=0` outside the documented non-idempotent
  steps;
- every destructive path fails safely with an actionable message;
- no unexplained high-severity security finding;
- every conclusion points at evidence, and every unexecuted check names the
  reason and what would unblock it.

## Detailed documentation

| Document | Contents |
|---|---|
| `README.md` | What the project is, layout, quick start, targets, CI/releases |
| `docs/ansible-pve.md` | PVE host: playbook/role structure, connection probe & bootstrap targeting, users, secrets/vault keys, RBAC, upgrade, networking, NUT, mirror/apt sources, PBS |
| `docs/terraform-vms.md` | VM fleet: fleet model, provider endpoint bridge, cloud-init user-data, secrets & state, backups, image catalog, guest metrics/upgrade/swap/console |
| `docs/passthrough.md` | PCIe/GPU/USB passthrough conventions (host prep + Terraform mapping) |
| `docs/runbooks.md` | Operational procedures (day-0, backups, secrets/state, passthrough, troubleshooting) |
| `docs/design-terraform-env-terragrunt.md` | Why env-per-unit + Terragrunt, layout, generated bridges, state |
| `docs/design-secrets-state.md` | State encryption, backends, key providers, migration/rollback |
| `docs/design-pve-ha.md` | PVE cluster/HA design (phases; NOT implemented) |
| `docs/design-inventory-comparison.md` | Dynamic Ansible VM inventory candidates, live measurements and decision |
| `terraform/stacks/cluster/modules/node/README.md` | Generated (terraform-docs) module inputs/outputs |

## Rebuilt hosts

A reinstalled host changes its SSH host key, and the cached facts belong to the
old machine. Run the first deploy with `FORCE=1`: `bootstrap`, `pve` and
`deploy` then accept the changed key (printing the fingerprint), drop
`.cache/facts`, back the target host's `vault.yml` up under
`backup/vaults/<host>/` and prune the PVE exporter token the old host created
(`vault_pve_exporter_token_secret`). The dry-run path keeps the vault untouched;
the backup under `backup/vaults/<host>/` is the recovery path. `FORCE=1` is the
single, fingerprint-verified override. The convention is documented in
`ansible-scaffold/docs/rebuild.md`.
