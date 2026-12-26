# Ansible: PVE host management

Playbooks `ansible/playbooks/bootstrap.yml` + `ansible/playbooks/site.yml` and role
`ansible/roles/host` orchestrate the ONE managed device (the PVE hypervisor host). Conventions and the operator-facing
contract for the Ansible side live here; procedures are in `runbooks.md`.

## Operator schema: raw PVE fields and documented extensions

PVE-backed operator keys use the actual PVE API / `/etc/pve` / pvesh config
field names and hierarchy; project-only containers/gates are documented
extensions. The host template is `ansible/inventory/host_vars/example/main.yml`
and its schema is `ansible/inventory/knob_schema.yml` (every top-level key is
validated by `playbooks/validate_knobs.yml`).

- **Datacenter** (`datacenter`, mirroring the PVE Datacenter tree):
  - `options`: raw `console`, `keyboard` and `tag-style` (`shape`, `ordering`,
    `color-map`). `color-map` is a YAML mapping of `<tag>: <rrggbb>[:<rrggbb>]`
    entries (hex WITHOUT `#`, lowercase tag); the role serializes it to the
    semicolon-separated string PVE expects.
  - `permissions.users`: PVE GUI/API identities only, separate from OS Linux
    accounts. `root` has only `enable: false` — `root@pam` is a fixed built-in
    user, cannot be omitted, and therefore must be explicitly disabled for PVE
    GUI/API login. `iac` carries `userid: iac@pve` plus `enable: true` — the
    API-token identity is fixed and has no PVE password. `admin` is optional:
    `userid: <os-username>@pam`, `enable` and raw PVE ACL entries
    `acl[].{path, roleid}` (e.g. `path: /`, `roleid: Administrator`) create the
    PAM GUI user and reconcile its enable flag; `userid: ""` creates no PVE GUI
    user at all. An OS user alone never creates an `x@pam` user; there is no
    create-then-disable state (to disable an already-created PVE user, remove it
    or set `enable: false` directly in its mapping). The role reconciles PVE
    `enable` flags and ACLs via `pveum` and disables root last, after admin is
    granted its ACLs.
  - `resource_mappings`: cluster resource mappings mirroring
    `/cluster/mapping/{pci,usb}`. `pci` uses raw `id` +
    `map.{id,path}` (`<vendor:device>`, `<BDF>`), `enable`/`strict` gates;
    `usb` uses raw `id` + `map.{id,path}` (`<vendor:product>`, optional
    `<bus-port>`) and optional `description`, `enable` gate. Missing USB
    devices warn+skip; stale Ansible-managed USB mappings are removed.
  - `storage.vm_disks`: REQUIRED PVE storage id holding this node's Terraform
    VM disks (no default; emitted as `nodes.<node>.storage`).
- **Web UI** (`webui`, the PVE My Settings preferences): `language` (PVE GUI
  language code; also applied to `/cluster/options`) and `theme`
  (`auto | light | dark`, validated/recorded only — PVE stores the color theme
  per browser as `PVEThemeCookie`).
- **OS users** (`users`): Linux/PAM accounts only: `root` (`ssh` key paths),
  `iac` (`uid`/`gid`, `ssh`) and `admin` (`username`, `uid`/`gid`, `groups`,
  `ssh.public_key`). PVE identity fields live only under
  `datacenter.permissions.users`; when `datacenter.permissions.users.admin.userid`
  is non-empty it must equal `users.admin.username ~ '@pam'`. PVE-backed and
  project-owned enable gates both use the raw `enable` field name (e.g.
  `monitoring.node_exporter.enable`, `datacenter.resource_mappings.pci.enable`,
  `datacenter.permissions.users.iac.enable`).
- **Host system** (`system`): `timezone`; `sshd` (raw `sshd_config` directives
  `PermitRootLogin` `prohibit-password` | `no`, `PasswordAuthentication`
  `yes` | `no`, `KbdInteractiveAuthentication` `yes` | `no`);
  `apt.debian.uri` (Debian suite root; empty keeps official sources) and
  `apt.<repo>.enable` (`pve-enterprise`, `pve-no-subscription`,
  `pbs-no-subscription`); `subscription_nag`; `packages` (extra apt packages);
  `upgrade` (PVE host upgrade/reboot policy); `kernel.iommu` /
  `kernel.kvm` (kernel cmdline / modprobe options); and `cpu` (`governor` /
  `energy_performance_preference`; empty leaves the kernel default, non-empty
  persists the host-wide policy via the `cpu-frequency-policy` systemd unit).
