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
2. Run available validation (e.g. `terraform fmt` / `terraform validate`, Ansible
   `--syntax-check` / `ansible-lint`).
3. Stop and report the diff for review — do not commit.

## Language Convention

- All source files, comments, and markdown docs must be **English**.
- Exception: only `README.md` (English) and `README.zh-CN.md` (Simplified
  Chinese) are the bilingual README pair (BCP 47 tag + dot separator).

## Project Scope (Mandatory)

This project manages EXACTLY TWO layers:

1. **PVE hypervisor host** (bare metal, `ansible/inventory/hosts.yml` `[pve]`) —
   the only Ansible-managed device. Playbook `pve.yml`, role `pve`.
2. **VMs on that host** (created by Terraform) — fully owned by Terraform;
   VMs are NEVER Ansible-managed (no `ansible` user on VMs, no `ans-vm`
   base). cloud-init injects the operator user at creation.

All other physical devices (bare-metal PBS, OpenWrt, TrueNAS, HAOS, RPi, ...)
are **out of scope** and managed in their own separate projects. Do NOT add
new device roles/playbooks to this repo.

## Device Management Conventions (Mandatory)

These conventions keep the PVE-only scope consistent. Extend this section
whenever a new converged convention is decided.

- **One playbook + one role for the single managed device (PVE)**: `pve.yml`
  (hosts `pve`) + `roles/pve`. The role's `tasks/main.yml` dispatches
  per-concern task files via **static `import_tasks` + tags** (tag
  inheritance): umbrella `--tags base` runs the whole base;
  per-concern tags (`time` / `users` / `sshd` / `repo` / `nag` / `monitoring` /
  `rbac` / `network`) target one slice; other slices keep a single noun tag
  (`upgrade` / `nut` / `pbs` / `passthrough`). Adding a slice =
  add one task file + one `import_tasks` line in `main.yml` (reserved future
  slices: cluster / ceph / ha / watchdog are documented there, NOT implemented).
  `pve.yml` is the single execution entry (`make pve`); there is NO
  `site.yml` aggregator (it was merged into `pve.yml` when the scope shrank to
  one playbook).
- **There is NO shared `common` role anymore** — it was folded into `pve`
  (single consumer). All logic lives in `roles/pve/tasks/*.yml` and `pve_*`
  variables. Do NOT recreate a `common` role.
- **Variable naming across the two tool domains**: Ansible (`inventory/`) and
  Terraform (`terraform/envs/<unit>/terraform.tfvars`) are separate namespaces that never share a
  **hand-maintained** file. Ansible variables are named naturally **without a
  blanket `pve_` prefix** (the role only manages the PVE host, so there is no
  in-domain collision); prefix only to avoid a real collision with a Terraform
  variable name. Terraform's VM-fleet shared defaults live in the `vm_defaults`
  object; its PVE connection settings keep the `pve_*` prefix.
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
  images. Validate references at plan/build time and keep a raw escape hatch.
- **Role `defaults/` vs `vars/` (placement convention)**: `roles/pve/defaults/main.yml`
  holds ONLY fallback values for **operator knobs** (extra packages, upgrade
  behaviour, fixed UID:GID scheme, NUT settings). **Role-internal constants /
  derived values** live in `roles/pve/vars/main.yml` and are never
  operator-overridable: static presets / deployment-independent lookup tables
  (`package_mirror_presets`, `package_mirror_os_path`, `package_repo_profiles`,
  `vm_image_iso_dir`, `pbs_supported_fs`, `pbs_mkfs_tool_packages`,
  `pbs_services`), generated-bridge paths (`terraform_*_file`,
  `group_vault_file`), the PVE RBAC definitions (`terraform_api_*`), and path
  bases derived from `playbook_dir`. **Operator knobs** are
  split by scope: group-wide settings (timezone / mirror / NTP / repo / UPS /
  NixOS builder) live in `group_vars/pve/vars.yml` (template
  `vars.yml.example`); **host-specific** settings (PBS datastore disk, PCIe/GPU
  passthrough devices + blacklist, per-host user settings) live in
  `host_vars/<host>/main.yml` (template under `host_vars/example/`); the role
  MUST NOT restate their default values in `defaults/`. Every task that reads such
  a knob supplies its own safe fallback inline (`pcie_passthrough_enabled |
  default(false)`, `vfio_blacklist_drivers | default([])`, `host_sshd_hardening_enabled |
  default(true)`) or resolves it once via a task-level `set_fact` with a default
  (e.g. `pbs_datastore_fs`), so the role still runs when the knob is absent.
  Required inputs instead fail loudly via `assert`. Concretely, `timezone`
  defaults to `UTC` (inline `timezone | default('UTC')`) and the base slice's
  `time` task applies it to the PVE **host** OS; a per-host `timezone` in
  `host_vars/<host>/main.yml` overrides the group value. VM guest timezones are
  the separate Terraform `timezone` var (cloud-init, default `UTC`), NOT this
  one. Rationale: one authoritative
  source for operator settings, no duplicated default values.
