# Ansible: PVE host management

Playbooks `ansible/playbooks/bootstrap.yml` + `ansible/playbooks/site.yml` and role
`ansible/roles/host` orchestrate the ONE managed device (the PVE hypervisor host). Conventions and the operator-facing
contract for the Ansible side live here; procedures are in `runbooks.md`.

## Playbook & role structure

- **Two playbooks + one role for the single managed device (PVE)**:
  `bootstrap.yml` probes root/iac and runs the `users` slice to create the
  `iac` account; `site.yml` uses the static `iac` connection from
  `group_vars/all` and runs `roles/host`. The role's `tasks/main.yml` dispatches
  per-concern task files via **static `import_tasks` + tags** (tag
  inheritance): umbrella `--tags base` runs the whole base;
  per-concern tags (`time` / `sshd` / `repo` / `nag` / `monitoring` /
  `datacenter` / `rbac` / `network`) target one slice; `users` runs in
  `bootstrap.yml`, not in
  `site.yml`; other slices keep a single noun tag
  (`upgrade` / `nut` / `pbs` / `passthrough`). Adding a slice =
  add one task file + one `import_tasks` line in `main.yml` (reserved future
  slices: cluster / ceph / ha / watchdog are documented there, NOT implemented).
  `make pve` runs `bootstrap.yml` first, then `site.yml`.
- **All device logic lives in the single `roles/host` role** (one role for the one
  managed device): `roles/host/tasks/*.yml` plus the `pve_*` role-internal
  variables. Do NOT introduce a shared `common` role.

## Connection selection (per-host probe)

- **Connection selection (bootstrap probe, then static iac)**: `bootstrap.yml`
  starts with a localhost play that probes EVERY host in `groups['all_clusters']`
  and picks a working credential per host, in order: `root` password
  (`vault_host_root_password`), `root` key via the Keychain ssh-agent, `iac`
  password (`vault_host_iac_password`), then `iac` key via the Keychain
  ssh-agent. All key probes use `BatchMode`; root/iac KEY auth always goes
  through the agent. `make ssh-agent-load` loads the PVE OS-user private keys;
  the private-key paths are recorded explicitly in the per-host `main.yml`
  (`host_{iac,admin,root}_ssh_privkey_file`). A host with no working credential
  fails loudly. The chosen bootstrap vars are injected with `add_host`, so
  `bootstrap.yml` can create the iac account even on a root-only host.
  After bootstrap, `site.yml` uses the static `ssh_identity: iac` wiring from
  `group_vars/all` (`ansible_user` / `ansible_become` / key/password), exactly
  like the other IaC projects. `hosts.yml` does NOT set a connection user;
  the fallback `remote_user = iac` lives in `ansible.cfg`.
  Password auth is non-interactive via `sshpass`; `deploy` is idempotent and
  re-runnable. `hosts.yml` is local-only (gitignored, like `host_vars/`); the
  committed template is `inventory/hosts.yml.example` (the group skeleton, with no
  host entry); `make prep HOST=<host> IP=<address>` scaffolds the
  inventory entry, `host_vars/<host>/` and the encrypted vault in one step (an
  omitted IP writes the `CHANGE_ME_HOST_IP` placeholder, which the PVE
  preflight rejects until replaced).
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
  Terraform targets (`create`/`destroy`) force a
  proactive agent prepare; Ansible targets
  (`pve`/`upgrade`/`nixos-images`) probe the configured
  private-key permissions and only start the agent when OpenSSH would refuse one
  (e.g. the WSL `/mnt/c` mount). Every SSH-consuming target is wrapped by the
  shared, project-agnostic `scripts/run-with-ssh-agent.sh`, which retries once on
  a refused-key failure as a safety net; the bpg provider uses `agent = true`,
  and the precheck `ssh` also uses the agent. The key is the one matching
  `ssh_keys.iac.pubkey`. Key loading stays in the Ansible
  playbook (NOT in Keychain) because Keychain cannot bypass OpenSSH's permission
  check for the `0700/0755` keys on the WSL `/mnt/c` mount; its stdin fallback
  (`ssh-add - < key`) is a gated escape hatch: `AGENT_ALLOW_INSECURE=1` plus a
  passphrase-protected key, an expiry after `agent_key_lifetime` (default `8h`),
  and a warning on every use. `make ssh-agent-load` / `make agent-setup` remain as
  explicit operator conveniences. Keychain is installed from the upstream release
  (pin + SHA256; not vendored; GPLv3).
  The NixOS image flow builds inside a disposable builder LXC on the PVE host:
  the container installs `nix` + `nixos-generators` itself, so no Nix toolchain
  is needed on the control node.
  The project does
  NOT preset `PermitRootLogin`; sshd hardening (`PasswordAuthentication no` +
  `PermitRootLogin <sshd.permit_root_login>`, with `sshd.permit_root_login` from
  `host_vars/<host>/main.yml` set to `prohibit-password` (default) or `no`) is
  applied only when the effective value
  differs, via `/etc/ssh/sshd_config.d/99-security-hardening.conf` (same
  filename as the cloud-init hardening in VMs). Root PASSWORD login stops
  working after hardening (one-shot); a root KEY survives it.