- **Host monitoring** (`monitoring`): `node_exporter.enable` and
  `pve_exporter.enable` slice gates.
- **Host networking** (`host_network.interfaces`, mirroring
  `/etc/network/interfaces`): `uplinks` / `bridges` / `vlans` are structural
  containers; entries use raw directives `iface`, `bridge-ports`,
  `bridge-vlan-aware`, `bridge-vids`, `address`, `gateway`, `vlan-raw-device`,
  `vlan-id`. The `host_network` name avoids colliding with the guest `network`
  runtime module variable.
- **NUT** (`nut`): raw ups.conf / upsmon.conf properties `driver`, `port`,
  `desc`, `default.battery.charge.low`, `override.battery.charge.low`; `ups`
  names the ups.conf section / MONITOR target and `enable` is the slice gate.
- **PBS backup** (`pbs`, optional): `datastore` holds the raw PBS `path` and
  `gc-schedule` plus project disk controls (`device_id`, `fs`, `format`,
  `format_force`); `verification` holds the PBS verification job `id`,
  `schedule` and `outdated-after`.
- **NixOS images** (`nixos`, optional): `templates` lists shared fallback
  images (`name` + optional `attr`); `builder` holds the disposable builder LXC
  settings.

## Playbook & role structure

- **Two playbooks + one role for the single managed device (PVE)**:
  `bootstrap.yml` probes iac/root/admin and runs the `users` slice to create the
  `iac` account; `site.yml` uses the static `iac` connection from
  `group_vars/all` and runs `roles/host`. The role's `tasks/main.yml` dispatches
  per-concern task files via **static `import_tasks` + tags** (tag
  inheritance): umbrella `--tags base` runs the whole base;
  per-concern tags (`time` / `cpu` / `sshd` / `repo` / `nag` / `monitoring` /
  `datacenter` / `rbac` / `network`) target one slice; `users` runs in
  `bootstrap.yml`, not in `site.yml`; other slices keep a single noun tag
  (`upgrade` / `nut` / `pbs` / `passthrough`). Adding a slice =
  add one task file + one `import_tasks` line in `main.yml` (future
  cluster / ceph / ha / watchdog ideas live only in `docs/design-pve-ha.md`,
  NOT implemented).
  `make pve` runs `bootstrap.yml` first, then `site.yml`.
- **All device logic lives in the single `roles/host` role** (one role for the one
  managed device): `roles/host/tasks/*.yml` plus the `pve_*` role-internal
  variables. Do NOT introduce a shared `common` role.

## Connection selection (per-host probe)