- **Standard users (Ansible side, PVE host)**: the `ansible` automation user
  (always, key-first, NOPASSWD sudo; a password is generated only when no ansible
  public key is set. Its public key is REQUIRED while
  `host_sshd_hardening_enabled` is true — hardening sets
  `PasswordAuthentication no`, so without a key the user would be unreachable;
  with hardening off the key is optional and password login is the fallback),
  the `terraform` SSH user (key-only,
  NOPASSWD sudo, for the bpg provider node access — NEVER root), an
  `admin` user (password sudo) when `host_admin_enabled` is set (the admin
  identity's `user` required) — it ALWAYS gets a password (generated when empty)
  plus any configured key — and a **root SSH key**
  (`host_ssh_identities.root.pubkey`, key-only root). Root key login is
  governed by the group var `permit_root_login` (`prohibit-password` default |
  `no`; overridable per host in `host_vars/<host>/main.yml`): with `no`, root
  SSH is disabled, the root key is NOT installed, and a configured root key
  triggers a warning (root stays reachable via console/sudo). The `ansible` and
  `terraform` automation users get **both** SSH restriction layers: `restrict`
  on their authorized_keys entry (key-level: no PTY, no agent/TCP/X11
  forwarding, no `~/.ssh/rc`) AND an equivalent per-user
  `Match User ansible,terraform` block in the sshd hardening drop-in
  (`PermitTTY` / `AllowAgentForwarding` / `AllowTcpForwarding` / `X11Forwarding` /
  `PermitUserRC` all `no`; user-level, covers future keys too). No `from=` pin
  (the control-node address is not fixed). `admin`/root stay interactive. Ansible
  (pipelining, no PTY) and the bpg provider (exec/sftp) are unaffected.
  The
  ansible/terraform/admin users use the **UID:GID allocation scheme** (fixed
  numeric identities, kept explicit in `host_vars/<host>/main.yml`, defaults
  `host_admin_uid`/`host_admin_gid`=5000, `host_ansible_uid`/`host_ansible_gid`=6000,
  `host_terraform_uid`/`host_terraform_gid`=6001): 5000:5000 is the **shared data
  identity** (the human admin user) — the SAME uid:gid on the PVE host and inside
  every VM (Terraform `admin_uid`/`admin_gid`, default 5000) so shared data (e.g.
  NFS exports) keeps consistent ownership — and 6000..6499 is reserved for
  service/automation accounts (host-only). Each user gets a same-named primary
  group with the matching GID, so ownership stays stable across rebuilds/hosts and
  the human user never collides with the automation users (root is always UID 0).
  User-facing
  per-host values (`host_ssh_identities`, `host_admin_enabled`,
  `host_terraform_ssh_pubkey_file`, `host_sshd_hardening_enabled`)
  are consolidated in `inventory/host_vars/<host>/main.yml` (operator-maintained;
  see the example). The SENSITIVE ones (each identity's `user`/`password` and the
  key paths) are held in the encrypted per-host `vault.yml` as `vault_host_*`
  keys and referenced from `main.yml` via `{{ vault_host_* }}`; non-sensitive
  settings (`host_admin_groups`, UIDs, `host_sshd_hardening_enabled`) stay inline.
  Role defaults must NOT hardcode user paths/values. VMs are configured
  identically via Terraform `admin_user` / `admin_password` shared defaults + the
  `vm_defaults` object + per-VM overrides in the `vms` map — no
  `host_vars/<vm>/main.yml`.
- **Reusable secrets (`roles/pve/tasks/ensure_secrets.yml`)**: parameterized
  secret provisioning (the single project vault `group_vars/pve/vault.yml` or
  per-host `host_vars/<host>/vault.yml`); generates missing secrets
  with openssl on the control node, never rotates existing values, and prints
  generated secrets at run end. **Vault-key naming (MANDATORY)**: every
  project/group vault key is prefixed `vault_`, including the per-host
  auto-generated OS-user passwords. Vault keys are therefore `vault_host_admin_password` /
  `vault_host_ansible_password` (per-host, auto-generated only when the account is
  provisioned AND uses password auth: admin when `host_admin_enabled` is set,
  ansible when no public key is set), `vault_host_admin_user` /
  `vault_host_ansible_ssh_pubkey_file` / `vault_host_admin_ssh_pubkey_file` /
  `vault_host_root_ssh_pubkey_file` / `vault_host_terraform_ssh_pubkey_file`
  (installed to the host as authorized_keys) / `vault_host_{ansible,admin,root,terraform}_ssh_privkey_file`
  (loaded into the control-node agent by `make ssh-agent-load`) (per-host,
  operator-set),
  `vault_host_root_password` / `vault_nixos_flake_ref` (pve/group vault,
  operator-set), `vault_pbs_backup_password` / `vault_nut_slave_password` /
  `vault_nut_admin_password` (pve/group vault, auto-generated). The `vault_*` name is
  echoed verbatim into `ensure_secrets_list` and all task/template references so
  a secret's provenance is unambiguous. (`vault_host_root_password` is operator-set
  group-vault data, in contrast to the per-host auto-generated
  `vault_host_admin_password` / `vault_host_ansible_password`.)
- **Vault quoting + null/empty handling (MANDATORY)**: in the vault files
  (`group_vars/pve/vault.yml`, `host_vars/<host>/vault.yml`) every empty string
  MUST be written `""` — never a bare `key:` (that is YAML null, which defeats
  `| default(...)` and can render `None` into templates/requests). Non-empty
  hand-written strings use double quotes (`"..."`) to avoid YAML type coercion
  (`yes`/`no`/`true`/numbers/`*`/`&`/`!`/`%`/`@`/`:`/`#`); numbers and booleans
  stay unquoted. `ensure_secrets.yml` writes each generated secret as
  `key: "value"` to match. Operator knobs in the vars/main files
  (`group_vars/pve/vars.yml`, `host_vars/<host>/main.yml`) are instead resolved
  with `| default('', true)` so a null falls back to `""`, and "missing" checks
  treat null and empty alike (`| default('', true) | string | trim | length > 0`).
  List/object knobs likewise use `| default([], true)` / `| default({}, true)`
  (a bare `key:` is null, not an empty list), and a knob read via `is defined`
  must also guard `is not none`. An empty string emitted by a YAML serializer
  (`''`) is equivalent to `""` and accepted.