## Probe & bootstrap host targeting

## Ansible conventions: probe & bootstrap host targeting

Shared by the `*-iac` repos; keep this chain statically resolvable so
`--syntax-check` stays clean:

- **Control-node-only plays** (preflight, the SSH probe, `host_keys`,
  `ssh_agent_load`) use `hosts: localhost` + `connection: local` — never
  `hosts: all` + `connection: local`.
- **The action play that follows a probe** targets a host/group that resolves
  from the static inventory. Never target a dynamic-only group: it forces either
  an empty-group declaration in the inventory or a `--syntax-check`
  "Could not match supplied host pattern" warning.
- **Single-host bootstrap** targets the probed host **by name**, with a safe
  default — `hosts: "{{ bootstrap_host | default(groups['<group>'] | default([]) | first | default('', true)) }}"` —
  and `make <target> HOST=<name>` passes `-e bootstrap_host=<name>`.
- **Multi-host bootstrap** targets the real inventory group. `add_host` only
  injects the probed identity/vars onto a host already present in the inventory;
  it never creates a play target.


## Standard users (PVE host)

- **Standard users (Ansible side, PVE host)**: the `iac` automation user
  (always, key-first, NOPASSWD sudo; a password is generated only when no iac
  public key is set. Its public key is REQUIRED while
  `sshd.hardening` is true — hardening sets
  `PasswordAuthentication no`, so without a key the user would be unreachable;
  with hardening off the key is optional and password login is the fallback).
  `iac` is the ONE automation account: Ansible (config management) and Terraform
  (bpg provider node access: exec/sftp for snippets, disk import and image
  preparation) both use it, so there is one UID, one key and one sudoers entry —
  NEVER root. An `admin` user (password sudo) exists when `create_admin_user`
  is set (the admin identity's `user` required) — it ALWAYS gets a password
  (generated when empty) plus any configured key — and a **root SSH key**
  (`ssh_identities.root.pubkey`, key-only root). Root key login is
  governed by `sshd.permit_root_login` in `host_vars/<host>/main.yml`
  (`prohibit-password` default |
  `no`): with `no`, root
  SSH is disabled, the root key is NOT installed, and a configured root key
  triggers a warning (root stays reachable via console/sudo). The `iac`
  automation account gets **both** SSH restriction layers: `restrict`
  on its authorized_keys entry (key-level: no PTY, no agent/TCP/X11
  forwarding, no `~/.ssh/rc`) AND an equivalent per-user
  `Match User iac` block in the sshd hardening drop-in
  (`PermitTTY` / `AllowAgentForwarding` / `AllowTcpForwarding` / `X11Forwarding` /
  `PermitUserRC` all `no`; user-level, covers future keys too). No `from=` pin
  (the control-node address is not fixed). `admin`/root stay interactive. Ansible
  (pipelining, no PTY) and the bpg provider (exec/sftp) are unaffected.
  The
  iac/admin users use the **UID:GID allocation scheme** (fixed
  numeric identities, kept explicit in `host_vars/<host>/main.yml` as
  `users.admin.uid`/`users.admin.gid` (default 5000) and
  `users.iac.uid`/`users.iac.gid` (default 6000)):
  5000:5000 is the **shared data
  identity** (the human admin user) — the SAME uid:gid on the PVE host and inside
  every VM (Terraform `admin_uid`/`admin_gid`, default 5000) so shared data (e.g.
  NFS exports) keeps consistent ownership — and 6000..6499 is reserved for
  service/automation accounts (host-only). Each user gets a same-named primary
  group with the matching GID, so ownership stays stable across rebuilds/hosts and
  the human user never collides with the automation account (root is always UID 0).
  User-facing
  per-host values (`create_admin_user`, `sshd.hardening`, the SSH
  identity account names and key paths) are consolidated in
  `inventory/host_vars/<host>/main.yml` (operator-maintained; see the example).
  The shared SSH connection wiring (`ssh_identities`)
  lives in `inventory/group_vars/all/main.yml`. Only credentials stay in
  the encrypted per-host `vault.yml` (`vault_host_root_password`, the generated
  `vault_host_{admin,iac}_password`); every non-secret value — account names,
  key paths, UIDs, toggles — is inline in `main.yml`, never mirrored through the
  vault.
  Role defaults must NOT hardcode user paths/values. VMs are configured
  identically via Terraform `admin_user` / `admin_password` shared defaults + the
  `vm_defaults` object + per-VM overrides in the `vms` map — no
  `host_vars/<vm>/main.yml`.

## Reusable secrets & vault keys

- **Reusable secrets (`roles/helpers` + its `generate_shared_secrets` /
  `dispatch_secrets` / `store_secret` tasks)**: parameterized
  secret provisioning (the per-host encrypted `host_vars/<host>/vault.yml`);
  generates missing secrets
  with openssl on the control node, never rotates existing values, and prints
  generated secrets at run end. **Vault-key naming (MANDATORY)**: every
  vault key is prefixed `vault_`, including the per-host
  auto-generated OS-user passwords. Vault keys are therefore
  `vault_host_admin_password` / `vault_host_iac_password` (per-host,
  auto-generated only when the account is provisioned AND uses password auth:
  admin when `create_admin_user` is set, iac when no public key is set),
  `vault_host_root_password` (operator-set, per-host vault),
  `vault_pbs_backup_password` / `vault_nut_slave_password` /
  `vault_nut_admin_password` (the per-host vault, auto-generated). The `vault_*` name is
  echoed verbatim into the helper's `secrets_list` and all task/template
  references, so a secret's provenance is unambiguous. Non-secret connection
  values are NOT vault keys: `admin_username` and
  `host_{iac,admin,root}_ssh_{pub,priv}key_file` live in the per-host
  `main.yml`.

## PVE RBAC (Ansible-owned)

- **PVE RBAC (Ansible-owned)**: the pve role's `rbac` slice owns ALL PVE-side
  RBAC on day-0: (a) the **`iac@pve` bootstrap API token**, granted a
  least-privilege **custom role** (`TerraformProvisioner`): all VM.* + Datastore.*
  + `Sys.Audit`, plus the PVE 9 privileges the bpg provider needs to create
  VMs: `SDN.Audit`/`SDN.Use` (attach a bridge), `Sys.Modify` (set the VM
  `tags`, i.e. the typed `role-`/`env-` dimensions), and
  `Mapping.Audit`/`Mapping.Use`
  (PCI passthrough resource mappings). `VM.Monitor` does not exist in PVE 9. The
  provider manages no RBAC, so no `Permissions.Modify` is needed),
  whose secret is persisted to the gitignored
  `terraform/envs/<unit>/ansible.auto.tfvars`; and (b) the operator
  **`<ssh_identities.admin.user>@pam`** PVE identity -> Administrator (ACL at `/`). The OS
  users are created by the `users` slice; the `iac` OS user deliberately
  gets NO PVE identity. Terraform only consumes `api_token` and never creates
  users/ACLs/tokens (no import / self-reference problem); pvesh/pveum never
  creates PAM OS users (OS-layer, Ansible users slice does).