- **Connection selection (bootstrap probe, then static iac)**: `bootstrap.yml`
  starts with a localhost play that probes EVERY host in `groups['all_clusters']`
  and picks a working credential per host, in order: `iac` password
  (`vault_user_iac_pam_password`) with sudo, `iac` explicit private-key path
  (`users.iac.ssh.private_key`), `iac` key via the Keychain ssh-agent fallback,
  `root` password (`vault_user_root_pam_password`), `root` explicit private-key
  path, then `root` key via the Keychain ssh-agent fallback, then the optional
  `admin` identity (`users.admin.username`) with
  `users.admin.ssh.private_key` or password auth and password sudo
  (`vault_user_admin_pam_password`). Key probes use
  `BatchMode`/explicit identity files before the agent. `make ssh-agent-load` loads the PVE OS-user private keys;
  the private-key paths are recorded explicitly in `users.<id>.ssh.private_key`
  per host. A host with no working credential fails loudly. The chosen
  bootstrap vars are injected with `add_host`, so `bootstrap.yml` can create the
  iac account even on a root-only host. After bootstrap, `site.yml` uses the
  static `iac` connection from `group_vars/all` (`ansible_user` /
  `ansible_become` / key/password), exactly like the other IaC projects.
  `hosts.yml` does NOT set a connection user; the fallback `remote_user = iac`
  lives in `ansible.cfg`. Password auth is non-interactive via `sshpass`;
  `deploy` is idempotent and re-runnable. `hosts.yml` is local-only (gitignored,
  like `host_vars/`); the committed template is `inventory/hosts.yml.example`
  (the group skeleton, with no host entry); `make prep HOST=<host> IP=<address>`
  scaffolds the inventory entry, `host_vars/<host>/` and the encrypted vault in
  one step (an omitted IP writes the `CHANGE_ME_HOST_IP` placeholder, which the
  PVE preflight rejects until replaced).
  The **control-node toolchain is pinned in `.tool-versions`** (standard asdf
  format, read natively by BOTH asdf and mise — the SINGLE source of truth for
  local + CI): `mise install` (or `asdf install`) provisions `python` +
  `ansible-core` (mise's pypi backend, an isolated venv) + **`terraform` +
  `opentofu`**, and shell activation selects them inside the repo; the lint
  tools (`ansible-lint` / `yamllint`) are pinned through mise's pipx backend so
  local == CI. `python3` (>= 3.8) is also a control-node prerequisite, asserted
  by `make install`; the project's own scripts (`hash_password.py`, the
  passthrough `mapping_bridge.py`) use the **standard library only**.
  The ssh-agent is provided by **Keychain 3** — the ONLY agent solution
  (pin + SHA256 in `keychain.pin`). Terraform targets (`fleet`/`destroy`) force
  a proactive agent prepare; Ansible targets (`pve`/`upgrade`/`nixos-images`)
  probe the configured private-key permissions and only start the agent when
  OpenSSH would refuse one (e.g. the WSL `/mnt/c` mount). Every SSH-consuming
  target is wrapped by the shared `scripts/run-with-ssh-agent.sh`, which retries
  once on a refused-key failure as a safety net.
  The NixOS image flow builds inside a disposable builder LXC on the PVE host:
  the container installs `nix` + `nixos-generators` itself, so no Nix toolchain
  is needed on the control node. The project does NOT preset `PermitRootLogin`;
  sshd hardening (`PasswordAuthentication` / `KbdInteractiveAuthentication` +
  `PermitRootLogin <system.sshd.PermitRootLogin>`, from `host_vars/<host>/main.yml`)
  is applied only when the effective value differs, via
  `/etc/ssh/sshd_config.d/99-security-hardening.conf`. Root PASSWORD login stops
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
- **PVE bootstrap** keeps the probe on `hosts: localhost` (`connection: local`)
  and lets the action play target the real `all_clusters` group. `make bootstrap` /
  `make pve` / `make deploy` accept `HOST=<name[,name]>`, which the Makefile
  passes as `--limit '<HOST>:localhost'`; there is no `bootstrap_host` variable.
  `add_host` only injects the probed identity/vars onto an inventory host; it
  never creates a play target.

## Standard users (PVE host)