- **Connection selection (per-host probe)**: `pve.yml` starts with a localhost
  play that probes EVERY host in `groups['pve']` and picks a working credential
  per host, in order: `root` password (`vault_host_root_password`), `root` key via
  the Keychain ssh-agent, `ansible` password (`vault_host_ansible_password`), then
  `ansible` key via the Keychain ssh-agent. All key probes use `BatchMode`;
  root/ansible KEY auth always goes through the agent, so there is no key-path
  variable. `make ssh-agent-load`
  loads the PVE OS-user private keys into the agent; the private-key paths are
  recorded EXPLICITLY in the per-host vault
  (`vault_host_{ansible,terraform,admin,root}_ssh_privkey_file`, next to their
  public-key counterparts) — the private path is no longer derived from the
  public one, so the agent's key set is precise and unambiguous.
  A host with no working credential fails loudly (the probe is the authoritative
  credential check; `preflight.yml` only asserts cluster quorum).
  The chosen connection vars are injected per-run with `add_host`,
  so hosts.yml does NOT set a connection user; the fallback default
  `remote_user = ansible` lives in `ansible.cfg`, and no flags are needed.
  Password auth is non-interactive via `sshpass`; `deploy` is idempotent and
  re-runnable. `hosts.yml` is local-only (gitignored, like `host_vars/`); the
  committed template is `inventory/hosts.yml.example`.
  The **control-node toolchain is pinned in `.tool-versions`** (standard asdf
  format, read natively by BOTH asdf and mise — the SINGLE source of truth for
  local + CI): `mise install` (or `asdf install`) provisions `python` +
  `ansible-core` (mise's pypi backend, an isolated venv) + **`terraform` +
  `opentofu`**, and shell activation selects them inside the repo; the lint
  tools (`ansible-lint` / `yamllint`) are pinned through mise's pipx backend so
  local == CI. All CI jobs that need these tools
  (`ansible`, `terraform`, `lockfile-*`) install the SAME pinned toolchain via
  `jdx/mise-action`, so local == CI; the `asdf` manager is enabled in
  `renovate.json` so the pinned versions are auto-updated. `sshpass` and
  `passlib` are control-node prerequisites (`make install`, which calls the
  internal `ensure-*` targets; rootless auto-installed: sshpass into `~/.local/bin`,
  passlib into the **interpreter that actually runs `ansible-playbook`** — the
  mise/pipx tool venv when Ansible is tool-managed, else the user
  site-packages; passlib is required by ansible-core 2.19's `password_hash`).
  `python3` (>= 3.8) is also a control-node prerequisite,
  asserted by `make install`; the project's own scripts
  (`hash_password.py`, the passthrough `mapping_bridge.py`) use the **standard
  library only**, so there is no `requirements.txt` to pin (nothing for
  Renovate to track — the interpreter is a system package, version-guarded in
  the Makefile). The ssh-agent is provided by **Keychain 3** — the ONLY agent
  solution (auto-installed to `~/.local/bin/keychain` by `make install`; version
  + SHA256 pinned in `keychain.pin`, tracked by Renovate; a failed download
  exits loudly so the operator can fetch the asset manually and re-run).
  Terraform targets (`apply`/`destroy`) force a
  proactive agent prepare; Ansible targets
  (`host-bootstrap`/`pve`/`upgrade`/`nixos-images`) probe the configured
  private-key permissions and only start the agent when OpenSSH would refuse one
  (e.g. the WSL `/mnt/c` mount). Every SSH-consuming target is wrapped by the
  shared, project-agnostic `scripts/run-with-ssh-agent.sh`, which retries once on
  a refused-key failure as a safety net; the bpg provider uses `agent = true`,
  and the precheck `ssh` also uses the agent. The key is the one matching
  `vault_host_terraform_ssh_pubkey_file`. Key loading stays in the Ansible
  playbook (NOT in Keychain) because Keychain cannot bypass OpenSSH's permission
  check for the `0700/0755` keys on the WSL `/mnt/c` mount; the playbook falls
  back to `ssh-add - < key`. `make ssh-agent-load` / `make agent-setup` remain as
  explicit operator conveniences. Keychain is installed from the upstream release
  (pin + SHA256; not vendored; GPLv3).
  The NixOS image flow builds inside a disposable builder LXC on the PVE host:
  the container installs `nix` + `nixos-generators` itself, so no Nix toolchain
  is needed on the control node.
  The project does
  NOT preset `PermitRootLogin`; sshd hardening (`PasswordAuthentication no` +
  `PermitRootLogin <permit_root_login>`, where the group var
  `permit_root_login` is `prohibit-password` (default) or `no`) is applied only
  when the effective value
  differs, via `/etc/ssh/sshd_config.d/99-security-hardening.conf` (same
  filename as the cloud-init hardening in VMs). Root PASSWORD login stops
  working after hardening (one-shot); a root KEY survives it.
- **Terraform-managed VMs (image import, no PVE templates)**: add an entry to
  the `vms` map in `terraform/envs/<unit>/terraform.tfvars` (keep your own IPAM; the
  `ip_cidr` values in this file are the code-side source of truth — omit
  `ip_cidr`/`gateway` for DHCP). Each VM MUST set `image` (a key of the
  Terraform-native `vm_images` catalog in `terraform/stacks/cluster/images.tf`) and `node_name`
  (the PVE node it runs on) — no defaults. There are NO Ansible-built PVE
  templates (except NixOS) and NO clone: Terraform downloads the official cloud
  image and imports it directly as the VM disk. The per-node topology is NOT
  hand-written: the pve role's **base slice** generates the gitignored
  `terraform/envs/<unit>/inventory.auto.tfvars` (auto-loaded by Terraform) from the PVE
  inventory (`ansible_host`, per-host `vm_storage_id`), so Ansible stays the
  single source for host/storage and the operator never restates it. On the
  Ansible side the VM-disk storage is the per-host `vm_storage_id`
  (`host_vars/<host>/main.yml`, REQUIRED, no default). VM disk storage resolves
  as `vms.<name>.disk_storage_id` > `nodes.<node_name>.storage_id` (both empty =
  error). The image catalog declares how each image is obtained: `method =
  "import"` (uncompressed qcow2 -> `disk.import_from`) or `method = "iso"`
  (`disk.file_id`, with `prepare = "xz"` | `"tar-qcow2"` done on the host, or
  `"none"` for a prebuilt NixOS image). Shared cloud-init user defaults are the
  top-level `admin_user` / `admin_password` / `root_password` (all `sensitive`; empty =
  no admin user / no root password), the fixed `admin_uid` / `admin_gid`
  (default 5000:5000 — the shared data identity, matching the host
  `host_admin_uid`/`host_admin_gid`) and the `vm_defaults` object (`admin_groups`
  / `shell` / `admin_ssh_pubkey_file` / `root_ssh_pubkey_file` /
  `permit_root_login` / `sshd_hardening_enabled` / `dns` / `console`). Each
  identity uses ONLY its own explicitly configured key (`admin_ssh_pubkey_file`
  for admin, `root_ssh_pubkey_file` for root) — there is NO admin->root fallback;
  a missing key is not installed and a `check` warns when hardening (key-only
  login) is enabled without it.
  Each VM may override any of them per-VM (`admin_user` / `admin_password` /
  `root_password` / `admin_uid` / `admin_gid` / `admin_groups` / `shell` /
  `admin_ssh_pubkey_file` / `root_ssh_pubkey_file` / `permit_root_login` /
  `sshd_hardening_enabled` / `dns`). `admin_groups` / `shell` default per OS family (sudo/wheel;
  `/bin/sh` for FreeBSD). The node module renders a per-OS-family cloud-init
  user-data (`modules/node/user_data/<os>.yaml.tftpl`) that carries the whole
  first-boot bootstrap (timezone / NTP / mirror / packages / qemu-guest-agent /
  a one-time machine-id) plus users/keys/hardening; FreeBSD instead uses nuageinit with a
  v2 network-config. The machine-id is reset ONCE via a guard file outside
  `/var/lib/cloud`; NEVER truncate `/etc/machine-id` on every boot — an
  empty/changing machine-id makes cloud-init treat each boot as a new instance
  and re-run (clobbering `/etc/docker/daemon.json` etc.). Hardware knobs default to `machine_type="q35"`,
  `cpu_type="host"`, `nic_model="virtio"`, `scsihw="virtio-scsi-pci"`,
  `disk_discard=true`, `disk_iothread=false`, `disk_ssd=false`. Per-VM backup
  jobs are declared with
  `backup = { storage, schedule?, keep_*, mode, compress }` and created by
  Terraform (`proxmox_backup_job`); a fleet-wide `vm_backup_defaults` (default
  `enabled=false`) can auto-add every VM, with per-VM `backup_enabled=false` as
  the opt-out. Terraform NEVER clones; before creating a VM it runs
  `terraform_data.image_precheck` (asserts the image storage exposes `Import` and
  the host has `qemu-img`) and, for archives, `terraform_data.image_prepare`
  (untar/convert/xz on the host, via the `terraform` user, host from
  `nodes.<node>.host`). The image storage (`image_storage_id`, default `local`)
  must expose both `Import` and `Iso` content.
- **Env-per-unit with Terragrunt**: Terraform is organised as **units** — each
  independent PVE unit (a cluster, or a single node) is a directory
  `terraform/envs/<unit>/` with its **own state** (local backend under
  `envs/<unit>/state/`), driven by Terragrunt. The shared code lives once in
  `terraform/stacks/cluster/` (run AS each unit's root configuration via
  `terraform { source }`); `terraform/root.hcl` generates the per-unit
  `backend.tf` (+ the OpenTofu `encryption.auto.tofu`). The pve role generates,
  per unit, `terraform/envs/<unit>/inventory.auto.tfvars` (the unit's single
  `endpoint` + its `nodes` map) — the unit name is the host/group var
  `terraform_env` (default `cluster-1`). All VM/snippet/backup resources live in
  `terraform/stacks/cluster/modules/node`. PVE RBAC is entirely Ansible-owned
  (see below). Adding a host to an existing unit: `hosts.yml` +
  `host_vars/<host>/`; adding a new independent unit: copy
  `terraform/envs/cluster-1/` and set the inventory hosts' `terraform_env`
  (each unit then has its own state/backend; no HCL copy). See
  `docs/design-terraform-env-terragrunt.md` for the layout + migration.
- **Provider endpoint (bridge)**: the operator does NOT set the endpoint in
  tfvars. The pve role derives each unit's single `endpoint =
  "<scheme>://<host>:<port>/"` from the inventory — the cluster leader (cluster
  mode), or the sole node (single-node unit). A domain is NOT required — TLS
  verification can be skipped (`tls_insecure`) for the self-signed PVE cert. The
  SSH precheck host comes from `nodes.<node>.host` (`ansible_host`). The bpg
  provider resolves node SSH addresses from the API by default; an optional
  `ssh { node { name, address } }` block is only needed behind NAT / non-standard
  ports. Prefix note:
  the Terraform connection settings are `tls_insecure` / `api_token` /
  `ssh_user`; we avoid a generic `proxmox_*` prefix because the Proxmox product
  line also includes PBS/PMG; `*_storage_id` = the PVE storage holding VM disks,
  while the PBS backup repository keeps the term `datastore`.
- **Cloud-init VM user-data (Terraform, snippet-based)**: users/groups/
  password/ssh-key/sshd-hardening are injected at VM creation via a rendered
  `#cloud-config` snippet built as a Terraform object (`yamlencode`) in
  `terraform/stacks/cluster/modules/node/main.tf`, uploaded as a PVE snippet and attached with
  `user_data_file_id`. The config MUST set `hostname: <vm_name>` explicitly
  (custom user-data overrides the PVE-injected local-hostname). `ip_config`/
  `dns` stay inline on
  the VM resource. The snippet creates the `admin` user (`admin_user` /
  `admin_password`, empty => no admin user) AND root (`root_password` + the resolved
  root key), with `disable_root: false`, and sets `ssh_pwauthentication` off via
  the same key-only sshd hardening. The root SSH login policy is
  `vm_defaults.permit_root_login` / per-VM `permit_root_login`
  (`prohibit-password` default | `no`); with `no`, root's authorized key is not
  written (root password, if any, stays console-only). `admin_user`/`admin_password`/
  `root_password` and
  the root/admin keys are Terraform-only and fully decoupled from the PVE host's
  `host_ssh_identities`. sshd hardening is applied only
  when the VM has at least one authorized key (admin or root) AND the VM's
  effective `sshd_hardening_enabled` is true. This is the ONLY
  place VM users/hardening are configured — never in an image build.
  - **Per-instance `extra_runcmd`**: `vms.<name>.extra_runcmd` (optional
    `list(string)`) appends extra first-boot shell commands to the base
    template's `runcmd` **inside the same cloud-config document** (the base
    templates have an `${extra_runcmd_yaml}` hook). It MUST NOT be a separate
    cloud-init document/MIME part: cloud-init's cross-document merge treats
    `runcmd` as **last-wins**, so a second part silently DROPS the base's
    `runcmd` (mirror write / package install / guest agent) — verified on a live
    VM. cloud-init concatenates ALL runcmd items into ONE script, so a bare
    `set -e`/`exit` in one item would abort the rest: each item is therefore
    wrapped in a SUBSHELL by the renderer (`main.tf`), a failure records
    `/run/proxmox-iac-runcmd.failed` (and stderr), and the base templates append
    a sentinel that fails the runcmd if the marker exists (isolation + visibility
    — a failing GPU step no longer blocks the nvidia units or the base setup).
    Cloud-init families only (debian/rhel/suse/arch/kali/nixos); `none` /
    `freebsd` (nuageinit) / `windows` (cloudbase-init) are rejected by a
    plan-time validation. **GPU driver install/initialization is USER-MAINTAINED
    — this project does NOT ship it**: vendors (NVIDIA/AMD/Intel) and hardware
    models differ too much across OSes to maintain. Put your own commands in
    `extra_runcmd`. The only combination verified on real hardware is an NVIDIA
    RTX 3050 [10de:2582] on Debian (driver + nvidia-smi + nvidia-container-toolkit
    + a durable Docker runtime registration; reboot required; containers use
    `--runtime=nvidia -e NVIDIA_VISIBLE_DEVICES=all`, as the `--gpus all`
    shorthand hits a toolkit/cgroup-v2 quirk on Debian's Docker). The
    registration is a systemd path+oneshot pair (not a one-shot `nvidia-ctk`
    line), because the external `ansible-docker-stack-deployer` rewrites
    `/etc/docker/daemon.json` and drops `runtimes.nvidia`; see
    `docs/runbooks.md` -> GPU passthrough. AMD/Intel and
    other OS/vendor examples are illustrative only.
- **Automation paths** are named end-to-end flows, one Make target each
  (`host-bootstrap`, `vm-fleet`, `deploy`), documented in
  docs/runbooks.md -> Automation Paths. PVE-host and VM lifecycles are
  decoupled: `host-bootstrap` (Ansible: base + upgrade + NUT + PBS)
  runs before `vm-fleet` (Terraform: create VMs + backup jobs; `vm-fleet` is an
  alias of `apply`). `deploy` = `host-bootstrap` + `apply`. `make install` is
  the single control-node dependency entry point and calls the internal
  `ensure-*` targets (`ensure-python` / `ensure-sshpass` / `ensure-passlib` /
  `ensure-ansible-collections` / `ensure-keychain`), failing loudly if a
  dependency cannot be provisioned; the `check-*` / `keychain-fetch` /
  `verify-keychain-pin` targets are internal helpers, not part of the public
  API (`make help` lists only the public targets). Every SSH-consuming target is
  wrapped by the shared `scripts/run-with-ssh-agent.sh`: it sources the prepared
  agent (internal `agent-fallback`, forced for Terraform and gated on the
  `agent-needed` permission probe for Ansible) and retries once on a refused-key
  failure. The agent is started/reused by the Make targets themselves
  (`keychain agent start --eval`), so no manual `eval` is needed.
- **PVE RBAC (Ansible-owned)**: the pve role's `rbac` slice owns ALL PVE-side
  RBAC on day-0: (a) the **`terraform@pve` bootstrap API token**, granted a
  least-privilege **custom role** (`TerraformProvisioner`): all VM.* + Datastore.*
  + `Sys.Audit`, plus the PVE 9 privileges the bpg provider needs to create
  VMs: `SDN.Audit`/`SDN.Use` (attach a bridge), `Sys.Modify` (set VM `tags`,
  the provider always adds `vm_base`), and `Mapping.Audit`/`Mapping.Use`
  (PCI passthrough resource mappings). `VM.Monitor` was dropped (removed in
  PVE 9). The provider manages no RBAC, so no `Permissions.Modify` is needed),
  whose secret is persisted to the gitignored
  `terraform/envs/<unit>/ansible.auto.tfvars`; and (b) the operator
  **`<host_ssh_identities.admin.user>@pam`** PVE identity -> Administrator (ACL at `/`). The OS
  users are created by the `users` slice; the `ansible` OS user deliberately
  gets NO PVE identity. Terraform only consumes `api_token` and never creates
  users/ACLs/tokens (no import / self-reference problem); pvesh/pveum never
  creates PAM OS users (OS-layer, Ansible users slice does).
- **PVE online upgrade (pve role upgrade slice)**: guarded dist-upgrade
  (fresh-install guard) + kernel-change reboot; once the newest kernel is
  booted it also purges Proxmox kernels older than the running one
  (`remove_old_kernels`).
- **PVE host networking (pve role base slice)**: every `vmbr*` bridge is
  made VLAN-aware (re-rendered idempotently). Applying is intentionally left
  to the operator — `ifreload -a` from the console or at reboot — NEVER
  reloading the management bridge mid-play (that would drop the SSH session).
- **PCIe/GPU passthrough (pve role passthrough slice, opt-in)**: BIOS
  prerequisites (vmx/svm CPU virt + `/sys/kernel/iommu_groups` + dmesg
  DMAR/AMD-Vi) are detected BEFORE any change; if missing it **warns and
  skips** the whole setup (no kernel cmdline / VFIO changes). The operator
  declares devices in `pcie_passthrough_devices`
  (`host_vars/<host>/main.yml`); the slice derives
  the host vfio binding from each `vendor_device` AND registers a **PVE resource
  mapping** per device (named after it) via `pvesh`. The `subsystem-id` and
  `iommugroup` mapping properties are **auto-detected from sysfs** (PVE rejects a
  mapping lacking `iommugroup` when a VM references it). The vfio blacklist is
  **auto-derived** from the declared devices: only drivers that *exclusively*
  own passed-through devices are blacklisted; a driver that also owns a
  non-passthrough device (boot NVMe/SATA/console GPU/NIC/onboard audio) is
  skipped and an explicit `vfio_blacklist_drivers` naming one is a **hard
  failure** unless `vfio_blacklist_allow_host_shared_drivers: true` (dangerous).
  vfio-pci is loaded
  **early from the initramfs** (`/etc/initramfs-tools/modules` + a
  `/etc/modules-load.d/vfio-pci.conf` drop-in) so it claims the functions before
  `nouveau`/`snd_hda_intel`; the slice does NOT reboot — that stays an operator
  step. All host/PCI work stays in this one slice.
  - **Resource-mapping bridge (Ansible -> Terraform)**: the `mapping_bridge`
    task (`terraform/envs/<unit>/passthrough.auto.tfvars.json`, gitignored, auto-loaded by
    Terraform) exports the cluster-wide PCI + USB mapping tables as
    `var.pci_mappings` / `var.usb_mappings`. It is generated by the `base`
    slice (via `terraform_bridge`) and refreshed by the `passthrough` slice
    right after mappings change. VMs reference a device by **name** through
    `vms.<name>.passthrough = [{ name = "gpu" }, { name = "gpu-audio" }, { name
    = "zigbee", kind = "usb" }]` — no raw BDF and no `hostpciN` indexing
    (kind "pci" entries are expanded to sequential `hostpciN`, kind "usb" to
    `usb` mappings). `modules/node` validates at plan time that each name exists
    in the right table AND belongs to the VM's node; the raw `hostpci` list stays
    as an escape hatch. Multiple GPUs = multiple uniquely named mappings; naming
    should be role/model based, never BDF based. A mapping name resolves to
    exactly one device, and a physical device is single-owner (VFIO): a
    plan-time `check` warns when two VMs on a node claim the same mapping (safe
    only as a deliberate time-share; else SR-IOV/vGPU/network-share). A device
    that genuinely cannot be isolated (host-critical IOMMU-group co-member) or
    whose built-in driver cannot release it is NOT force-passed: reseat/re-scope,
    fall back to SR-IOV/vGPU/USB/network-share, or keep it on the host —
    `pcie_acs_override` is a documented MANUAL last resort (security compromise)
    that the role never sets. Two **advisory prechecks** run each time (warn by
    default, `-e pcie_passthrough_strict=true` to fail): IOMMU-group viability
    (a group co-member not in `pcie_passthrough_devices`) and built-in drivers
    (`vfio_pci` built-in -> `options vfio-pci ids=` ignored; an in-tree driver
    built-in -> `blacklist` ineffective). They never change the host; ignoring
    them surfaces later as `Error: VM start`.
  - Terraform no longer hardcodes the mapping in `hostpci`
    (`hostpci.id` needs root creds — incompatible with the `api_token`
    provider, so `mapping` by name is the mechanism). Targets:
  the **storage VM `storage-1` (HBA mapping) manages all ZFS** — a
  Debian 13 guest running ZFS 2.4 (trixie-backports) + 45Drives Houston UI on
  Cockpit; the PVE host does NOT run ZFS/ZED by default, and no ZFS module is
  added (the only opt-in PVE-host ZFS usage is a ZFS-backed PBS datastore,
  `pbs_datastore_fs: zfs`); the **docker host VM gets the GPU** (separate `gpu` +
  `gpu-audio` mappings, since one PVE mapping resolves to a single device).
- **Deferred PVE features (extension interface reserved, NOT implemented)**:
  cluster / multi-node / corosync / Ceph / HA groups / watchdog (IPMI/NMI).
  `pve/tasks/main.yml` documents the reserved tags and the add-one-import wiring
  so they can be introduced later without restructuring. ZFS is NOT managed on
  the PVE host in this operator's default setup (the storage VM `storage-1`
  owns it via HBA passthrough); the only supported PVE-host ZFS usage is the
  opt-in ZFS-backed PBS datastore (`pbs_datastore_fs: zfs`).