- **PVE API exporter (monitoring slice, `install_pve_exporter`)**: renders a
  read-only `prometheus-pve-exporter` service (`pve-exporter`, pinned release
  installed into `/opt/pve-exporter/venv`, config `/etc/pve-exporter/pve.yml`
  mode `0640` root:`pve-exporter`, systemd sandboxing, bound to the host's
  management address on port `9221`) so Prometheus can scrape the hypervisor's
  own view of every guest (`pve_memory_size_bytes` / `pve_memory_usage_bytes`,
  `pve_cpu_usage_ratio`, disk/network, `pve_guest_info{name,node,type}`, backup
  coverage). Authentication is the **`iac@pve!monitoring`** API token
  (`--privsep 1`) granted the built-in **`PVEAuditor`** role at `/`: the
  privilege-separated token carries only read permissions, independent of the
  provisioning token's role. Its secret is generated on first creation and
  persisted to the per-host vault as `vault_pve_exporter_token_secret` (an
  existing token whose secret is unknown is rotated). `verify_ssl: false` is
  scoped to the loopback API call (`target=localhost`); the exporter never
  leaves the host unauthenticated outside the management network.

## Host upgrade

- **PVE online upgrade (pve role upgrade slice)**: guarded dist-upgrade
  (fresh-install guard) + kernel-change reboot; once the newest kernel is
  booted it also purges Proxmox kernels older than the running one
  (`remove_old_kernels`).