- **Standard users (Ansible side, PVE host)**: the `iac` automation user
  (always, key-first, NOPASSWD sudo; a password is generated only when no iac
  public key is set). Its public key is REQUIRED by the role preflight
  unconditionally; password login (`system.sshd.PasswordAuthentication: yes`) is an
  additional path, not a replacement for the key. `iac` is the ONE automation account: Ansible (config management)
  and Terraform (bpg provider node access: exec/sftp for snippets, disk import
  and image preparation) both use it, so there is one UID, one key and one
  sudoers entry — NEVER root. An `admin` user (password sudo) exists when
  `users.admin.username` is set; it gets a PVE GUI identity only when
  `datacenter.permissions.users.admin.userid` is non-empty (raw PAM
  `<name>@pam`, matching `users.admin.username`) — it ALWAYS gets a password
  (generated when empty) plus any configured key — and a
  **root SSH key** (`users.root.ssh.public_key`, key-only root). Root key login
  is governed by `system.sshd.PermitRootLogin` in `host_vars/<host>/main.yml`
  (`no` default | `prohibit-password`): with `no`, root SSH is disabled, the
  root key is NOT installed, and a configured root key triggers a warning (root
  stays reachable via console/sudo). The `iac` automation account gets **both**
  SSH restriction layers: `restrict` on its authorized_keys entry (key-level:
  no PTY, no agent/TCP/X11 forwarding, no `~/.ssh/rc`) AND an equivalent
  per-user `Match User iac` block in the sshd hardening drop-in (`PermitTTY` /
  `AllowAgentForwarding` / `AllowTcpForwarding` / `X11Forwarding` /
  `PermitUserRC` all `no`; user-level, covers future keys too). No `from=` pin
  (the control-node address is not fixed). `admin`/root stay interactive.
  Ansible (pipelining and `usetty = False` in `ansible.cfg`, so no PTY) and the
  bpg provider (exec/sftp) are unaffected.
  The iac/admin users use the **UID:GID allocation scheme** (fixed numeric
  identities, kept explicit in `host_vars/<host>/main.yml` as
  `users.admin.uid`/`users.admin.gid` (default 5000) and
  `users.iac.uid`/`users.iac.gid` (default 6000)): 5000:5000 is the **shared
  data identity** (the human admin user) — the SAME uid:gid on the PVE host and
  inside every VM (Terraform `uid`/`gid`, default 5000) so shared data (e.g.
  NFS exports) keeps consistent ownership — and 6000..6499 is reserved for
  service/automation accounts (host-only). Each user gets a same-named primary
  group with the matching GID, so ownership stays stable across rebuilds/hosts
  and the human user never collides with the automation account (root is always
  UID 0). User-facing per-host values (`users`, `system.sshd`, the SSH identity account
  names and key paths, `uid`/`gid`) are consolidated in
  `inventory/host_vars/<host>/main.yml` (operator-maintained; see the example).
  The shared SSH connection wiring lives in `inventory/group_vars/all/main.yml`.
  Only credentials stay in the encrypted per-host `vault.yml`
  (`vault_user_root_pam_password`, the generated
  `vault_user_{admin,iac}_pam_password`); every non-secret value — account names,
  key paths, UIDs, toggles — is inline in `main.yml`, never mirrored through
  the vault. Role defaults must NOT hardcode user paths/values. VMs are
  configured identically via Terraform `vm_defaults` (`users` with `admin.username`
  / `password` / `ssh.public_key`, `root.password` / `ssh.public_key`;
  timezone/NTP/mirrors) with per-VM overrides under `vms.<name>` — no
  `host_vars/<vm>/main.yml`. Terraform does not create the `iac` guest
  account; each iac project provisions its own.

## Guest layer (optional, per-guest runtime config)

- Guest config lives in `host_vars/<pve-host>/vms/<guest>/main.yml`; `modules`
  selects the idempotent modules applied over SSH by `make configure`, and each
  module has its own mapping merged with `group_vars/vms/<module>.yml`.
- Guest module knobs also use raw upstream fields where they map to one:
  - `network.extra_nics[]`: netplan/PVE NIC fields `set-name`, `macaddress`
    (VLAN tagging is configured on the Terraform side via `netN.tag`, not in the
    guest layer).
  - `network.ipv6`: boolean (default true); `false` disables IPv6 in the guest
    via `/etc/sysctl.d/99-network-ipv6.conf` and asserts no global IPv6 address
    remains.
  - `region.locale`: optional locale name (for example `en_US.UTF-8`)
    generated and exported as `LANG`/`LC_ALL` in `/etc/default/locale` and
    `/etc/locale.conf`.
  - `region.keyboard`: optional keyboard layout written to `/etc/vconsole.conf`
    and `/etc/default/keyboard` (for example `us`).
  - `region.ntp_servers`: list of NTP server names written to
    `/etc/systemd/timesyncd.conf.d/99-region.conf`; systemd-timesyncd is enabled
    and restarted when the list changes.
  - `region.apt_mirror`: optional Debian mirror root (for example
    `https://ftp.us.debian.org`) written to `/etc/apt/mirrors/debian.list` and
    `/etc/apt/mirrors/debian-security.list`.
  - The region module also exports the current system timezone (`/etc/timezone`)
    as `TZ` in `/etc/environment` and `/etc/profile.d/00-region.sh`. Timezone
    itself stays Terraform-owned (`vms.<name>.timezone`).
  - `zfs`: `zfs_arc_max` (raw ZFS module parameter), `datasets[].{name,
    properties}` (raw dataset names and ZFS properties), `services`.
  - `samba`: raw smb.conf-style `shares[].options[].{key,value}`, account
    records `users[].{name,password}`, `services`.
  - `exporters.zfs.web.listen-address` mirrors the zfs_exporter raw CLI flag
    `--web.listen-address`; `smartctl` textfile timer is always installed.
  - `honk` fields are project application extensions around the honk-core
    service/config templates. `honk.geodata_base_url` has no group default and
    must be set explicitly per guest when `honk` is listed in `modules`; it is
    the base URL the role appends `/geosite.dat` and `/geoip.dat` to.
    `honk.asset_url` can be overridden per guest to a GitHub mirror/release
    proxy in restricted networks (the download uses a 120 s timeout).
  - `houston`: `houston.repo_url` and `houston.key_url` default to the 45Drives
    repository/key and can be overridden per guest for a reachable mirror or
    proxy.
  - `zfs` and `gpu` read the live `uname -r` and require kernel headers for that
    kernel. If the Debian archive no longer carries the running image kernel's
    headers package, `zfs` installs the current `linux-image-amd64` +
    `linux-headers-amd64` and reboots the guest once; `gpu` installs the same
    packages and reports that the driver activation reboot also switches kernel.