- **NUT (power)**: single-UPS master-slave model. Only the PVE host runs the
  `pve` role's **nut** slice (netserver). NUT slaves are **self-managed** on
  their own devices (HAOS integration, TrueNAS UI/API, manual RPi config) and
  connect to the master over TCP 3493 with the low-privilege `slave` account
  defined in `upsd.users`. The shared `vault_nut_slave_password` is auto-generated,
  stored in the encrypted vault, and printed at the end of the run so operators
  can distribute it to slaves.
- **Secrets**: all `vault*.yml` files are **gitignored** (NOT committed) —
  secrets stay local-only on the control node; only the `*.example` templates
  (`host_vars/example/vault.yml.example`) are committed. The vault password
  stays OUTSIDE the repo at `~/.config/projects/proxmox-iac/ansible_vault_password`.
  Auto-generated secrets (e.g. NUT passwords) are written by the role on the
  controller, accumulated in a `generated_secrets` fact, and printed in a
  unified summary at the end of the run. `vault_pbs_backup_password` stays
  Ansible-generated (vault) — Terraform's backup jobs reference storage IDs
  only, so **no shared secret layer is extracted**; if a future PBS storage
  migration to Terraform needs the password, extract a shared secret
  generation layer FIRST (recorded as
  roadmap TODO).