## Datacenter options (tag style)

- **Datacenter tag style (pve role `datacenter` slice, per-host operator knob)**:
  writes the cluster-wide `tag-style` into `/etc/pve/datacenter.cfg` via
  `pvesh set /cluster/options` (never a file edit — `pmxcfs` does not take an
  atomic rename). The value comes from the host's
  `host_vars/<pve-host>/main.yml` (in a PVE cluster the setting is
  cluster-wide, so keep it identical on every host of the unit; the last writer
  wins):

  ```yaml
  vm_tag_style:
    shape: full        # circle | dense | full | none
    ordering: config   # config | alphabetical
    colors:            # optional; <tag>:<bg>[:<text>], hex WITHOUT '#'
      - role-storage:1565c0:ffffff
      - env-prod:26a69a:000000
  ```

  `shape`/`ordering`/`colors` are all optional — the role falls back to
  `full` / `config` / no colors (`vm_tag_style_defaults` in
  `roles/host/vars/main.yml`), so the slice still runs with no knob at all, and
  an invalid entry fails a dedicated `assert` (`playbooks/validate_knobs.yml`
  and the slice itself) with the offending value. Tag
  NAMES are not listed anywhere in Ansible on purpose: a tag exists because
  Terraform's `vms.<name>.tags` declares it, and a tag without a `colors` entry
  simply keeps PVE's text-derived color (see `docs/terraform-vms.md` -> Tags).
  `shape=full` renders the tag NAME on a chip, because a dot-only `circle`
  cannot be legible in both the light and the dark GUI theme (a dot needs
  >=3:1 against `#fff` and against the dark panel, which pins luminance to
  ~0.075..0.30 and leaves no hue separation). Colors are chosen as: dark chips
  with a white label for `role-*`, light chips with a black label for `env-*`,
  so the environment dimension also reads on the dark theme. The task compares
  the four managed components and reports `changed=0` on a re-run.

## Web GUI defaults

- **Web GUI defaults (pve role `datacenter` slice, per-host operator knob)**:
  the top-level `webgui` mapping in `host_vars/<pve-host>/main.yml` sets the
  cluster-wide `language`, `console` and `keyboard` defaults via
  `pvesh set /cluster/options` (idempotent drift check, values validated against
  the PVE enums), plus `theme` (`auto | light | dark`). Proxmox VE stores the
  color theme per browser (`PVEThemeCookie`), so `theme` is validated and
  recorded only; select it in the Web GUI under *My Settings*. The role falls
  back to `theme: dark`, `language: en`, `console: xtermjs`, `keyboard: en-us`
  (`group_vars/all/webgui.yml`) when the mapping is absent.

## Host networking

- **PVE host networking (pve role base slice)**: every `vmbr*` bridge is
  made VLAN-aware (re-rendered idempotently). Applying is intentionally left
  to the operator — `ifreload -a` from the console or at reboot — NEVER
  reloading the management bridge mid-play (that would drop the SSH session).

## Deferred features (reserved slices, NOT implemented)

- **Deferred PVE features (extension interface reserved, NOT implemented)**:
  cluster / multi-node / corosync / Ceph / HA groups / watchdog (IPMI/NMI).
  `pve/tasks/main.yml` documents the reserved tags and the add-one-import wiring
  so they can be introduced later without restructuring. ZFS is NOT managed on
  the PVE host in this operator's default setup (the storage VM `storage-1`
  owns it via HBA passthrough); the only supported PVE-host ZFS usage is the
  opt-in ZFS-backed PBS datastore (`pbs_datastore.fs: zfs`).