- Guest `sshd` in `group_vars/vms/main.yml` uses the raw `sshd_config`
  directives `PermitRootLogin`, `PasswordAuthentication`,
  `KbdInteractiveAuthentication`, applied to `/etc/ssh/sshd_config.d/`.

## Reusable secrets & vault keys

- **Reusable secrets (`roles/helpers` + its `generate_shared_secrets` /
  `dispatch_secrets` / `store_secret` tasks)**: parameterized
  secret provisioning (the per-host encrypted `host_vars/<host>/vault.yml`);
  generates missing secrets with openssl on the control node, never rotates
  existing values implicitly, and stores them in the vault (read with `make
  view`; no generated-secrets summary is printed). Explicit rotation is
  policy-driven by `rotate_policy.yml`: only project-owned `delete-redeploy`
  keys (`vault_honk_ui_secret`, `vault_pve_exporter_token_secret`) are eligible
  by default; operator, project-`never` and persistent keys are refused. **Vault-key naming
  (MANDATORY)**: every vault key is prefixed `vault_`, including the per-host
  auto-generated OS-user passwords. Vault keys are therefore
  `vault_user_admin_pam_password` / `vault_user_iac_pam_password` (per-host,
  auto-generated only when the account is provisioned AND uses password auth:
  admin when `users.admin.username` is set, iac when no public key is set),
  `vault_user_root_pam_password` (operator-set, per-host vault),
  `vault_pbs_backup_password` / `vault_nut_slave_password` /
  `vault_nut_admin_password` (the per-host vault, auto-generated). The `vault_*`
  name is echoed verbatim into the helper's `secrets_list` and all
  task/template references, so a secret's provenance is unambiguous. Non-secret
  connection values are NOT vault keys: PVE userids under
  `datacenter.permissions.users`, `users.<id>.ssh` key paths and `uid`/`gid`
  live in the per-host `main.yml`.

## PVE RBAC (Ansible-owned)

- **PVE RBAC (Ansible-owned)**: the host role's `rbac` slice owns ALL PVE-side
  RBAC on day-0: (a) the **`iac@pve` bootstrap API token**, granted a
  least-privilege **custom role** (`TerraformProvisioner`) whose explicit
  `pve_api_privs` list in `roles/host/vars/main.yml` is: `VM.Allocate`,
  `VM.Audit`, `VM.Backup`, `VM.Clone`, `VM.Config.CDROM`, `VM.Config.CPU`,
  `VM.Config.Cloudinit`, `VM.Config.Disk`, `VM.Config.HWType`, `VM.Config.Memory`,
  `VM.Config.Network`, `VM.Config.Options`, `VM.Console`, `VM.GuestAgent.Audit`,
  `VM.GuestAgent.Unrestricted`, `VM.Migrate`, `VM.PowerMgmt`,
  `VM.Snapshot`, `VM.Snapshot.Rollback`, `Datastore.Allocate`,
  `Datastore.AllocateSpace`, `Datastore.AllocateTemplate`, `Datastore.Audit`,
  `Mapping.Audit`, `Mapping.Use`, `SDN.Audit`, `SDN.Use`, `Sys.Audit`,
  `Sys.Modify` (not all Datastore.* privileges).
  `VM.Monitor` does not exist in PVE 9. The provider manages no RBAC, so no
  `Permissions.Modify` is needed), whose secret is persisted to the gitignored
  `terraform/envs/<unit>/ansible.auto.tfvars`; and (b) the operator
  **`<admin username>@pam`** PVE identity from
  `datacenter.permissions.users.admin.userid` when configured with
  `enable: true` and granted its PVE ACLs (default `path: /`, `roleid:
  Administrator`); `root@pam` is always disabled via `root.enable: false` so
  an enabled admin is the only enabled PAM GUI login. With an empty admin.userid
  no admin `x@pam` PVE user is created at all; `iac@pve` is fixed with
  `enable: true` (API token only). The OS users are created by the
  `users` slice; the `iac` OS user deliberately gets NO PVE identity, and
  `iac@pve` is token-only (no PVE password). Terraform only consumes `api_token` and never creates
  users/ACLs/tokens (no import / self-reference problem); pvesh/pveum never
  creates PAM OS users (OS-layer, Ansible users slice does).