- **Local-only operator config**: `group_vars/pve/vars.yml` (PVE operator entry
  point) is **gitignored (NOT committed)** like `hosts.yml`; its committed
  template is `vars.yml.example` next to it. Copy the example for new setups;
  secrets still belong in the vaults, never in vars.yml.
- **Secrets & state protection (Terraform / OpenTofu)**: the repo runs the same
  `terraform/` tree under either tool (`make … TF=terraform|tofu`).
  - **OpenTofu** gets client-side state/plan encryption from the generated
    `terraform/encryption.auto.tofu`. Because it is a `.tofu` file, OpenTofu
    loads it and **Terraform ignores it** — no conditional HCL. `make encryption`
    (run by `init`) renders it from a committed
    `terraform/templates/encryption.<provider>.tofu.tpl`; the generated file is gitignored.
    The **default** provider is `pbkdf2` (local passphrase + AES-GCM,
    `enforced`); `pbkdf2-migrate` / `pbkdf2-rollback` convert state to/from
    plaintext. The passphrase lives OUTSIDE the repo
    (`~/.config/projects/proxmox-iac/state_encryption_passphrase`), created once
    by `make state-key` (never overwritten; back it up). **`openbao`** (remote
    self-hosted KMS via the Transit engine) is an **available but opt-in,
    non-default** alternative — `templates/encryption.openbao.tofu.tpl` plus transition
    templates (`openbao-migrate` / `openbao-rollback` /
    `pbkdf2-to-openbao` / `openbao-to-pbkdf2`), selected with `ENCRYPTION=<name>`
    (`BAO_ADDR` / `BAO_TOKEN`; the OpenBao server itself is OUTSIDE this repo).
    All plaintext/PBKDF2/OpenBao transitions are verified (see
    `docs/runbooks.md`).
    **Terraform** has no client-side encryption and relies on a remote backend
    with encryption at rest. `admin_user`/`admin_password`/`root_password` stay
    `sensitive` (display redaction only). **Passwords are hashed before reaching
    the cloud-init snippet**: `modules/node/scripts/hash_password.py` computes a
    deterministic-salt SHA-512 crypt hash at plan time (needs `python3` +
    `openssl`) and the user-data uses `hashed_passwd` (cloud-init) / `passwd`
    (FreeBSD nuageinit) — the snippet never contains the plaintext. The
    plaintext remains in `terraform/envs/<unit>/terraform.tfvars` and state, so state encryption still matters.
  - **State backend is the operator's choice** (`TF_BACKEND=local|s3`, default
    `local`; never forced). `make backend` generates the gitignored
    `terraform/envs/<unit>/backend.tf (generated by root.hcl)` (the `local` backend keeps state under
    `terraform/state/`); `s3` covers AWS S3 and any S3-compatible store
    via `terraform/backends/s3.tfbackend`. Full design:
    `docs/design-secrets-state.md`.
  - **Provider locks are per tool** (`.terraform.lock.hcl.terraform` /
    `.opentofu`); the active `.terraform.lock.hcl` is gitignored and restored by
    `make lock-restore` (`make lock-save` records after `init`).