## NUT (UPS power) — master only

- **NUT (power)**: single-UPS master-slave model. Only the PVE host runs the
  `pve` role's **nut** slice (netserver). NUT slaves are **self-managed** on
  their own devices (HAOS integration, TrueNAS UI/API, manual RPi config) and
  connect to the master over TCP 3493 with the low-privilege `slave` account
  defined in `upsd.users`. The shared `vault_nut_slave_password` is auto-generated,
  stored in the encrypted vault, and printed at the end of the run so operators
  can distribute it to slaves.

## Package mirror & apt sources (PVE host)

- **Package mirror (pve role `mirror` slice, PVE host)**: configures the PVE
  host's **Debian archive** sources (deb.debian.org / security.debian.org,
  one-line and deb822) from the per-host `mirrors.apt` Debian suite root in
  `host_vars/<host>/main.yml` (empty = official sources). Proxmox repositories
  (enterprise / no-subscription) are NEVER redirected. VM guests get their own
  mirror from the Terraform
  `vm_mirrors` object (three categories): `vm_mirrors.package` is keyed per
  PACKAGE MANAGER (apt / pacman / suse / rhel / freebsd) and each value is that
  manager's mirror base URL (`""` => official), deliberately not merged. Debian
  writes `/etc/apt/mirrors/*.list` explicitly so the override
  survives the image recreating them; the RHEL guest uncomments each repo's
  upstream `#baseurl`, swaps its host to the configured mirror and fixes the
  distro-specific path prefixes (Fedora `/pub/fedora/linux`, CentOS Stream
  `/$contentdir`); FreeBSD writes `<url>/freebsd-pkg` to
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

## PBS (Proxmox Backup Server) — local on the PVE host

- **PBS (backup)**: Proxmox Backup Server runs **locally on the PVE host**
  (pve role pbs slice). PBS runs **only** when a datastore is configured.
  Default datastore path is `/mnt/pbs_datastore`; `pbs_datastore.fs` (default
  `ext4`, allowed `ext4`/`xfs`/`zfs` — asserted) selects the backing model:
  `ext4`/`xfs` are block-device filesystems enabled by `pbs_datastore.device_id`
  (the stable `/dev/disk/by-id` name — never the filesystem UUID, which changes
  on `mkfs`) and mounted by that by-id path via fstab
  (`defaults,noatime,nofail`); `zfs` instead
  requires a **pre-mounted ZFS dataset** at `pbs_datastore.path` (create the
  zpool/dataset yourself, `pbs_datastore.device_id` stays empty, no fstab
  mount — the role asserts the path is a mounted ZFS dataset). Repositories
  should live on a dedicated internal disk or external PSSD — never on the
  system disk by default. The role never formats by default; the idempotent
  opt-in `pbs_datastore.format` runs `mkfs` via `community.general.filesystem`
  when the device is unformatted or holds a different filesystem, and
  `pbs_datastore.format_force` extends it to wipe an already-correct device.
  It refuses to format a mounted device and is meant as a one-shot `-e` flag
  rather than a persisted host var.
  - The dedicated **`backup@pbs`** user (`pbs_user`, `DatastorePowerUser`
    ACL = `pbs_role` on the datastore) is created by the pve role. The role
    MUST include `Datastore.Prune` (PowerUser prunes OWNED backups), because
    the Terraform backup job's `prune-backups` step fails the whole job when
    the storage identity lacks it (`DatastoreBackup` only allows backup/
    restore). Its password is auto-generated into `host_vars/<host>/vault.yml`
    (`vault_pbs_backup_password`) and printed at run end.
  - **PVE-side storage registration is Ansible** (pve role pbs slice): the
    local PBS datastore is registered AUTOMATICALLY as PVE storage id
    `pbs_local_storage_id` (`pbs-local`), fingerprint read from the local
    PBS cert — no operator config needed. Only local PBS is supported (no
    remote repos). Credentials: `pbs_user` (`backup@pbs`) + vault
    `vault_pbs_backup_password`; no tfvars mirroring.

See `docs/terraform-vms.md` for the **per-VM backup jobs** created by Terraform.