- **Disabled-slice cleanup**: setting `monitoring.node_exporter.enable: false` stops and
  disables `prometheus-node-exporter` and removes `/etc/default/prometheus-node-exporter`;
  `monitoring.pve_exporter.enable: false` stops/disables `pve-exporter` and removes its unit
  and `/etc/pve-exporter/pve.yml` (the virtualenv is retained); `nut.enable: false`
  stops/disables `nut-server`/`nut-client` and removes the generated `/etc/nut`
  configuration files (packages are retained).
- **PVE API exporter (monitoring slice, `monitoring.pve_exporter.enable`)**: renders a
  read-only `prometheus-pve-exporter` service (`pve-exporter`, pinned release
  installed into `/opt/pve-exporter/venv`, config `/etc/pve-exporter/pve.yml`
  mode `0640` root:`pve-exporter`, systemd sandboxing, bound to the host's
  management address on port `9221`) so Prometheus can scrape the hypervisor's
  own view of every guest. Authentication is the **`iac@pve!monitoring`** API
  token (`--privsep 1`) granted the built-in **`PVEAuditor`** role at `/`. Its
  secret is generated on first creation and persisted to the per-host vault as
  `vault_pve_exporter_token_secret` (an existing token whose secret is unknown
  is rotated). `verify_ssl: false` is scoped to the loopback API call
  (`target=localhost`).

## Host upgrade

- **PVE online upgrade (host role upgrade slice)**: guarded dist-upgrade
  (fresh-install guard) + kernel-change reboot; once the newest kernel is
  booted it also purges Proxmox kernels older than the running one
  (`system.upgrade.remove_old_kernels`).

## Datacenter options (tag style + Web GUI)

- **Datacenter options (host role `datacenter` slice, per-host operator
  knob)**: writes the cluster-wide `tag-style` into `/etc/pve/datacenter.cfg`
  via `pvesh set /cluster/options` (never a file edit — `pmxcfs` does not take
  an atomic rename). The value comes from the host's
  `host_vars/<pve-host>/main.yml` (in a PVE cluster the setting is
  cluster-wide, so keep it identical on every host of the unit; the last writer
  wins):

  ```yaml
  datacenter:
    options:
      console: xtermjs
      keyboard: en-us
      tag-style:
        shape: full        # circle | dense | full | none
        ordering: config   # config | alphabetical
        color-map:
          role-storage: 1565c0:ffffff
          env-prod: 26a69a:000000
  ```

  `shape`/`ordering`/`color-map` are optional — the role falls back to
  `full` / `config` / `{}` (`datacenter_tag_style_defaults` in
  `roles/host/vars/main.yml`), so the slice still runs with no knob at all, and
  an invalid entry fails a dedicated `assert` (`playbooks/validate_knobs.yml`
  and the slice itself) with the offending value. `color-map` is a mapping
  (tag -> `<rrggbb>[:<rrggbb>]`); the role joins it into the semicolon string
  PVE expects. Tag NAMES are not listed anywhere in Ansible on purpose: a tag
  exists because Terraform's `vms.<name>.tags` declares it, and a tag without a
  `color-map` entry simply keeps PVE's text-derived color (see
  `docs/terraform-vms.md` -> Tags). `shape=full` renders the tag NAME on a
  chip, because a dot-only `circle` cannot be legible in both the light and the
  dark GUI theme. The task compares the managed components and reports
  `changed=0` on a re-run.