- **Package mirror (pve role `mirror` slice, PVE host)**: configures the PVE
  host's **Debian archive** sources (deb.debian.org / security.debian.org,
  one-line and deb822, TUNA by default via `package_mirror_provider: tuna` in
  `group_vars/pve/vars.yml`, selectable `ustc` or a custom
  `package_mirror_base_url` ROOT). Proxmox repositories (enterprise /
  no-subscription) are NEVER redirected. Enabled when `package_mirror_provider`
  is a known preset OR `package_mirror_base_url` is set; both empty => official
  repositories are kept as-is (`package_mirror_base_url` takes precedence over
  `package_mirror_provider`). VM guests get their own mirror from the Terraform
  `vm_mirrors` object (three categories) plus a `mirror_sites` name=>URL table:
  `vm_mirrors.package` is keyed per PACKAGE MANAGER (apt / pacman / suse / rhel /
  freebsd) and each value is a `mirror_sites` KEY (`""` => official), deliberately
  not merged. Debian writes `/etc/apt/mirrors/*.list` explicitly so the override
  survives the image recreating them; the RHEL guest uncomments each repo's
  upstream `#baseurl`, swaps its host to the chosen site and fixes the
  distro-specific path prefixes (Fedora `/pub/fedora/linux`, CentOS Stream
  `/$contentdir`); FreeBSD writes `<site>/freebsd-pkg` to
  `/usr/local/etc/pkg/repos/FreeBSD.conf`. `vm_mirrors.docker_registry` (list)
  applies to EVERY VM: Docker families get `/etc/docker/daemon.json`
  `registry-mirrors`, while the RHEL family (which installs `podman-docker`, not
  Docker Engine) gets a podman
  `/etc/containers/registries.conf.d/99-mirror.conf` drop-in instead.
  `vm_mirrors.github` (optional proxy ROOT) is written to `/etc/gitconfig`
  `url.insteadOf`. All default empty (official); note TUNA does not mirror
  `rocky`/`freebsd-pkg`. Base-image downloads are variabilized by
  `vm_image_mirror_root` + per-entry `mirror_path`, but it defaults **empty**
  because public mirrors host package repos, NOT cloud images (USTC returns 200
  with 0 bytes for image paths) — so catalog entries carry explicit `url`s.
- **PVE apt sources**: repository configuration (enterprise removal + all
  Proxmox enterprise sources incl. ceph, then no-subscription enable) is owned
  by the **`pve` role's base slice**. The no-subscription repo is served over
  **http** (the `download.proxmox.com` CDN certificate does not cover that
  hostname; packages are GPG-signed). `proxmox-backup-server` is NOT in
  `pve-no-subscription` on PVE 9 — the pbs slice adds the dedicated
  `pbs-no-subscription` repo (`download.proxmox.com/debian/pbs`) before
  installing PBS.
- **PBS (backup)**: Proxmox Backup Server runs **locally on the PVE host**
  (pve role pbs slice). PBS runs **only** when a datastore is configured.
  Default datastore path is `/mnt/pbs_datastore`; `pbs_datastore_fs` (default
  `ext4`, allowed `ext4`/`xfs`/`zfs` — asserted) selects the backing model:
  `ext4`/`xfs` are block-device filesystems enabled by `pbs_datastore_device_id`
  (the stable `/dev/disk/by-id` name — never the filesystem UUID, which changes
  on `mkfs`) and mounted by that by-id path via fstab
  (`defaults,noatime,nofail`); `zfs` instead
  requires a **pre-mounted ZFS dataset** at `pbs_datastore_path` (create the
  zpool/dataset yourself, `pbs_datastore_device_id` stays empty, no fstab
  mount — the role asserts the path is a mounted ZFS dataset). Repositories
  should live on a dedicated internal disk or external PSSD — never on the
  system disk by default. The role never formats by default; the idempotent
  opt-in `pbs_datastore_format` runs `mkfs` via `community.general.filesystem`
  when the device is unformatted or holds a different filesystem, and
  `pbs_datastore_format_force` extends it to wipe an already-correct device.
  It refuses to format a mounted device and is meant as a one-shot `-e` flag
  rather than a persisted host var.
  - The dedicated **`backup@pbs`** user (`pbs_user`, `DatastorePowerUser`
    ACL = `pbs_role` on the datastore) is created by the pve role. The role
    MUST include `Datastore.Prune` (PowerUser prunes OWNED backups), because
    the Terraform backup job's `prune-backups` step fails the whole job when
    the storage identity lacks it (`DatastoreBackup` only allows backup/
    restore). Its password is auto-generated into `group_vars/pve/vault.yml`
    (`vault_pbs_backup_password`) and printed at run end.
  - **PVE-side storage registration is Ansible** (pve role pbs slice): the
    local PBS datastore is registered AUTOMATICALLY as PVE storage id
    `pbs_local_storage_id` (`pbs-local`), fingerprint read from the local
    PBS cert — no operator config needed. Only local PBS is supported (no
    remote repos). Credentials: `pbs_user` (`backup@pbs`) + vault
    `vault_pbs_backup_password`; no tfvars mirroring.
  - **Per-VM backup jobs are created by TERRAFORM** (`proxmox_backup_job`):
    each VM declares `backup = { storage, schedule?, keep_daily?,
    keep_weekly?, keep_monthly? }` in the `vms` map of `terraform/envs/<unit>/terraform.tfvars`.
    Defaults: snapshot/zstd, nightly `02:00` (PVE systemd-calendar event, NOT
    cron), GFS retention (`keep_daily=7`, `keep_weekly=4`, `keep_monthly=3`).