- **Web UI preferences (host role `datacenter` slice, `webui` mapping)**:
  `webui.language` is applied to the cluster-wide GUI default
  (`pvesh set /cluster/options --language`); `webui.theme`
  (`auto | light | dark`) is validated and recorded only because Proxmox VE
  stores the color theme per browser (`PVEThemeCookie`) — select it in the Web
  GUI under *My Settings*. The other cluster defaults (`console`, `keyboard`,
  `tag-style`) live under `datacenter.options`.

## Host networking

- **PVE host networking (host role base slice)**: `host_network.interfaces` is
  rendered to `/etc/network/interfaces` with raw fields (`iface`,
  `bridge-ports`, `bridge-vlan-aware`, `bridge-vids`, `address`, `gateway`,
  `vlan-raw-device`, `vlan-id`); empty `host_network.interfaces` keeps the
  current file and only makes existing `vmbr*` bridges VLAN-aware (re-rendered
  idempotently).
  Applying a changed file is guarded by `ifquery`, a dead-man switch and an
  async `ifreload -a`; if the management connection drops, the role waits for
  it to return and only then cancels the dead-man switch. Uplinks are emitted
  as `inet manual` stanzas without `auto`, so unused or absent NIC entries do
  not block `vmbr0` at boot.

## Deferred features (reserved slices, NOT implemented)

- **Deferred PVE features (extension interface reserved, NOT implemented)**:
  cluster / multi-node / corosync / Ceph / HA groups / watchdog (IPMI/NMI).
  The ideas live only in `docs/design-pve-ha.md` (no reserved slices are wired
  in the host role). ZFS is NOT managed on the
  PVE host in this operator's default setup (the storage VM `storage-1`
  owns it via HBA passthrough); the only supported PVE-host ZFS usage is the
  opt-in ZFS-backed PBS datastore (`pbs.datastore.fs: zfs`).

## NUT (UPS power) — master only

- **NUT (power)**: single-UPS master-slave model. Only the PVE host runs the
  host role's **nut** slice (netserver). NUT slaves are **self-managed** on
  their own devices (HAOS integration, TrueNAS UI/API, manual RPi config) and
  connect to the master over TCP 3493 with the low-privilege `slave` account
  defined in `upsd.users`. The shared `vault_nut_slave_password` is
  auto-generated and stored in the encrypted vault (read it with `make view` to
  distribute it to slaves; no summary is printed). Operator knobs use raw
  ups.conf/upsmon.conf keys: `nut.driver`, `nut.port`, `nut.desc`, `nut.ups`,
  `nut.default.battery.charge.low`, `nut.override.battery.charge.low` and the
  `nut.enable` gate. On Debian 13 NUT runs the driver as
  `nut-driver@<ups>.service`; after installing NUT the role reloads and
  triggers the USB udev rules so the `nut` group can open the UPS (the device
  permissions are not updated for an already-attached USB device otherwise),
  starts the driver if it is not active, and restarts it when `ups.conf`
  changes.

## Package mirror & apt sources (PVE host)

- **Package mirror (host role `mirror` slice, PVE host)**: configures the PVE
  host's **Debian archive** sources (deb.debian.org / security.debian.org,
  one-line and deb822) from the per-host `system.apt.debian.uri` Debian suite root in
  `host_vars/<host>/main.yml` (empty = official sources). Proxmox repositories
  (enterprise / no-subscription) are NEVER redirected. VM guests get their own
  mirror from the Terraform `vm_defaults.vm_mirrors` object (three categories;
  overridable per VM via `vms.<name>.vm_mirrors`):
  `vm_mirrors.package` is keyed per PACKAGE MANAGER (apt / pacman / suse / rhel
  / freebsd) and each value is that manager's mirror base URL (`""` => official),
  deliberately not merged. Debian writes `/etc/apt/mirrors/*.list` explicitly
  so the override survives the image recreating them; the RHEL guest uncomments
  each repo's upstream `#baseurl`, swaps its host to the configured mirror and
  fixes the distro-specific path prefixes (Fedora `/pub/fedora/linux`, CentOS
  Stream `/$contentdir`); FreeBSD writes `<url>/freebsd-pkg` to
  `/usr/local/etc/pkg/repos/FreeBSD.conf`. `vm_mirrors.docker_registry` (list)
  applies to EVERY VM: Docker families get `/etc/docker/daemon.json`
  `registry-mirrors`, while the RHEL family (which installs `podman-docker`, not
  Docker Engine) gets a podman
  `/etc/containers/registries.conf.d/99-mirror.conf` drop-in instead.
  `vm_mirrors.github` (optional proxy ROOT) is written to `/etc/gitconfig`
  `url.insteadOf`. All default empty (official); note TUNA does not mirror
  `rocky`/`freebsd-pkg`. Base-image downloads are variabilized by
  `vm_image_mirror_root` + per-entry `mirror_path`, but it defaults **empty**
  because public mirrors host package repos, NOT cloud images.