- **VM images (Terraform image import — NO Ansible templates)**: Terraform owns
  the whole image lifecycle. The catalog is `vm_images` in
  `terraform/stacks/cluster/images.tf`; each VM selects one via `vms.<name>.image`. Supported
  OSes: Debian / Ubuntu / Rocky / Fedora / CentOS Stream / openSUSE /
  Arch / Kali / FreeBSD, plus NixOS (separate builder). `method = "import"`
  downloads an uncompressed qcow2 and imports it via `disk.import_from`; `method
  = "iso"` imports via `disk.file_id` and optionally prepares the archive on the
  host (`prepare = "xz"` for FreeBSD's `.qcow2.xz`, `"tar-qcow2"` for Kali's
  `.tar.xz`) or uses a prebuilt image (`prepare = "none"`, NixOS). The image
  storage (`image_storage_id`, default `local`) must expose `Import` + `Iso`
  content; PVE download-url rejects `.qcow2`/`.xz` names for iso content, so
  those files use `.img`. There is NO
  `virt-customize` / `qm template` / clone; the first-boot customization
  (timezone / NTP / mirror / packages / qemu-guest-agent / a one-time machine-id) lives in
  the per-OS-family cloud-init user-data. The family default package list is the
  8 base tools (`wget` / `curl` / `sudo` / `vim` / `htop` / `rsync` /
  `qemu-guest-agent` / `ca-certificates`) **plus a container engine and its
  compose/builder CLI** chosen per family: `docker.io` + `docker-compose` +
  `docker-buildx` (debian/ubuntu/kali; Debian-native `docker compose` / `docker
  buildx` plugins, so a Docker host is usable without Docker CE), `docker` +
  `docker-compose` + `docker-buildx` (suse/arch), `podman-docker` +
  `podman-compose` + `buildah` (rhel — the RHEL repos ship no Docker engine, so
  the docker CLI is a podman shim; podman has no buildx, `buildah` is the
  builder), and `podman` + `buildah` + `sysutils/podman-compose` (freebsd —
  installed by port origin because `podman-compose` ships as a Python-flavored
  `py3XX-` package). NixOS is declarative: its image bakes
  `virtualisation.docker.enable` (nixpkgs `docker` bundles the buildx/compose
  plugins) + the base tools in `ansible/nix-flake`, so its Terraform-side
  `packages` list is intentionally empty (ignored — NixOS packages come from the
  image; use the first-class `vms.<name>.nixos` block, below, for per-VM
  packages). A per-VM `packages = [...]` overrides the family
  list. FreeBSD 15.1 uses **nuageinit** (not
  cloud-init): it needs a v2 network-config and writes the sshd hardening from
  `runcmd`; its base packages are installed with `pkg` and `qemu-guest-agent` is
  enabled (so `agent_enabled` is `true` like the other families). Never add a
  new device role/playbook for a VM OS — extend the Terraform catalog instead.
  NixOS is the only image still built by Ansible
  (`make nixos-images`, `nixos_templates.yml`): it is COMPILED with
  nixos-generators inside a **dedicated, disposable builder LXC** on the PVE
  host (`nixos_builder_*` knobs; the LXC template is chosen by PATTERN so no
  point-release is pinned), which keeps `/nix`, the `nixbld` users and the
  build off the hypervisor, bind-mounts `vm_image_iso_dir` (zero transfer) and
  is destroyed after the build unless `nixos_builder_keep`. Nix +
  `nixos-generators` are installed automatically INSIDE that container (no
  control-node Nix toolchain). Images land in `vm_image_iso_dir` for Terraform
  import. TWO modes: the **shared fallback**
  (`vms.<name>.image = "nixos-generic"`, one image from the `nixos_templates`
  shared flake output) and a **dedicated per-VM image** declared with the
  first-class `vms.<name>.nixos = { packages, docker }` block (image
  `<name>.img`, built from the generated bridge
  `ansible/nix-flake/generated/vms.json`, which `make nixos-sync` writes
  from `terraform console`). Each VM MUST set EXACTLY ONE of
  `vms.<name>.image` / `vms.<name>.nixos` (validated). The flake ref MUST be a
  local `path:` ref (the generated bridge is gitignored, so a git-based ref
  cannot see it); the playbook copies the shipped flake (`ansible/nix-flake`,
  nixpkgs pinned to `nixos-unstable`) into the container and builds
  `path:/root/nix-flake/nix-flake#<attr>` (`nixos_templates[].flake_ref` provides
  the attribute; `vault_nixos_flake_ref`). No sshd hardening / users / password
  in any image — those belong to the Terraform cloud-init user-data at VM
  creation.
- **VM node-exporter (prometheus-node-exporter)**: installed + enabled by
  default in every cloud-init VM (debian / kali / rhel / suse / arch / freebsd)
  from the per-OS cloud-init user-data; NixOS bakes it declaratively into the
  image (`services.prometheus.exporters.node.enable`, fed through the same
  generated bridge). Controlled by `vm_defaults.node_exporter` (default
  **true**) with a per-VM `vms.<name>.node_exporter` override; `false` omits the
  cloud-init block entirely (nothing installed, no service). `os = "none"`
  (TrueNAS/OpenWrt) and `windows` are skipped (no cloud-init). FreeBSD installs
  the port origin **`sysutils/node_exporter`** (renamed from the now-gone
  `sysutils/prometheus-node-exporter`); the service is `node_exporter`. The PVE
  host's own node-exporter stays Ansible-owned (`install_node_exporter`). GPU
  metrics are NOT node-exporter's job and are out of scope here — the external
  container-stack project owns any GPU exporter container.
- **Guest OS upgrade policy (`unattended-upgrades`-class + node-exporter metrics)**:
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
  `node_os_security_upgrades`, `node_os_reboot_required` to the node-exporter
  textfile dir; `notify` never applies. The alarm rules / scrape targets live in
  the external container-stack project (file_sd). NOTE (apt): Debian 13's
  `mirror+file://` sources make `apt list --upgradable` show "unknown" (suite
  lost), so the apt script derives the security count from the built-in
  node-exporter `apt` collector (`apt_upgrades_pending{origin=~".*security.*"}`),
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
  guest, or re-run cloud-init). Memory (`memory_mb`) is separate and takes
  effect on the next VM reboot.
- **VM console (noVNC / xterm.js / SPICE)**: two booleans, set per VM
  (Terraform: `vm_defaults.console` + per-VM `vms.<name>.console`). `xtermjs`
  (default **true** for OS families that expose a serial console; **false** for
  `windows`, whose client OS has no usable interactive serial console) adds the
  serial device (`serial0`) for **xterm.js**, which
  is independent of the display; `spice` (default **false**) selects the display
  — `qxl` (**SPICE**) vs `std` (**noVNC**) — so noVNC and SPICE are mutually
  exclusive. noVNC is built into PVE and needs only the VGA display. The
  image-import model does not bake `spice-vdagent`; install it in the guest if
  you need GUI clipboard / dynamic resolution (SPICE audio is added
  automatically). The NixOS flake keeps `console=ttyS0` plus
  `getty@tty1`/`serial-getty@ttyS0` (both `Restart=always`) so both consoles are
  usable. The serial line is **single-client**: a leftover `qm terminal` (Ctrl+O
  to exit) or a second serial viewer blocks xterm.js.

## Roadmap / Future Work (decided, not yet implemented)

- **Secrets & state protection — deferred follow-ups (design:
  `docs/design-secrets-state.md`)**: Phases 1-2 are implemented (see the
  "Secrets & state protection" convention bullet). The `openbao` key provider is
  implemented as an **opt-in, non-default** option (templates only; the OpenBao
  server lives outside this repo). Remaining: additional backends
  (`gcs` / `azurerm`) and optional `bitwarden-secrets` / `vault` providers for
  app secrets — note those do **not** keep values out of state. `ephemeral` +
  write-only remains blocked by bpg/proxmox (no write-only attribute for the
  cloud-init snippet / VM admin fields).
- **Windows guests via cloudbase-init (scaffolding landed)**:
  Windows is not cloud-init native; PVE uses **cloudbase-init** with
  `citype=configdrive2` (the default for Windows ostypes). The Linux
  image-import + cloud-init first-boot model does NOT apply: there is no free
  ready-made Windows cloud image and no offline (preprocessor-time) way to
  install cloudbase-init / the guest agent. Build the golden image by hand
  (Windows install + VirtIO drivers + cloudbase-init + qemu-guest-agent, then
  sysprep), convert it to `.img` (e.g. on Hyper-V), upload it to the PVE `iso`
  storage, and import it by Terraform (`method = "iso"` + `prepare = "none"`,
  disk placed as `<name>.img`; the content may be qcow2/raw/vhdx/vmdk — PVE's
  `qm disk import` auto-detects it, no conversion). Landed so far: the `windows`
  user-data family + `windows-11` catalog entry, per-VM
  `tpm = true` (TPM 2.0), `bios = "ovmf"` with opt-in `secure_boot = true`
  (OVMF pre-enrolled keys; OFF by default — Win11 installs/boots without it).
  An end-to-end test still needs a hand-built image. macOS is out of scope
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
  exists at `<image_storage_id>:iso/<file_name>` on the node and fails with an
  actionable message (instead of a cryptic disk-import error). `prepare` is only
  needed for ARCHIVES (`"xz"` / `"tar-qcow2"`, downloaded + unpacked on the
  host); a prebuilt disk is placed as `.img` (content auto-detected).
- **Container stacks on Docker host VMs — ownership split**: Terraform owns
  the **clean node** (VM lifecycle, static IP, cloud-init user-data, guest
  agent); the Docker container stack (networks, volumes, images, compose
  files, config/secrets) is deployed by the external project
  `ansible-docker-stack-deployer` — NOT by adding per-container Terraform
  resources.
- **NetBox sync (Direction A — one-way from tfvars)**: decision made. Keep
  `terraform/envs/<unit>/terraform.tfvars` as the single source of truth (IPAM). When a NetBox
  instance exists (future, running inside the container stack), Terraform
  writes IPAM/DCIM objects **one-way** into NetBox
  (`netbox-community/netbox` provider) from the same `vms` map. Ordering in
  `deploy`: apply (creates VMs) → external stack deploys NetBox →
  second Terraform pass syncs NetBox objects. DNS record sync is covered by
  the "DNS authoritative layer" item below. Direction B (NetBox as the actual
  source of truth driving tfvars) is explicitly deferred for now.
- **DNS authoritative layer (options pending decision)**: the home router /
  AdGuard forwarders do NOT support RFC 2136 dynamic updates, so "DNS records
  as code" requires an authoritative node. Two candidate options, NOT yet
  decided:
  - **Option A — RFC 2136**: run **Bind9/NSD** as the authoritative `.internal`
    master (in the container stack); forwarders become pure forwarders;
    Terraform manages records via `panubo/dns` / `hashicorp/dns`
    (RFC 2136 + TSIG, incl. PTR).
  - **Option B — REST**: run **PowerDNS** (authoritative) and manage zones
    and records via `pan-net/powerdns` (REST, auto-PTR via `set_ptr`).
  - Either way, AdGuard Home keeps its own REST API / management for its
    rewrites. Decide when NetBox sync is implemented.
- **PBS provider migration (TODO)**: evaluate moving PBS-side object
  management from Ansible CLI to a community PBS provider (`yavasura/pbs`):
  migrate **`pbs_user` (`backup@pbs`) + `pbs_acl` (DatastorePowerUser)**
  first (non-destructive), optionally `pbs_datastore` registration. Keep
  OS-level work (datastore device mount/fstab, systemd services) and the
  PVE-side storage registration in Ansible. **The vault→Terraform password
  flow must be solved FIRST** (extract a shared secret generation layer) before
  any Terraform-side PBS resource that needs `vault_pbs_backup_password`. Adopt only
  after the NetBox two-pass Terraform flow works.
- **ZFS-backed PBS datastore (supported via `pbs_datastore_fs: zfs`)**: the
  datastore path must be an operator-created, **pre-mounted ZFS dataset** (no
  fstab mount, `pbs_datastore_device_id` stays empty, asserted by the role).
  This is the only supported PVE-host ZFS usage — it is opt-in and does not
  change the default "PVE host runs no ZFS/ZED" setup.
- **PVE HA (future, design doc only)**: goal = real failure self-healing across
  multiple PVE hosts (shared storage + PVE cluster + `ha-manager`). NOT
  implemented — see `docs/design-pve-ha.md` for the full phased design. Planned
  path (reserved slices `cluster` / `ha` / `watchdog` / `ceph` already
  documented in `pve/tasks/main.yml`, NOT implemented):
  - **Phase 0 — multi-node WITHOUT cluster** (usable today): add a second PVE
    host to `ansible/inventory/hosts.yml` + a `host_vars/<host>/` pair; gives
    capacity + per-VM placement. Already supported end-to-end: per-host role
    runs, the per-node `nodes`/provider aliases in `terraform/`, VM `node_name`,
    `nodes.<node>.host` SSH prechecks. No live migration, no self-heal.
  - **Phase 1 — `cluster` slice** (corosync): ordered orchestration play
    `pve-cluster.yml` (probe leader, `pvecm create` on leader, `pvecm add` on
    the rest, idempotent via `pvecm status`), gated default-off
    (`pve_cluster_enabled`), run during day-0 BEFORE creating VMs (joining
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