- **PVE apt sources**: repository configuration (enterprise removal + all
  Proxmox enterprise sources incl. ceph, then no-subscription enable) is owned
  by the **host role's base slice**. The no-subscription repo is served over
  **http** (the `download.proxmox.com` CDN certificate does not cover that
  hostname; packages are GPG-signed). `proxmox-backup-server` is NOT in
  `pve-no-subscription` on PVE 9 — the pbs slice adds the dedicated
  `pbs-no-subscription` repo (`download.proxmox.com/debian/pbs`) before
  installing PBS.

## PBS (Proxmox Backup Server) — local on the PVE host

- **PBS (backup)**: Proxmox Backup Server runs **locally on the PVE host**
  (host role pbs slice). PBS runs **only** when a datastore is configured.
  Default datastore path is `/mnt/pbs_datastore`; `pbs.datastore.fs` (default
  `ext4`, allowed `ext4`/`xfs`/`zfs` — asserted) selects the backing model.
  When the path already holds a PBS datastore (`.chunks` directory, e.g. after
  a host reinstall), the role registers it with `--reuse-datastore true` so
  existing backups are preserved; a non-empty path without a datastore is still
  rejected by PBS rather than overwritten.
  `ext4`/`xfs` are block-device filesystems enabled by `pbs.datastore.device_id`
  (the stable `/dev/disk/by-id` name — never the filesystem UUID, which changes
  on `mkfs`) and mounted by that by-id path via fstab
  (`defaults,noatime,nofail`); `zfs` instead requires a **pre-mounted ZFS
  dataset** at `pbs.datastore.path` (create the zpool/dataset yourself,
  `pbs.datastore.device_id` stays empty, no fstab mount — the role asserts the
  path is a mounted ZFS dataset). Repositories should live on a dedicated
  internal disk or external PSSD — never on the system disk by default. The
  role never formats by default; the idempotent opt-in `pbs.datastore.format`
  runs `mkfs` via `community.general.filesystem` when the device is unformatted
  or holds a different filesystem, and `pbs.datastore.format_force` extends it
  to wipe an already-correct device. It refuses to format a mounted device and
  is meant as a one-shot `-e` flag rather than a persisted host var.
  - The dedicated **`backup@pbs`** user (`pbs_user`, `DatastorePowerUser`
    ACL = `pbs_role` on the datastore) is created by the host role. The role
    MUST include `Datastore.Prune` (PowerUser prunes OWNED backups), because
    the Terraform backup job's `prune-backups` step fails the whole job when
    the storage identity lacks it (`DatastoreBackup` only allows backup/
    restore). Its password is auto-generated into `host_vars/<host>/vault.yml`
    (`vault_pbs_backup_password`) and read with `make view` (no generated-secrets
    summary is printed).
  - **PVE-side storage registration is Ansible** (host role pbs slice): the
    local PBS datastore is registered AUTOMATICALLY as PVE storage id
    `pbs-local` (`pbs_local_storage_id`), fingerprint read from the local PBS
    cert — no operator config needed. Only local PBS is supported (no remote
    repos). Credentials: `pbs_user` (`backup@pbs`) + vault
    `vault_pbs_backup_password`; no tfvars mirroring.

See `docs/terraform-vms.md` for the **per-VM backup jobs** created by Terraform.
