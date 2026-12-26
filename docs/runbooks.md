# Runbooks

## Terraform layout: env-per-cluster (Terragrunt)

Terraform is organised per cluster (see `docs/design-terraform-env-terragrunt.md`):
each cluster (or single node) is a directory `terraform/envs/<CLUSTER>/` with its
**own state**; the shared code lives once in `terraform/stacks/cluster/`.
Operator vars live in `terraform/envs/<CLUSTER>/terraform.tfvars`. `CLUSTER`
(default `pve_cluster_1`) selects both the Terraform directory and its Ansible
inventory group, e.g. `make plan CLUSTER=pve_cluster_1`,
`make fleet CLUSTER=pve_cluster_1`. Adding a cluster = add its inventory cluster
group + `group_vars/<group>/main.yml` + copy the cluster dir, all under the same
cluster name.

## 0. First-Time Bootstrap (Day 0)

```bash
# 0) Control-node toolchain (asdf/mise, pinned in .tool-versions):
#    python + ansible-core + terraform/opentofu
mise install           # or: asdf install; `mise current` shows the active tools

# 1) Prepare keys and credentials on the control node
#    - ~/.ssh/id_ed25519_iac.pub  (iac automation account)
#    - ~/.ssh/id_ed25519.pub      (operator admin user, host + VMs)
#    Create the local inventory and the per-host scaffold (hosts.yml, host_vars
#    and the host vault are gitignored — only the *.example templates are committed):
make prep HOST=pve-node-1 IP=<pve-management-ip>
#   HOST defaults to the single inventory host, else pve-node-1; without IP the
#   entry is written as CHANGE_ME_HOST_IP and the PVE preflight rejects it until
#   it is set.
#   then fill in your real values — the host vault holds the SSH key paths and the
#   fresh-run root password (HOST selects the vault when several hosts exist):
#     make edit HOST=pve-node-1

# 2) Control-node prerequisites (the vault password is created by the first
#    prep/edit/view and kept outside the repo — back it up)
make install         # collections + sshpass + passlib + Keychain 3 (passlib installed into the Ansible interpreter: mise/pipx venv or user site)
make key             # create the OpenTofu state-encryption passphrase outside the repo (never overwritten)
#    The control node's long-running ssh-agent is provided by Keychain 3
#    (auto-installed to ~/.local/bin/keychain; version+sha256 pinned in
#    keychain.pin). It is the ONLY ssh-agent solution this project uses.
#    Configure it once for your shell, then load the PVE users' keys:
#      make agent-setup        # idempotently adds the Keychain startup to ~/.bashrc
#      exec bash               # or: source ~/.bashrc
#      make ssh-agent-load     # loads the PVE keys (vault pubkey paths) into the agent
#    These are conveniences only: every SSH-consuming target is wrapped by the
#    shared scripts/run-with-ssh-agent.sh. Terraform (`fleet`/`destroy`) forces a
#    proactive agent prepare (the bpg provider uses `agent = true`); Ansible
#    targets (`pve`/`upgrade`/`nixos-images`) start the agent
#    only when a configured key's permissions would be refused. The wrapper then
#    retries once on a refused-key failure, so no manual `eval` is needed.
#    Keychain is installed by `make install` (the
#    download step fails loudly if the release asset is unreachable; see the
#    "SSH agent" section below for the manual fallback).
#    NOTE (WSL /mnt/c keys): ssh-add rejects a private key readable by others;
#    Keychain cannot bypass this. The ssh-agent-load playbook loads such a key
#    via stdin (`ssh-add - < key`) only as an explicit escape hatch: set
#    AGENT_ALLOW_INSECURE=1 (a passphrase is not required); identities
#    expire after agent_key_lifetime (default 8h). Prefer `chmod 600`.
#    NixOS templates (make nixos-images) build inside a disposable LXC
#    on the PVE host; no Nix toolchain is needed on the control node.

# 3) First bootstrap on a fresh PVE host: fill root credentials ONCE, then run.
#    The bootstrap playbook probes every host and picks iac (password, explicit
#    key file, then agent key) if reachable, otherwise root (password, explicit
#    key file, then agent key), otherwise the optional admin user (key or
#    password with password sudo). After hardening, root PASSWORD login stops
#    working — subsequent runs use the 'iac' user (or a root/admin key).
make edit      # add vault_user_root_pam_password to host_vars/<host>/vault.yml
#    Keychain provides the agent; `make ssh-agent-load` loads the PVE keys.
make deploy

# 4) The run creates the iac@pve API token and persists it to
#    terraform/envs/<CLUSTER>/ansible.auto.tfvars (gitignored, auto-loaded by Terraform).
#    Optionally export PROXMOX_VE_API_TOKEN to override it.
#    Terraform only CONSUMES the token (no import / RBAC management).
```

> The bootstrap applies sshd hardening when the effective value differs (file:
> `99-security-hardening.conf`): `PasswordAuthentication no` +
> `PermitRootLogin <system.sshd.PermitRootLogin>`, where
`system.sshd.PermitRootLogin` in
> `host_vars/<host>/main.yml` is `no` (default, root SSH disabled) or
> `prohibit-password` (key-only root).
> With `no`, the root public key is NOT installed. PVE ships
> `PermitRootLogin yes` (root password works); stock Debian/Ubuntu default to
> `prohibit-password` (root key only, Ubuntu also locks root).

## Operator configuration

An inventory is three layers (all created by `make prep HOST=<host> CLUSTER=<cluster>`):

- `ansible/inventory/hosts.yml` — the hosts, grouped `all_clusters` (parent) →
  `pve_cluster_<N>` (one child group per cluster = one Terraform state).
- `group_vars/pve_cluster_<N>/main.yml` — that cluster's policy: `terraform_env`
  (must equal the group name), `api_endpoint_*`, `cluster_mode_enable` /
  `cluster_mode_leader`. Read once per cluster, never per host.
- `host_vars/<host>/main.yml` — the per-host knobs (below).

The shared identity wiring lives in the committed
`group_vars/all/main.yml`; no operator input.

The PVE host keeps its user-facing variables in TWO files:

- `ansible/inventory/host_vars/<host>/main.yml` — the single per-host file the
  operator maintains:
  - `datacenter`: mirrors the PVE Datacenter tree — `options` (`console`,
    `keyboard`, `tag-style` with a `color-map` mapping `tag: <rrggbb>[:<rrggbb>]`),
    `permissions.users` (PVE GUI/API users only: fixed `root@pam` with
    `enable: false`; fixed `iac@pve` with `userid` and `enable: true`; optional
    `admin` `<os-user>@pam` with `enable` and raw `acl[].{path,roleid}` where
    empty `admin.userid` skips creating the admin PVE user), `resource_mappings`
    (`pci` / `usb` with `id` + `map.id`/`map.path`), and `storage.vm_disks` (the
    PVE storage id for VM disks).
  - `webui`: `language` and `theme` (PVE My Settings preferences).
  - `users`: OS Linux/PAM accounts only (`root`/`iac` SSH keys, UID/GID,
    admin `username`/`groups`); PVE identities stay in
    `datacenter.permissions.users`.
  - `system` (`timezone`, raw `sshd` directives `PermitRootLogin`,
    `PasswordAuthentication`, `KbdInteractiveAuthentication`, raw `apt`
    sources, `subscription_nag`, `packages`, `upgrade`, `kernel`, and `cpu`
    `governor` / `energy_performance_preference`),
    `monitoring` (`node_exporter`, `pve_exporter`), `host_network.interfaces`
    (raw `/etc/network/interfaces` fields), `nut` (raw NUT keys), `pbs`
    (datastore + verification), and `nixos` (templates + builder).
  Root SSH policy is `system.sshd.PermitRootLogin` in
  `host_vars/<host>/main.yml` (`no` default = root SSH disabled, root key not
  installed | `prohibit-password` = key-only root); a configured root key under
  `no` is ignored with a warning. Root PVE GUI/API login is disabled by
  `datacenter.permissions.users.root.enable: false`; `iac@pve` is fixed with
  `enable: true`, and only an admin PAM user configured with
  `datacenter.permissions.users.admin.enable: true` is enabled for GUI login
  (empty `admin.userid` creates no admin `x@pam` entry; OS account `x` alone
  does not create one).
- `ansible/inventory/host_vars/<host>/vault.yml` — encrypted per-host
  vault (gitignored, NOT committed) holding the `vault_*` values
  (operator-set) and auto-generated `vault_user_admin_pam_password` /
  `vault_user_iac_pam_password`.
  Copy `host_vars/example/vault.yml.example` to create it.

**The PVE host uses `host_vars/<host>/main.yml`.** Terraform-managed VMs are
configured at creation via cloud-init user-data using the `vm_defaults` object
(`users` with `admin` / `root`, `timezone`, `ntp_servers`, `vm_mirrors`, ...)
+ per-VM overrides in the `vms` map (same key path); each VM sets its own
`sshd` policy. Terraform does NOT create the `iac` account: each iac project
provisions its own guest automation account. The optional guest layer
(`make configure`) adds per-VM runtime config in
`host_vars/<pve-host>/vms/<guest>/main.yml` — never in a
`host_vars/<vm>/main.yml`. Its connection identity is shared in
`inventory/group_vars/vms/main.yml` (user `iac`), with the private key path
reused from the PVE host's `users.iac.ssh.private_key`; the guest inventory is
dynamic (address-only, read from Terraform output `vm_inventory` by
`scripts/vm_inventory_dynamic.py`; see `docs/terraform-vms.md`).

The guest file lists `modules` and one mapping per enabled module (`network`,
`zfs`, `samba`, `exporters`, `houston`, `gpu`, `honk`). Module knobs live under that
mapping; defaults and the merged `<module>_cfg` live in
`inventory/group_vars/vms/<module>.yml`. Module examples such as `houston` have
configurable URLs (`houston.repo_url`/`houston.key_url`) in `group_vars/vms/`. Each module declares its platform
matrix in `roles/vm/vars/main.yml` (`vm_module_support`) and resolves
`tasks/<module>/<distribution>.yml` plus `vars/<module>/<distribution>.yml`.
The internal `base` layer is always applied (it is not listed in `modules`) and
owns the node exporter listen address. Handlers resolve
`handlers/<handler>/<distribution>.yml`; only Debian is implemented today.

Guest modules that need a credential generate it into the PVE host's vault when
it is absent (an operator-set value is kept): the `honk` module creates
`vault_honk_ui_secret`, the native-API bearer secret its layered configuration
references.

Create `host_vars/<host>/main.yml` BEFORE the first bootstrap so the standard
users are provisioned with the right keys.

## Timezone (PVE host vs VM guests)

Two **independent** settings:

- **PVE host OS** — `system.timezone` in `host_vars/<host>/main.yml` (defaults
  to **`UTC`** when unset). Applied by the base slice's `time` task
  (`community.general.timezone` → `timedatectl` / `/etc/localtime`). An unknown
  IANA name is **warned about and skipped** (the current host timezone is kept).
- **VM guests** — `vm_defaults.timezone` in
  `terraform/envs/<CLUSTER>/terraform.tfvars` (cloud-init, default `UTC`,
  overridable per VM via `vms.<name>.timezone`), applied at first boot.
  Unrelated to the host value.

```bash
make pve TAGS=time                   # applies only the host tz
# host value: host_vars/<host>/main.yml -> system.timezone: UTC | Europe/Berlin
```

## Mirrors (defaults per unit, override per VM)

Terraform defaults in `terraform/envs/<CLUSTER>/terraform.tfvars`
(`vm_defaults.vm_mirrors`) exposed to every VM's first-boot cloud-init (per-OS
family; empty => official sources); a VM overrides only what it needs under
`vms.<name>.vm_mirrors`:

- **`vm_mirrors.package`** — one entry per PACKAGE MANAGER; each value is that
  manager's mirror base URL (`""` => it keeps its official repos). The entries
  are deliberately NOT merged: `apt` / `pacman` / `suse` / `rhel` / `freebsd`.
  - `apt` — Debian / Ubuntu / Kali. Debian 13+ is handled robustly: the host-swap
    rewrites the deb822 sources **and** the Debian template explicitly writes
    `/etc/apt/mirrors/{debian,debian-security}.list` (the `mirror+file://`
    indirection files can be (re)created by the image after other cloud-init
    stages, which is why a bare `sed` is not enough). Uses `<url>/debian` and
    `<url>/debian-security`.
  - `pacman` — Arch (`<url>/archlinux/$repo/os/$arch`).
  - `suse` — openSUSE (`<url>/opensuse`).
  - `rhel` — Rocky / Fedora / CentOS Stream. The guest script comments
    `mirrorlist=`/`metalink=`, uncomments the upstream `#baseurl=`, swaps its host
    and fixes the path prefixes (Fedora `/pub/fedora/linux`, CentOS Stream
    `/$contentdir`). USTC serves all three (rocky/fedora/centos-stream); TUNA has
    fedora but not rocky.
  - `freebsd` — FreeBSD `pkg(8)`; the guest uses `<url>/freebsd-pkg`, written to
    `/usr/local/etc/pkg/repos/FreeBSD.conf`. USTC's `freebsd-pkg` is unreliable
    here, so this environment sets `""` (official `pkg.FreeBSD.org`).
- **`vm_image_mirror_root`** — base-image download mirror ROOT (NOT a guest
  default, so it stays top-level). **Leave empty** (default): public mirrors host
  **package repos, not cloud images** (USTC returns `200` with 0 bytes for image
  paths), so every `vm_images` entry carries an explicit `url`. The `mirror_path`
  mechanism exists for a mirror that really hosts images.
- **`vm_mirrors.docker_registry`** — Docker Hub registry mirrors for
  operator-installed container engines. If Docker is present, it reads
  `/etc/docker/daemon.json` (`registry-mirrors`); the **RHEL family** runs
  **podman**, so it gets a podman drop-in
  `/etc/containers/registries.conf.d/99-mirror.conf`
  (`[[registry]] location="docker.io"` + one `[[registry.mirror]]` per entry).
  Tested from a China-based guest (RTX host, Debian 13):

  | mirror | result |
  |---|---|
  | `https://docker.1ms.run` | ~6–7 MB/s, stable (chosen) |
  | `https://hub.rat.dev` | 302 → `docker.1ms.run` (same backend) |
  | `https://docker.1panel.live` | works but slow; intermittent TLS timeout |
  | `https://dockerproxy.net` | works but slow |
  | `https://docker.sparkcr.cn` | 524 origin timeout (unusable here) |

  `nvidia-ctk runtime configure` merges the NVIDIA runtime into the same
  `daemon.json`, preserving these mirrors.
- **`vm_mirrors.github`** — optional GitHub proxy ROOT (e.g. `https://ghproxy.net`).
  When set, all VMs get `/etc/gitconfig` with
  `[url "<root>/https://github.com/"] insteadOf = https://github.com/`.

## GPU passthrough guest driver setup (optional `gpu` module)

The optional guest layer converges the verified NVIDIA recipe for a passthrough
VM with the `gpu` module: set `modules: [gpu]` in
`host_vars/<pve-host>/vms/<guest>/main.yml` and run `make configure`. Pass the device
through in Terraform with `vms.<name>.passthrough = [{ name = "gpu" }, ...]`.
The module is idempotent (a second `make configure` reports `changed=0`); it installs
the driver and toolkit, blacklists nouveau, and registers the Docker runtime.

AMD / Intel and other OS/vendor combinations remain operator-managed (driver
install and init differ too much to maintain generically): add tasks to a guest
module, or use `vms.<name>.extra_runcmd` only for one-off first-boot commands.

### Verified on real hardware
**NVIDIA RTX 3050 [10de:2582] on Debian 13** — the `gpu` module implements the
recipe verified on real hardware: purge any Debian-packaged NVIDIA driver,
install the latest driver via NVIDIA's **CUDA apt repo** using the **open kernel
modules** metapackage (`nvidia-open`) + `nvidia-smi` +
`nvidia-container-toolkit`, then register the Docker runtime. **No driver
version is pinned** — `nvidia-open` tracks the newest branch the GPU supports
(RTX 3050 = Ampere, supported by the open modules from Turing onward). The
module also blacklists nouveau **inside the guest** (the PVE host's blacklist
does not apply to the VM kernel) and rebuilds the initramfs. A **reboot is
required** before the driver is active; `make configure` reports the pending
activation. When a Debian cloud image ships a kernel whose matching headers
package is no longer in the archive, the module installs the current
`linux-image-amd64` + `linux-headers-amd64` instead and reports that the same
reboot switches to the new kernel.
Containers then use:

```bash
docker run --gpus all nvidia/cuda:12.4.0-base-ubuntu22.04 nvidia-smi
```

`--gpus all` works with the registered `nvidia` runtime on the host's Docker
Engine (verified on the RTX 3050); `docker run --runtime=nvidia -e
NVIDIA_VISIBLE_DEVICES=all ...` remains the explicit equivalent.

#### Why the CUDA repo instead of Debian's `nvidia-detect`
Debian's `nvidia-detect` only recommends among the branches packaged in the
**Debian** repositories; on Debian 13 (trixie) that is capped at
`nvidia-driver` **550.163.01**, which is not the latest driver. It also cannot
express "always newest", so it silently lags. NVIDIA's CUDA repo instead ships
the current branches (580/590/595/610/...), and the `nvidia-open` metapackage
always depends on the newest available branch for the detected GPU — so the
recipe stays version-free and keeps tracking upstream on later `apt` upgrades.
The Debian packages are purged first because the two package sets conflict and
the proprietary and open kernel modules are mutually exclusive on disk.

#### Guest still bound the GPU to nouveau (symptom + fix)
The PVE **host** blacklists nouveau (written by the `passthrough` slice into the
host initramfs so `vfio-pci` can claim the device). That blacklist does **NOT**
apply inside the VM: the guest is a separate kernel with its own module state, so
it must blacklist nouveau itself. If it doesn't, the guest boots with nouveau
owning the passed-through GPU and the nvidia probe fails:

```
NVRM: GPU 0000:01:00.0 is already bound to nouveau.
NVRM: No NVIDIA devices probed.
NVIDIA-SMI has failed because it couldn't communicate with the NVIDIA driver.
```

The container then fails with a CDI/NVML error (`failed to initialize NVML:
Driver Not Loaded`). The module blacklists nouveau in the guest on first boot; to
apply it manually:

```bash
printf 'blacklist nouveau\noptions nouveau modeset=0\n' > /etc/modprobe.d/blacklist-nouveau.conf
update-initramfs -u
```

A reboot is required for the initramfs change. Switching live without a reboot
worked on this host (nouveau was not the console driver — the VM console is on
the virtual VGA):

```bash
systemctl stop nvidia-persistenced
modprobe -r nvidia_drm nvidia_modeset nvidia_uvm nvidia
modprobe -r nouveau && modprobe nvidia && nvidia-smi
```

#### Durable Docker runtime registration
A plain one-shot `nvidia-ctk runtime configure --runtime=docker` is **not**
reliable on this host, for two independent reasons:

- It can run before the base package install completes; an unrelated apt/dpkg
  error aborts the block with `set -e` before the registration line runs.
- `/etc/docker/daemon.json` is managed by the operator (outside this repo) and
  gets rewritten with `live-restore`, log-driver, metrics, ... which drops the
  `runtimes.nvidia` entry.

The `gpu` module therefore ships a small idempotent script plus a systemd oneshot
and path unit:

- `/usr/local/sbin/nvidia-docker-runtime-configure` — exits immediately when
  `daemon.json` already declares the `nvidia` runtime (so it never rewrites an
  unchanged file, which would otherwise feed the path unit in a loop); else runs
  `nvidia-ctk runtime configure --runtime=docker` and
  `systemctl reload docker` (reload re-reads `runtimes`; `live-restore` keeps
  containers up if a restart is needed).
- `nvidia-docker-runtime.service` — `Type=oneshot`,
  `ConditionPathExists=/usr/bin/nvidia-ctk`, `After=docker.service
  cloud-config.service`. It is installed but not enabled at boot: the path unit
  starts it when `daemon.json` changes, and the module starts it once during
  convergence when the runtime is missing.
- `nvidia-docker-runtime.path` — `PathChanged=/etc/docker/daemon.json`; enabled
  at boot and re-applies the registration whenever anything (e.g. the stack
  deployer) rewrites the file.

Because the path unit watches the file, the runtime is restored automatically
after a deployer rewrite without waiting for a reboot. The script and units are
role files (`ansible/roles/vm/files/gpu/`), so `make configure` manages them
idempotently.

### Illustrative only
AMD (in-tree `amdgpu` + firmware/(optional) ROCm; containers use
`--device=/dev/kfd --device=/dev/dri`) and Intel (in-tree `i915`/`xe` +
media/OpenCL; containers use `--device=/dev/dri`) examples elsewhere in the repo
are **for demonstration only**; other OS/vendor/model combinations must be
configured and debugged by the operator. The container runtime and the app
stack itself — including any GPU metrics exporter — are managed **outside this
repo**, NOT here.

## Add a New VM

1. Pick a free IP / VMID and record it in your own IPAM
2. Add an entry to the `vms` map in `terraform/envs/<CLUSTER>/terraform.tfvars`
   (set EXACTLY ONE of `image` = a key of the `vm_images` catalog in
   `terraform/stacks/cluster/images.tf`, or `nixos` = a per-VM NixOS block, plus optional
   per-VM `users.<role>.<field>` overrides and a `backup` block)
3. `make fleet` (runs the image precheck + on-host preparation, then creates the VM).
   For a per-VM `nixos` entry, first `make nixos-images` (builds the
   dedicated `<name>.img`; it also refreshes the generated bridge)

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

Raw PVE `vga`/`serial0` keys, configurable per VM (Terraform) with a fleet
default:

```hcl
# terraform/envs/<CLUSTER>/terraform.tfvars
vm_defaults = { vga = "std", serial0 = "socket" }  # fleet default
vms = {
  desktop = { ..., vga = "qxl" }  # per-VM override (SPICE)
}
```

`serial0` defaults to `"socket"` for Linux/BSD/NixOS-style guests (serial getty)
and to `""` for `windows`: a client Windows guest has no usable interactive
serial console, so its xterm.js tab would be dead weight. Set
`serial0 = "socket"` explicitly if you enable Windows EMS/SAC or serial
kernel debugging.

Notes:
- `vga = "qxl"` is the only way to get the QXL/SPICE display. With the
  image-import model the guest does not get `spice-vdagent` baked in; install it
  in the VM if you need clipboard / dynamic resolution.
- The NixOS image keeps `console=ttyS0` plus `getty@tty1`/`serial-getty@ttyS0`
  (both `Restart=always`), so xterm.js and noVNC both work.
- The serial port is **single-client**: close other serial sessions (including a
  leftover `qm terminal`, exit with Ctrl+O) before opening xterm.js.

## Resize an Existing VM (vertical scaling)

Edit `cores` / `memory` / `scsi0.size`, then preview with `make plan`:
- Memory / CPU changes -> effective after reboot
- Disk growth -> live resize on ZFS, then `growpart + resize2fs` inside the VM
  (qemu-guest-agent keeps the device topology visible)

Swap is a separate first-boot knob (`vm_defaults.swap_size_gb` /
`vms.<name>.swap_size_gb`), backed by a guest `/swapfile`. It is created by
cloud-init on the FIRST boot only, so changing it on an ALREADY-RUNNING VM does
NOT add/remove swap automatically — create/edit the swapfile inside the guest
(or re-run cloud-init) and keep the tfvars value for future rebuilds.

## Run a Subset of Ansible

The single PVE playbook selects slices with tags (`--tags ...`):

```bash
make pve  # full PVE host (all slices)
ansible-playbook -i ansible/inventory/hosts.yml \
  ansible/playbooks/site.yml --tags nut   # just the NUT slice
ansible-playbook -i ansible/inventory/hosts.yml \
  ansible/playbooks/site.yml --tags repo  # base: just the apt repos
```

## Automation Paths

Named end-to-end flows (one Make target each). PVE-host and VM lifecycles are
decoupled: `pve` (Ansible, the PVE host) runs before `fleet`
(Terraform VM creation), and the optional
`configure` target then applies the guest runtime modules over SSH.

**Path A — PVE host bootstrap** (bare metal, BEFORE creating VMs)
```bash
make deploy    # bootstrap.yml (iac) + site.yml: base, guarded upgrade,
                 # NUT, PBS-local + PBS storage registration
```
- The bootstrap play selects the connection user PER HOST by a localhost probe,
  trying the `iac` user first (password, explicit private-key path, then agent
  key fallback with sudo), then root (`vault_user_root_pam_password`, explicit
  root key path, then root key via the Keychain ssh-agent), then the optional
  `admin` user (key `users.admin.ssh.private_key` or password, with password
  sudo via `vault_user_admin_pam_password`). A host
  with no working credential fails loudly. `vault_user_root_pam_password` lives in
  `host_vars/<host>/vault.yml`; KEY auth tries explicit key paths first and
  uses the Keychain ssh-agent as fallback (keys loaded by `make ssh-agent-load`). After bootstrap, `site.yml`
  uses the static `iac` account from `group_vars/all`.
- Prints the `iac@pve` API token secret once and persists it to
  `terraform/envs/<CLUSTER>/ansible.auto.tfvars` (gitignored; Terraform auto-loads it for Path B).

**Path B — VM lifecycle + guest runtime** (Terraform + optional Ansible)
```bash
make fleet       # create/update VMs + per-VM backup jobs
make configure   # optional guest runtime modules over SSH; narrow with HOST=<pve-host> or VM=<guest> (e.g. make configure VM=honk-prod-1)
```
- Per-VM backup is declared in tfvars (`backup = { storage = "pbs-local" }`)
  and created by Terraform (`proxmox_backup_job`) — one job per VM.
- Enable `Snippets` content on `snippet_storage` and create its `snippets/`
  directory before the first `make fleet` on a fresh host (for the default
  directory storage `local`: `pvesm set local --content
  iso,vztmpl,backup,import,snippets` and `install -d -m 0755
  /var/lib/vz/snippets`). The apply precheck fails with an actionable message
  when either is missing.
- Users/groups/password/keys/sshd policy are injected at creation by the
  cloud-init user-data snippet (see below). Terraform does not create the
  `iac` account; each iac project provisions its own guest automation account.
- Changing the cloud-init template/tfvars updates the snippet file on the next
  `make fleet`, but PVE caches each VM's cloud-init ISO. To re-run cloud-init
  on an existing VM after such a change, run `qm cloudinit update <vmid>` first,
  then `cloud-init clean --logs --reboot` inside the guest.
- `make configure` uses the dynamic inventory script
  `scripts/vm_inventory_dynamic.py` (no generated `vms.yml` on disk), which reads
  the non-sensitive Terraform output `vm_inventory` on demand. A VM is included
  only when `host_vars/<pve-host>/vms/<guest>/main.yml` exists; runtime-managed
  VMs need a static `ipconfig0.ip`, and inventory parsing fails loudly on an
  empty/invalid result. `VMS_NODE_HOST_MAP='<node>=<host>,...'` maps a PVE node
  whose name differs from its Ansible inventory host alias. The module list lives
  in `host_vars/<pve-host>/vms/<guest>/main.yml` and the guest connection
  identity in `inventory/group_vars/vms/main.yml` (the private key path is reused
  from the PVE host). `HOST=<pve-host>` selects guests by their `pve_host`;
  `VM=<guest>[,<guest>]` selects specific guests (for example
  `make configure VM=honk-prod-1`); both may be combined. It is idempotent; a
  second run is `changed=0`.

**Path C — operational**
```bash
make upgrade       # PVE online dist-upgrade (guarded; forced variant warns)
make nixos-images  # NixOS images only (disposable builder LXC on the PVE host)
```

**Path D — full converge**
```bash
make deploy    # pve (PVE host baseline) + fleet (Terraform VMs)
```

## CI & Releases

GitHub Actions live in `.github/workflows/`:

- **`ci.yml`** (runs on every `pull_request` and on `main` pushes) — required
  checks: `terraform` (fmt/validate via the pinned toolchain), `ansible`
  (syntax-check + ansible-lint + yamllint, with `make lint` also running
  `gitleaks` on the working tree), `gitleaks` (full-history secret scan),
  `keychain-pin` (verify the pinned Keychain SHA256), and the Renovate-only
  `lockfile-terraform` / `lockfile-opentofu` jobs (refresh the committed
  per-tool provider locks, `.terraform.lock.hcl.terraform` / `.opentofu`).
  Pinned action majors: `actions/checkout@v5`, `jdx/mise-action@v4`,
  `gitleaks/gitleaks-action@v3`, `stefanzweifel/git-auto-commit-action@v7`
  (v7 is used by the lockfile jobs; review its behavior changes before bumping).
- **`release-please.yml`** (runs on `main` pushes only) — opens/updates the
  release PR (version + `CHANGELOG.md`) with
  `googleapis/release-please-action@v5`. Merge the release PR only after the
  required `ci` checks pass; release-please then tags `vX.Y.Z` and creates the
  GitHub Release.

**release-please authentication (three-level token fallback, first wins):**

1. GitHub App — `secrets.RELEASE_PLEASE_APP_ID` +
   `secrets.RELEASE_PLEASE_APP_PRIVATE_KEY`, minted with
   `actions/create-github-app-token` (the optional step is skipped when the App
   ID is absent; the App ID is exposed via a job-level `env` because `secrets`
   cannot be used in a step `if`);
2. PAT — `secrets.RELEASE_PLEASE_TOKEN`;
3. `secrets.GITHUB_TOKEN` (last resort).

A non-`GITHUB_TOKEN` (App or PAT) is required in practice: `GITHUB_TOKEN`-authored
events do **not** recurse, so a release PR opened with it would not trigger the
`ci` workflow and branch protection's required checks would never run.

## SSH agent (Keychain 3)

The control node's long-running `ssh-agent` is provided by **Keychain 3** — the
only agent solution this project uses. PVE host and Terraform KEY auth read
`SSH_AUTH_SOCK` from it; the agent runs on the **control node**, never on the
PVE host or VMs.

- **Install (automatic):** `make install` (via the internal `ensure-keychain`
  target) downloads the pinned zipapp, verifies its SHA256 and installs it to
  `~/.local/bin/keychain`. If the download fails it exits loudly; fetch the
  release asset manually, place it at
  `~/.cache/proxmox-iac/keychain-<version>.pyz`, and re-run `make install`.
- **Pin:** version + SHA256 live in `keychain.pin` (single line), kept in sync by
  Renovate via the `github-release-attachments` datasource. Verify the pin
  without installing: the internal `make verify-keychain-pin` target (also a
  required CI check).
- **Per-shell startup:** `make agent-setup` idempotently appends a marked block
  to `~/.bashrc` that runs `eval "$(keychain agent start --eval --quiet)"`, so
  every new shell reconnects to the one long-running agent. Without the block,
  the relevant Make targets still prepare the agent themselves.
- **Proactive prepare + retry:** every SSH-consuming target runs the shared
  `scripts/run-with-ssh-agent.sh` wrapper. Terraform (`fleet`/`destroy`) forces
  the prepare; Ansible targets gate it on the internal `agent-needed` probe
  (start the agent only when a configured key's permissions would be refused).
  The wrapper retries once on a refused-key failure as a safety net.
- **Load the PVE keys:** `make ssh-agent-load` loads the per-host private keys
  recorded explicitly in `main.yml` (`users.<id>.ssh.private_key`) into the
  Keychain agent. The private path is not derived from the public one. Keys are
  kept only in agent memory; they are never written in the clear.
- **Reboot / wipe:** the agent's keys are memory-only. After a reboot (or
  `keychain wipe`) run `make ssh-agent-load` again; the agent itself is restarted
  automatically on the next shell.
- **WSL `/mnt/c` keys:** Keychain calls `ssh-add <path>` and cannot bypass
  OpenSSH's permission check, so it cannot load a `0700/0755` key on `/mnt/c`.
  That is why key loading stays in the `ssh-agent-load` playbook, whose stdin
  fallback (`ssh-add - < key`) is a gated escape hatch: it needs
  `AGENT_ALLOW_INSECURE=1` (a passphrase is not required), warns on every use,
  and expires after `agent_key_lifetime` (default `8h`). Prefer `chmod 600`.
- **Troubleshoot:** `keychain list` (loaded identities), `keychain inspect`
  (state snapshot), `keychain agent stop --all` (stop), `keychain wipe` (evict
  identities).
- **Interop:** `make fleet` / `destroy` / `pve` /
  `nixos-images` prepare the agent through the shared wrapper, so they work even
  if your shell has not yet run the `.bashrc` block.

## Cloud-Init VM user-data (first-boot bootstrap)

At VM creation, Terraform builds a `#cloud-config` snippet per OS family
(`terraform/stacks/cluster/modules/node/user_data/<os>.yaml.tftpl`), uploaded as a PVE snippet
and attached via `user_data_file_id`. It carries the whole first-boot
bootstrap (timezone, NTP, package mirror, base packages, qemu-guest-agent, a
one-time machine-id) plus the users / keys / sshd hardening:

- `hostname` = VM name (`vms` map key) — set explicitly because custom
  user-data overrides the PVE-injected local-hostname.
- `vm_defaults.timezone`, NTP (`vm_defaults.ntp_servers`) and the package
  mirror (`vm_defaults.vm_mirrors.package`; per family
  apt/pacman/suse/rhel/freebsd, `""` keeps the official repos).
- base packages per OS family (override per VM with `packages = [...]`).
- the admin user: `users.admin.username` / `users.admin.password` / groups / ssh
  pubkey (`users.admin.ssh.public_key`) / sudo (only when `users.admin.username` is
  non-empty), with `users.admin.uid`/`gid` applied on Linux cloud-init
  (`bootcmd` group + `primary_group`), FreeBSD (`runcmd` `pw`), and ignored on
  Windows (no POSIX uid/gid). Group/shell defaults are per OS family
  (sudo/wheel, `/bin/bash`, or `/bin/sh` for FreeBSD).
- root: `users.root.password` + `users.root.ssh.public_key`, with
  `disable_root: false` (empty password and no root key => no root entry). When
  the effective `sshd.PermitRootLogin` is `no`, root's pubkey is NOT written
  (root stays console/sudo only); `yes` allows root password login.
- sshd policy (`PermitRootLogin` / `PasswordAuthentication` /
  `KbdInteractiveAuthentication`) when the VM has at least one authorized key.

FreeBSD is special: FreeBSD 15.1 ships **nuageinit** (not cloud-init), which only
understands cloud-init network-config **v2** and whose `write_files` cannot
create parent directories. The node module therefore supplies a v2 network-config
for FreeBSD VMs and writes the sshd policy from `runcmd`.

Shared defaults live in tfvars under `vm_defaults`: `timezone`, `ntp_servers`,
`vm_mirrors`, `users` (`admin` / `root`; empty `admin.username` = no admin user,
empty `root.password` = no root password), `nameserver`, `searchdomain`,
`vga`, `serial0`, `node_exporter`, `upgrade_*`, `swap_size_gb`. Terraform does
NOT create the `iac` account; each iac project provisions its own. Each VM sets
its own `sshd` policy under `vms.<name>.sshd` (`PermitRootLogin`: `yes` |
`prohibit-password` | `no`; `PasswordAuthentication` /
`KbdInteractiveAuthentication`: `yes` | `no`). Each identity uses ONLY its own
explicitly configured key (no admin->root fallback; a missing key is not
installed and a `check` warns when the sshd policy is active without it). Each
VM may override any other default under `vms.<name>` with the same key path
(`timezone` / `ntp_servers` / `vm_mirrors` / `users.<role>.<field>` /
`nameserver` / `searchdomain` / `vga` / `serial0` ...); nested maps like
`users` and `vm_mirrors` merge field-by-field, so only the specified leaves
change. Password values are redacted in plan/apply output via `sensitive()`
(display redaction only — values stay plaintext in gitignored tfvars and
state). Omit a pubkey → the sshd policy is not applied (password-only login,
security relies on the VM network boundary).

**Password handling (B1)**: for cloud-init/nuageinit families
`users.admin.password` / `users.root.password` are hashed before reaching the snippet: Terraform hashes them at
plan time (SHA-512 crypt, `$6$…`) via `modules/node/scripts/hash_password.py`
(needs `python3` + `openssl` on the control node) with a deterministic per-VM
salt, and the user-data uses `hashed_passwd` (cloud-init) / `passwd` (FreeBSD
nuageinit). The Windows cloudbase-init template intentionally writes the admin
password as plaintext; treat the snippet storage and state as sensitive there.
The plaintext still lives in `terraform/envs/<CLUSTER>/terraform.tfvars` and in
the Terraform **state** — protect those with state encryption (see "Secrets &
State") and prefer SSH keys over passwords.

## VM base images (Terraform image catalog)

Terraform downloads the official cloud images and imports them directly as the
VM disk — no PVE template, no clone (NixOS is the only exception: `make
nixos-images` builds it, see below). The catalog is `vm_images` in
`terraform/stacks/cluster/images.tf`; each VM picks one with `vms.<name>.image`.

```hcl
# terraform/envs/<CLUSTER>/terraform.tfvars
vms = {
  web-01 = { vmid = 401, node = "pve-a", image = "debian-13-generic", cores = 2, memory = 2048 }
  db-01  = { vmid = 402, node = "pve-a", image = "debian-13-generic", cores = 4, memory = 8192 }
}
```

Each catalog entry declares how the image is obtained:

- `method = "import"` — uncompressed qcow2/raw. Terraform downloads it as PVE
  `import` content and the VM imports it via `disk.import_from`.
- `method = "iso"` — the disk lives on an `iso`-content storage and is imported
  via `disk.file_id`. Used for archives prepared on the host or prebuilt images:
  - `prepare = "xz"` — download `.xz`, `xz -dc` on the host (FreeBSD).
  - `prepare = "tar-qcow2"` — download `.tar.xz`, untar `disk.raw` and move it
    to `<name>.img` (Kali; no qemu-img convert).
  - `prepare = "none"` — the file is already on the host (NixOS).

Notes:
- The image storage (`image_storage`, default `local`) must expose both
  `Import` and `Iso` content; the node module prechecks this. Enabling `Import`
  is required (Datacenter > Storage > Content > Import).
- For `method = "iso"` with `prepare = "xz"` / `"tar-qcow2"` (ARCHIVES only) the
  file is downloaded and unpacked **on the PVE host**, then the downloaded
  archive is **deleted** — only the final disk image is kept in
  `<image_storage>:iso/`. A prebuilt disk needs no `prepare`: place it as
  `<name>.img` and PVE auto-detects the real content format (qcow2/raw/vhdx/vmdk).
- Images are cached per node; the base image is downloaded once and shared by all
  VMs on the node that use it.
- The VM disk (`scsi0.size`) must be ≥ the image's virtual disk size (PVE
  cannot shrink).
- First boot installs packages and enables `qemu-guest-agent` for every family.
  Set `agent = false` only for a
  guest that cannot run an agent, so plans do not block on the agent timeout.
- PVE's download-url rejects a `.qcow2`/`.xz` extension for iso content, so those
  files use `.img`; the import auto-detects the format (no `file_format` needed).

### Supported images (default catalog)

| `vms.<name>.image` | OS family | method / prepare | smoke-tested |
|---|---|---|---|
| `debian-13-generic` | debian | import | yes |
| `ubuntu-26.04-genericcloud` | debian | import | yes |
| `rocky-10-genericcloud` | rhel | import | yes |
| `fedora-44-generic` | rhel | import | yes |
| `centos-10-genericcloud` | rhel | import | yes |
| `opensuse-16.0` | suse | import | yes |
| `arch-latest` | arch | import | yes |
| `kali-2026.2-genericcloud` | kali | iso / `tar-qcow2` | yes |
| `freebsd-15.1-basic-cloudinit-ufs` | freebsd | iso / `xz` | yes |
| `nixos-generic` | nixos | iso / none (shared fallback; built by `make nixos-images`) | needs builder |
| `nixos-<vm>` (synthesized) | nixos | iso / none (per-VM, from `vms.<name>.nixos`) | needs builder |
| `windows-11` | windows | iso / none (hand-built installed disk uploaded as `.img`) | needs image |
| `openwrt` | none | iso / none (prebuilt; NO cloud-init) | place image |

Notes:

- **CentOS**: the catalog uses **CentOS Stream 10** (the actively maintained
  upstream of RHEL). Classic CentOS Linux (the RHEL rebuild) is EOL and is NOT
  supported. CentOS Stream uses the `rhel` family like Rocky/Fedora.
- **FreeBSD** uses `nuageinit` (not cloud-init): the node module supplies a v2
  network-config, writes the sshd hardening from `runcmd`, installs the base
  packages with `pkg` and enables `qemu-guest-agent`, so it behaves like the
  Linux families (`agent` can stay `true`).
- **Kali** ships only a `.tar.xz` containing `disk.raw`, so it is prepared on
  the host (`tar -xf` + `mv` to `.img`, no `qemu-img convert`); the provider's
  `zst` decompression cannot turn a tarball into a disk.
- The kernel/systemd customization for every family (timezone / NTP / mirror /
  packages / guest agent / one-time machine-id) is in `modules/node/user_data/<os>.yaml.tftpl`.
- **Windows**: supported through a hand-built **cloudbase-init** golden image
  (PVE `citype=configdrive2`, `ostype=win11`, UEFI + TPM 2.0). Build the disk by
  hand (Windows + VirtIO drivers + cloudbase-init + qemu-guest-agent + sysprep),
  convert it to `.img` (e.g. on Hyper-V), and upload it to the PVE `iso` storage.
  Scaffolding is in place (`windows-11` catalog entry, `os=windows` user-data
  family, per-VM `tpmstate0`/`bios = "ovmf"` (opt-in `secure_boot`), prebuilt disk
  `prepare="none"`). **macOS is NOT supported** (no cloud-init/cloudbase-init;
  OpenCore hackintosh boot is not a cloud-image workflow).
- **Non-cloud-init images (`os = "none"`)**: OpenWrt, … are imported
  **verbatim** — no cloud-init drive and no user-data are injected; configure the
  guest internally. They use `method = "iso"` + `prepare = "none"`. Build the
  installed disk by hand (e.g. install on Hyper-V/VMware), convert it to `.img`,
  and upload it to the PVE `iso` storage. Their EFI bootloaders are unsigned, so
  leave `secure_boot = false` (the default); with Secure Boot enabled the firmware
  rejects them (`Access Denied -- rejected probably by Secure Boot`).
- **Prebuilt images must exist**: for `prepare = "none"` Terraform downloads
  nothing. `terraform_data.image_precheck` SSHes to the node and fails with an
  actionable error if `<image_storage>:iso/<file_name>` is missing (instead
  of a cryptic `qm importdisk` failure). For a prebuilt disk, just place it there
  as `<name>.img` (content format auto-detected); use `prepare = "xz"` /
  `"tar-qcow2"` only for archives.

### NixOS images (opt-in, separate path)

NixOS has no official prebuilt cloud image, so it is the **only** image still
built outside Terraform: `make nixos-images` (`nixos_templates.yml`)
COMPILES it with nixos-generators inside a **dedicated, disposable builder LXC**
on the PVE host, then places the qcow2 on the PVE host's iso storage. Terraform
imports it via `disk.file_id`. This keeps `/nix`, the `nixbld` users and the
build OFF the hypervisor, gives the builder a dedicated disk, and bind-mounts
`vm_image_iso_dir` so the produced image needs **zero transfer**. No Nix
toolchain is needed on the control node.

Two modes (each VM sets EXACTLY ONE of `vms.<name>.image` / `vms.<name>.nixos`):

- **Shared fallback** — `vms.<name>.image = "nixos-generic"`: one image built
  from the `nixos.templates` shared flake output, used by every such VM.
- **Dedicated per-VM image** — `vms.<name>.nixos = { packages }`: its own
  image `<name>.img` containing the base tools + the listed nixpkgs packages,
  built from the flake's `nixosConfigurations.<name>` output.

- **Builder LXC (managed by the playbook)**: the playbook discovers the newest
  matching LXC template by PATTERN (`nixos.builder.template_pattern`, default
  `debian-13-standard_.*_amd64\.tar\.zst`) so no point-release is maintained,
  then creates/reuses the container (`nixos.builder` knobs: vmid, cores,
  memory, disk, storage, bridge, IP), passes `/dev/kvm` through and grants the
  build users access, and installs Nix + `nixos-generators` INSIDE it. It is
  destroyed after the build unless `nixos.builder.keep: true`.

- **Generated bridge (Terraform -> Nix)**: the per-VM list is NOT written by
  hand. `make nixos-sync` evaluates `terraform console` (the `vms` map is
  the single source of truth) and writes the gitignored
  `ansible/nix-flake/generated/vms.json`, which the flake imports.
  `make nixos-images` runs `nixos-sync` first automatically. See
  AGENTS.md -> Conventions -> "Variable ownership & generated bridges", and
  docs/design-terraform-env-terragrunt.md -> "Generated bridge".

- Configure `nixos.templates` in `host_vars/<host>/main.yml`
  (`name` + optional `attr`, default `template`). `attr` is the flake OUTPUT of
  the shipped flake `ansible/nix-flake/flake.nix`; the playbook copies that flake
  (nixpkgs pinned to `nixos-unstable`) into the container and builds
  `path:/root/nix-flake/nix-flake#<attr>`. `attr` is the bare output name
  under `nixosConfigurations` (e.g. `template`), not a full attribute path. The flake path is
  fixed (never an operator knob), and the shared `template` output is static —
  it is NOT fed by Terraform; only the per-VM outputs come from the generated
  `vms.json` bridge.
- `format` defaults to `openstack` — the image ships **cloud-init**, so the
  Terraform cloud-init user-data injection (admin user / keys / sshd hardening)
  works unchanged.
- The Nix **binary-cache substituter** inside the container is the static
  `nix_substituters` list (USTC + SJTUG `nix-channels/store`, then the official
  cache), and `system-features = kvm` is set so `make-disk-image` can run. This
  is build-machine config, NOT baked into the image.
- The built qcow2 files are placed in `vm_image_iso_dir`
  (`/var/lib/vz/template/iso`); Terraform imports the shared one via the
  `nixos-generic` catalog entry and each per-VM one via its synthesized
  `nixos-<name>` prebuilt entry (asserted by `image_precheck`).

## Terraform: choosing an image per VM + precheck

Terraform never builds templates — it imports cloud images directly. The
per-cluster topology is NOT hand-written: the host role's base slice generates,
per cluster, the gitignored `terraform/envs/<CLUSTER>/inventory.auto.tfvars`
(auto-loaded by Terraform/Terragrunt) with the cluster's single `endpoint` + its
`nodes` map, from
the PVE inventory (`ansible_host`, `datacenter.storage.vm_disks`, host/group var
`terraform_env`).

- Each VM declares `vms.<name>.image` (a key of `vm_images`) and
  `vms.<name>.node` (the PVE node) — both REQUIRED, no defaults.
- Disk storage resolves as `vms.<name>.scsi0.storage` >
  `nodes.<node>.storage`; both empty is an error.
- On apply, `terraform_data.image_precheck` SSHes to the node (host from
  `nodes.<node>.host`; via the `iac` user) and asserts the image storage
  exposes `Import` (for `import` images) and that `qemu-img` + a directory path
  exist (for prepared images). `terraform_data.image_prepare` then prepares
  archives on the host before the VM imports them.

The generated `terraform/envs/<CLUSTER>/inventory.auto.tfvars` (do not edit) looks like:

```hcl
# One cluster has exactly one endpoint (the cluster leader, or the single node).
endpoint = "https://192.0.2.10:8006/"

nodes = {
  "pve-a" = {
    host       = "192.0.2.10"
    storage = "local-lvm"
  }
}
```

And `terraform/envs/<CLUSTER>/terraform.tfvars` only keeps the per-VM business data (see "VM base images"
above for the full example).

## Secrets & State (Terraform / OpenTofu)

The password fields under `vm_defaults.users` (`admin.password` /
`root.password`) are redacted in plan/apply output via `sensitive()` (display
redaction **only**): they stay plaintext in the gitignored
`terraform/envs/<CLUSTER>/terraform.tfvars` and in the local state. `ephemeral` + write-only cannot be used here because
bpg/proxmox has no write-only attribute for the cloud-init snippet / VM user
fields. See
`docs/design-secrets-state.md` for the full analysis. The repo supports the two
tools as follows:

**OpenTofu — client-side state/plan encryption (recommended).**

- `terraform/root.hcl` renders `encryption.auto.tofu` (at `make init`) into the
  cluster's Terragrunt working copy (`.terragrunt-cache/…`, gitignored) from the
  committed `terraform/templates/encryption.pbkdf2.tofu.tpl` template. It enables AES-GCM
  state/plan encryption with a PBKDF2 key. Because it is a `.tofu` file,
  OpenTofu loads it while **Terraform ignores it entirely** — same config tree,
  no conditional logic. Select another key provider with `STATE_ENC=<name>`;
  the default is `pbkdf2` (local passphrase). The **opt-in, non-default**
  `openbao` provider is available too (see below).
- Create the passphrase once (kept OUTSIDE the repo, like the Ansible vault
  password; never overwrites):

  ```bash
  make key              # ~/.config/projects/proxmox-iac/state_encryption_passphrase
  ```

  Override the path with `TF_VAR_state_encryption_passphrase_file`. **Back it
  up**: without the passphrase the state cannot be decrypted.
- Run everything with `TF_BACKEND=tofu`:

  ```bash
  make plan TF_BACKEND=tofu
  make fleet TF_BACKEND=tofu
  ```
- **Migrating an existing plaintext state** (one-time): use the dedicated
  fallback template, then switch back to the enforced one. `make` regenerates
  `encryption.auto.tofu` from the selected template, so a hand-edit would be
  clobbered — always select a template via `STATE_ENC`:

  ```bash
  make init TF_BACKEND=tofu STATE_ENC=pbkdf2-migrate
  make fleet TF_BACKEND=tofu STATE_ENC=pbkdf2-migrate   # writes the state encrypted
  make init TF_BACKEND=tofu                              # back to enforced pbkdf2
  ```

  Teardown is the reverse: `STATE_ENC=pbkdf2-rollback` writes the state back to
  plaintext (then run Terraform, or re-migrate later). See the OpenTofu
  "Initial setup" docs for the method/fallback semantics.

**OpenBao key provider (optional, non-default).** Instead of a local passphrase,
state/plan data keys can be wrapped by an **OpenBao Transit** named key, which
gives key versioning/rotation (no AES-GCM key saturation) at the cost of a
runtime dependency (OpenBao down = state unreadable). OpenBao runs **outside
this repo** — this repo only ships the Terraform-side key provider option.
Server-side prerequisites:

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
make init  TF_BACKEND=tofu STATE_ENC=openbao-migrate
make fleet TF_BACKEND=tofu STATE_ENC=openbao-migrate
make init  TF_BACKEND=tofu STATE_ENC=openbao
```

The key name defaults to `proxmox-iac-state` (override with
`TF_VAR_state_encryption_openbao_key_name`). The server's TLS certificate must
be trusted by the control node.

**Switching between providers / tools.** The OpenTofu key provider is
interchangeable via one-time transition templates (each keeps the old provider
as a `fallback`, so nothing is lost; all verified end-to-end):

| From → To | one-time transition | then enforce |
|---|---|---|
| plaintext → PBKDF2 | `STATE_ENC=pbkdf2-migrate` | `STATE_ENC=pbkdf2` |
| PBKDF2 → plaintext (Terraform) | `STATE_ENC=pbkdf2-rollback` | — |
| plaintext → OpenBao | `STATE_ENC=openbao-migrate` | `STATE_ENC=openbao` |
| OpenBao → plaintext (Terraform) | `STATE_ENC=openbao-rollback` | — |
| PBKDF2 → OpenBao | `STATE_ENC=pbkdf2-to-openbao` | `STATE_ENC=openbao` |
| OpenBao → PBKDF2 | `STATE_ENC=openbao-to-pbkdf2` | `STATE_ENC=pbkdf2` |

Run `make init TF_BACKEND=tofu STATE_ENC=<transition>` then
`make fleet TF_BACKEND=tofu STATE_ENC=<transition>` for the transition, then
`make init TF_BACKEND=tofu STATE_ENC=<target>` to enforce the target. A mismatch
(e.g. the enforced PBKDF2 config against an OpenBao-encrypted state) fails
decryption by design — use the transition template. Terraform can only consume
a **plaintext** state, hence the rollback templates.

**Terraform — no client-side encryption.** Terraform does not support it; the
state is protected only by a backend with encryption at rest (e.g. S3 `encrypt`
+ access control). Keep secrets out of Git and prefer a remote backend.

**State backend (optional).** Default is `local` (state under
`terraform/envs/<CLUSTER>/state/`); remote is opt-in:

```bash
cp terraform/backends/s3.tfbackend.example terraform/backends/s3.tfbackend  # fill in
make init  CLUSTER=pve_cluster_1 STATE_BACKEND=s3   # root.hcl generates the cluster backend, then init
make fleet CLUSTER=pve_cluster_1 STATE_BACKEND=s3
```

`STATE_BACKEND=s3` covers AWS S3 **and** any S3-compatible store (MinIO, Ceph RGW,
Cloudflare R2, Backblaze B2, Wasabi, ...) via `endpoint` / `use_path_style` in
the `.tfbackend`. Migrate with `init -migrate-state`. Set `STATE_BACKEND=local` to
go back. `gcs` / `azurerm` are future additions.

**Provider lock files are per tool.** The active `terraform/.terraform.lock.hcl`
is gitignored; `make restore` restores the correct one for `TF_BACKEND`
(`.terraform.lock.hcl.terraform` / `.terraform.lock.hcl.opentofu`) and
`make save` records the active one after `init`.

> **Tool switch rewrites state provider addresses.** OpenTofu rewrites the
> provider addresses **stored in the state** to `registry.opentofu.org/*`.
> Switching back to Terraform then makes `terraform init` install those foreign
> providers and pollutes the active lock with **both** namespaces, so it no
> longer matches the saved `.terraform.lock.hcl.terraform`. After returning to
> Terraform, rewrite the addresses and re-restore the lock:
>
> ```bash
> terraform state replace-provider \
>   registry.opentofu.org/bpg/proxmox registry.terraform.io/bpg/proxmox
> terraform state replace-provider \
>   registry.opentofu.org/hashicorp/external registry.terraform.io/hashicorp/external
> make restore TF_BACKEND=terraform   # active lock == .terraform.lock.hcl.terraform
> ```

### Terraform state & drift

- **Identity** is the resource address, not the VMID:
  `module.node["<node>"].proxmox_virtual_environment_vm.this["<vm name>"]`. The
  `vms` map key is part of the address — renaming or removing a key destroys the
  old VM and creates a new one (use a `moved` block to rename without rebuild).
  `vmid` is a normal attribute (ForceNew → change = replace).
- **Change detection** = refresh (provider reads PVE) + per-attribute diff against
  the desired config. A difference is reported as in-place update, or as
  replace (`-/+`) for `ForceNew` attributes (e.g. `vmid`, `disk.file_id`).
  `plan/apply -refresh=false` skips the read and therefore misses drift.
- **Omitted attributes**: a schema **default** (our `optional(..., default)`)
  becomes the desired value → out-of-band edits are corrected. An
  **Optional+Computed** attribute that is not set is "provider decides" →
  out-of-band edits are preserved. Purely **Computed** attributes are read-only.
- **`ignore_changes`** is a static list (Terraform rejects conditional lists). We
  ignore `machine` and `started`:
  - `machine` only has an effect for **Windows** guests: PVE pins Windows machine
    types to a versioned string (`pc-q35-<ver>+pveN`) and persists it in the VM
    config, which would otherwise be a perpetual in-place diff. Linux/other
    guests keep `q35` (the runtime `+pveN` resolution is not stored), so this
    ignore is a no-op for them.
  - `started` is operator-owned: `vms.<name>.started` (`"true"` | `"false"` |
    `"ignored"`) only selects the power state at **creation**. Afterwards a
    manual start/shutdown is never reverted by `make fleet`; autostart on host
    boot is `onboot`. See `docs/terraform-vms.md` -> Power state.
- **Scope**: Terraform manages the PVE-level VM definition (hardware, cloud-init
  payload). It does **not** manage anything inside the guest (packages, services,
  users/config created after first boot); the cloud-init snippet only takes effect
  on first boot.
- **Manually created VMs are NOT deleted**: Terraform only acts on what is in its
  state. A VM created in the PVE UI that is absent from both `vms` and state is
  ignored. Conflicts only arise if a manual VM reuses a `vmid` declared in
  `vms` (apply errors). To bring an existing VM under management, `terraform
  import 'module.node["<node>"].proxmox_virtual_environment_vm.this["<name>"]'
  <vmid>` and then add it to `vms` with the same `vmid`.

## PVE Online Upgrade (minor version, dist-upgrade)

Proxmox minor-version upgrades are performed with `apt dist-upgrade` (never
plain `apt upgrade`), followed by a reboot when a new kernel was installed.
This is part of the pve playbook (upgrade slice):

- Playbook: `ansible/playbooks/site.yml` (hosts: `all_clusters`)
- Role: `ansible/roles/host` (upgrade slice, guarded)

Recommended timing — **fresh install, before creating any VM**:

```bash
make deploy    # bootstrap -> base -> upgrade -> NUT -> PBS
```

The upgrade step is gated by a **fresh-install guard** (default on): if the
node has any RUNNING guests it is skipped.

On-demand upgrade of existing (production) nodes:

```bash
make upgrade  # FORCED; prints a risk warning first
ansible-playbook -i ansible/inventory/hosts.yml \
  ansible/playbooks/site.yml --limit pve-node-1 -e system_upgrade_require_fresh_install=false
```

Behavior:
- `apt update && apt dist-upgrade -y` (equivalent: `ansible.builtin.apt upgrade: dist`, non-interactive `force-confold/confdef`)
- Optionally `apt autoremove` orphaned packages
- Detects kernel change by comparing the newest `/boot/vmlinuz-*` image with the
  running kernel (`uname`); reboots automatically when they differ
  (`system.upgrade.reboot_on_kernel_upgrade: true`)
- **Old-kernel cleanup** (`system.upgrade.remove_old_kernels: true`): once the
  newest kernel is booted, Proxmox kernels older than the RUNNING one are
  purged (the running + newest are always kept)
- Prints `pveversion -v` at the end
- Guard variable `system.upgrade.require_fresh_install` (default `true`) toggles
  the fresh-install check; `make upgrade` sets it to `false`

## Guest OS upgrade policy (unattended-upgrades-class + node_exporter metrics)

Per-VM guest patching is controlled by `vm_defaults.upgrade_policy` /
`vms.<name>.upgrade_policy` and the window `vm_defaults.upgrade_time`
(`HH:MM`, default `03:00`) / `vms.<name>.upgrade_time`:

| value | auto-apply updates | auto-reboot | writes metrics |
|---|---|---|---|
| `off` (default) | no | no | no |
| `notify` | no | no | yes |
| `upgrade` | yes (security; blacklist excluded) | no | yes |
| `upgrade-reboot` | yes | yes | yes |

Implemented per OS family: **debian/kali** (`unattended-upgrades`), **rhel**
(`dnf-automatic`, `upgrade_type=security`), **suse** (`zypper patch --category
security` timer), **arch** (full `pacman -Syu` timer — rolling, no security
subset, use `notify` unless you accept that), **freebsd** (`freebsd-update cron`
+ `pkg upgrade` via cron), **nixos** (declarative `system.autoUpgrade`, baked
into the image via the generated bridge). `os = "none"` / `windows` must stay
`off` (Terraform validates this loudly). `vm_defaults.upgrade_blacklist`
(per-VM override) is a list of package-name regexes excluded from auto-apply AND
counted separately — the default excludes the container runtime, kernel and
NVIDIA driver, which must only be updated in a maintenance window.

`storage-1` additionally runs **zfs_exporter** (`pdf/zfs_exporter` v2.5.1,
pinned by SHA256 in the guest `exporters` module when `zfs` is in `modules`) on `192.0.2.41:9134`, because the
node_exporter ZFS collector exposes pool/dataset *activity* but no capacity. It
is scraped by the container-stack Prometheus (`zfs-exporter` job, file_sd) and
rendered by the `zfs` Grafana dashboard's Capacity row.

Every supported guest wires the node_exporter **textfile** collector directory
and a daily timer at `upgrade_time` that writes `node_os_upgrades_pending`,
`node_os_upgrades_excluded`, `node_os_security_upgrades`, `node_os_reboot_required`.
Alerts/rules and scrape targets live in the EXTERNAL container-stack project
(Prometheus `file_sd`): adding a monitored VM only requires adding its
`<ip>:9100` target to `targets.json` there — no Prometheus reload is needed.

`notify` disables the auto-apply mechanism (apt: `apt-daily-upgrade.timer`;
rhel/suse/arch: the timer is not enabled) but still refreshes package lists and
writes metrics. `upgrade` / `upgrade-reboot` enable it with the blacklist and
`Automatic-Reboot` (apt) / `reboot=when-needed` (dnf) / `zypper needs-rebooting`
honoured. On apt, `needrestart` is pinned to list-only
(`$nrconf{restart} = 'l'`) so an interactive `apt upgrade` never restarts the
container runtime.

Security count (apt): Debian 13's `mirror+file://` sources make
`apt list --upgradable` show `unknown` (the suite is lost), so the apt script
does NOT derive security updates from it. Instead it sums the built-in
node_exporter `apt` collector's security-origin series
(`apt_upgrades_pending{origin=~".*security.*"}`), which still knows the origin
(`node_os_security_upgrades`). `node_os_upgrades_pending` = total upgradable;
`node_os_upgrades_excluded` = how many match `upgrade_blacklist`. If node_exporter
is not yet reachable when the timer runs, the security count falls back to 0.

Maintenance window for the blacklisted items (docker/nvidia/kernel): update only
after (1) a current PBS restore point, (2) reading upstream release notes, and
(3) notifying consumers / confirming no critical jobs, then upgrade + reboot and
verify (`systemctl status docker`, `docker ps`, healthchecks, `nvidia-smi`).

## PVE Web/API RBAC (Ansible-owned)

The host role's `rbac` slice (day-0, `pveum`) owns ALL PVE-side RBAC:

- the **`iac@pve` bootstrap API token**, granted a least-privilege
  **custom role** (`TerraformProvisioner`) with the explicit `pve_api_privs`
  list in `roles/host/vars/main.yml` (`VM.Allocate`/`Audit`/`Backup`/`Clone`/
  `Config.*`/`Console`/`GuestAgent.Audit`+`Unrestricted`/`Migrate`/`PowerMgmt`/
  `Snapshot`+`Snapshot.Rollback`, `Datastore.Allocate`/`AllocateSpace`/
  `AllocateTemplate`/`Audit`, `Mapping.Audit`/`Use`, `SDN.Audit`/`Use`,
  `Sys.Audit`/`Modify`; no all-Datastore grant and no `Permissions.Modify`),
  persisting the secret to the gitignored
  `terraform/envs/<CLUSTER>/ansible.auto.tfvars` (auto-loaded by Terraform).
  Terraform only consumes it.
- the optional operator **`<admin username>@pam`** identity from
  `datacenter.permissions.users.admin.userid` (non-empty) -> creates the PAM GUI
  user and reconciles `admin.enable` with its configured PVE ACLs (default
  `path: /`, `roleid: Administrator`) and OS PAM account
  (`users.admin.username`). An empty `admin.userid` creates no admin PVE user.
  `root@pam` is fixed and explicitly disabled via
  `datacenter.permissions.users.root.enable: false`; `iac@pve` is fixed with
  `enable: true` as the token-only API identity and has no PVE password. The
  `iac` OS user deliberately gets NO PVE identity.

## PCIe / USB passthrough

The host role has an opt-in **passthrough** slice. It prepares the PVE host and
registers PVE resource mappings; VMs then reference a device by mapping
**name**. Configuration lives in `host_vars/<host>/main.yml`
(`datacenter.resource_mappings.pci.enable`,
`datacenter.resource_mappings.pci.devices`, `vfio_blacklist_drivers`,
`datacenter.resource_mappings.usb.enable`, `datacenter.resource_mappings.usb.devices`);
a complete desensitized device menu is in `host_vars/example/main.yml`.

```bash
make pve TAGS=base,passthrough       # base + passthrough
# NOTE: the site preflight is untagged, so it always runs; list only the
# task slices you need.
```

A **reboot is required** (kernel cmdline + vfio early load); the slice does not
reboot for you.

### Prerequisites (detected; missing => warn + skip, no changes)

- CPU virtualization (`vmx`/`svm` in `/proc/cpuinfo`)
- IOMMU groups present (`/sys/kernel/iommu_groups` non-empty)
- `dmesg` shows `DMAR:` (Intel VT-d) or `AMD-Vi`

If any is missing: enable VT-x/AMD-V **and** VT-d/AMD-Vi in the BIOS, reboot,
then re-run. When they pass, the slice makes these host changes:

| What | Where |
|------|-------|
| `intel_iommu=on iommu=pt` (or `amd_iommu=on`) | `GRUB_CMDLINE_LINUX_DEFAULT` + `update-grub` |
| `vfio`, `vfio_iommu_type1`, `vfio_pci` load early | `/etc/initramfs-tools/modules` + `/etc/modules-load.d/vfio-pci.conf` + `update-initramfs -u -k all` |
| `options vfio-pci ids=<vendor:device>,...` | `/etc/modprobe.d/vfio-pci.conf` |
| `blacklist <driver>` per `vfio_blacklist_drivers` | `/etc/modprobe.d/vfio-blacklist.conf` |
| PVE resource mappings (`name -> device`) | `pvesh create /cluster/mapping/pci` |

> The **initramfs early load** is what makes vfio-pci claim the functions before
> `nouveau`/`snd_hda_intel`. Without it a function already claimed by
> `snd_hda_intel` (a GPU's HDMI audio) is never rebound.

### Declaring devices

```yaml
datacenter:
  resource_mappings:
    pci:
      enable: true
      devices:
        - id: gpu            # raw PVE resource-mapping id, referenced by Terraform
          map:
            id: "<vendor:device>"   # from `lspci -nn`
            path: "<BDF>"           # this host's function BDF
        - id: gpu-audio
          map:
            id: "<vendor:device>"
            path: "<BDF>"
        - id: hba
          map:
            id: "<vendor:device>"
            path: "<BDF>"
```

Only `id` / `map.id` / `map.path` are required. One mapping per
PCIe **function** (a GPU = `gpu` + `gpu-audio`); name by role/model, never BDF.

> **Device vs driver — they are not the same thing.**
> A device can (and should) be passed even when its driver is **shared** with a
> host device. Example: a GPU's HDMI audio function shares the driver
> `snd_hda_intel` with the onboard audio, yet it passes fine — `vfio-pci` claims
> that function by `ids=<vendor:device>`, and the host keeps its onboard audio.
> Verified live: host `00:1f.3 -> snd_hda_intel`, `01:00.1 -> vfio-pci`, guest
> sees the passed audio function.
> What you must **not** do is **blacklist** that shared driver (blacklisting is
> global and would disable the onboard audio too). The auto-detection skips
> shared drivers for exactly this reason; do not override it.

### Detection -> PVE resource mapping

For each device the slice reads sysfs (no manual properties):

```
subsystem-id  <- /sys/bus/pci/devices/<BDF>/subsystem_vendor + subsystem_device
iommugroup    <- basename(readlink -f /sys/bus/pci/devices/<BDF>/iommu_group)
```

then registers the mapping (idempotent):

```
pvesh create /cluster/mapping/pci --id <name> \
  --map 'id=<vendor:device>,node=<node>,path=<BDF>,subsystem-id=<sv:sd>,iommugroup=<grp>'
```

`iommugroup` is **mandatory**: PVE rejects a mapping that lacks it when a VM
starts (`missing expected property 'iommugroup' for device ...`).

### Ansible -> Terraform mapping bridge

VMs never hardcode a BDF. Ansible exports the cluster-wide mapping tables into a
gitignored JSON vars file that Terraform auto-loads:

```
pvesh get /cluster/mapping/{pci,usb} --output-format json
        │  mapping_bridge.yml (on the PVE host)
        ▼  stdin {"pci":[...], "usb":[...]}
roles/host/files/mapping_bridge.py   (control node, stdlib only)
        ▼
terraform/envs/<CLUSTER>/passthrough.auto.tfvars.json   { "pci_mappings": {...}, "usb_mappings": {...} }
        ▼  Terraform auto-loads *.auto.tfvars.json
var.pci_mappings / var.usb_mappings -> modules/node
        ▼
vms.<name>.passthrough = [{ name = "gpu" }, { name = "zigbee", kind = "usb" }]
```

`mapping_bridge.py` parses PVE's `map` list of `k=v` strings (e.g.
`id=<vendor:device>,node=<node>,path=<BDF>,subsystem-id=<sv:sd>,iommugroup=<grp>`)
into structured objects. It is invoked by `mapping_bridge.yml` from **both** the
base slice (`terraform_bridge`) and the passthrough slice, so the file always
tracks the current mappings.

**Why Python?** It is not strictly mandatory, but it is the cheapest correct
option: (a) PVE's `k=v` strings need two-level parsing with optional/oddly-named
keys (`subsystem-id` has a dash, `iommugroup` does not) — trivial in Python,
brittle in Jinja; (b) the output must be **strict JSON**, which `json.dump`
guarantees; (c) it uses **only the standard library** (`json`, `sys`), so there
is no `requirements.txt` to pin and nothing for Renovate to track — `python3` is
already a control-node prerequisite (`hash_password.py`). A `jq` one-liner could
replace it if `jq` were a dependency; staying in Python avoids that.

### Consuming in Terraform

```hcl
passthrough = [
  { name = "gpu" },                                     # "pci" (default) -> hostpci0
  { name = "gpu-audio" },                               #                 -> hostpci1
  { name = "zigbee-dongle", kind = "usb", usb3 = true }, #                 -> usb0
]
```

`modules/node` expands these to `hostpciN` / `usb` and validates at plan time
that each name exists in the right table **and belongs to the VM's node**. The
raw `hostpci = [...]` list remains as an escape hatch. The per-VM field is
`vms.<name>.passthrough` (root `variables.tf`, mirrored in
`modules/node/variables.tf`): `{ name, kind?, pcie?, xvga?, rombar?, usb3? }`.
`var.pci_mappings` / `var.usb_mappings` are the generated tables, not the
selector; do not set them.

### Sharing a device between VMs — don't

A physical PCI/USB device (and its whole IOMMU group) can be owned by **only one
running VM at a time** — VFIO is single-owner. Two VMs *can* list the same
mapping name (Terraform won't stop you; a `check` in `modules/node` warns at
plan time), but the second VM will **fail to start** while the first holds it.
Best practice:

| Want to share | Do this instead |
|---------------|-----------------|
| One GPU across several VMs | **SR-IOV** Virtual Functions (AMD/Intel/Arc) or **vGPU** (NVIDIA, licensed); or run the workload in a single VM and expose it over the network |
| One NIC across VMs | **SR-IOV VFs** (one VF per VM) |
| HBA/storage across VMs | don't share the HBA — export storage over the network (NFS/iSCSI/SMB) |
| USB device across VMs | pass the whole controller to one VM; or USB/IP; hot-plug moves it between stopped/running VMs |

The only legitimate "same mapping in two VMs" case is a deliberate **time-share**
(only one VM runs at a time); the plan-time `check` allows it but warns. Each
**mapping name still resolves to exactly one device** — never register two names
for the same BDF.

Targets for this homelab: the **storage VM (`storage-1`) gets the HBA
mapping** (it runs ZFS and manages all ZFS/data disks — the PVE host runs NO
ZFS/ZED by default; the only opt-in PVE-host ZFS is a `pbs.datastore.fs: zfs`
datastore) and the **docker host VM gets the GPU** (`gpu` + `gpu-audio`).

### `vfio_blacklist_drivers` — auto-detected, with a safety guard

`vfio_blacklist_drivers` writes `/etc/modprobe.d/vfio-blacklist.conf` with one
`blacklist <driver>` line each. It stops the host's **in-tree driver** from
claiming a passed-through device (or, for an HBA, from touching its disks)
before `vfio-pci` binds it.

**It is optional — leave it unset.** The role then **auto-detects** the safe set
from `datacenter.resource_mappings.pci.devices`:

1. For each declared BDF it finds the owning / would-own driver (the current
   `/sys/bus/pci/devices/<BDF>/driver`, else the `Kernel modules:` entry from
   `lspci -nnk -s <BDF>` when `vfio-pci` already owns it).
2. A candidate driver is kept **only if it exclusively owns passed-through
   devices**. If it also owns a device you are **not** passing through (boot
   NVMe/`nvme`, SATA/`ahci`, console GPU/`i915`, management NIC, onboard
   audio/`snd_hda_intel`, ...) it is **skipped** — blacklisting it is the classic
   way to render the host unbootable.
3. The role prints the effective set, the skipped shared drivers, and any
   passed-through device still on its in-tree driver (i.e. vfio did not claim it
   — expected before the reboot).

If you set `vfio_blacklist_drivers` explicitly it is used **verbatim**, but the
same shared-driver check becomes a hard **failure**:

```
vfio_blacklist_drivers includes snd_hda_intel, which also owns device(s) that
are NOT being passed through ... Remove it, or set
vfio_blacklist_allow_host_shared_drivers: true to override at your own risk.
```

An explicit list is useful only for drivers that are **not currently loaded** and
therefore cannot be verified (e.g. `nvidia` before the proprietary driver is
installed, or an AMD driver on a machine whose GPU is currently on vfio).

**When do you actually need a blacklist?** Usually never: `options vfio-pci
ids=...` plus the **initramfs early load** already claim the devices. Check after
a reboot — if `lspci -nnk -s <BDF>` still shows the in-tree driver instead of
`vfio-pci`, blacklist that (exclusive) driver. It is applied at boot, so a reboot
is required; it cannot unbind an already-loaded running driver.

Owner-driver reference (confirm on *your* host with `lspci -nnk -s <BDF>`):

| Device | Owning driver(s) |
|--------|---------------------|
| NVIDIA GPU | `nouveau` (open) / `nvidia` (proprietary) |
| AMD GPU | `amdgpu` (newer) / `radeon` (older) |
| Intel iGPU | `i915` |
| SAS/SATA HBA | `mpt3sas` (LSI/Broadcom), `megaraid_sas` |
| NVMe | `nvme` |
| NIC | `ixgbe`, `i40e`, `ice`, `mlx5_core`, `r8169` |
| GPU HDMI audio | `snd_hda_intel` |

Example audit (a host with an NVIDIA discrete GPU + an LSI HBA, console on the
Intel iGPU):

| Candidate | Verdict |
|-----------|---------|
| `nouveau` | **keep** — exclusively owns the passed GPU (console is `i915`) |
| `nvidia` | harmless no-op today (not installed); only useful once it exists |
| `radeon` | pointless — no AMD hardware on this host |
| `mpt3sas` | **keep** — exclusively owns the passed HBA |
| `snd_hda_intel` | **must skip** — also owns the onboard audio (`00:1f.3`) |

### Forcing a host-shared device without blacklisting

A host-shared driver (e.g. `snd_hda_intel` owning both a passed-through GPU audio
function and the onboard audio) must not be blacklisted, but that does **not**
mean the device can never be passed. Blacklisting is only one blunt tool;
everything below is **device-scoped** and leaves the driver available to the
host's other devices:

1. **initramfs early `vfio-pci` load** (already the role default): `vfio-pci`
   loads from the initramfs with `options vfio-pci ids=<vendor:device>` and
   claims the function before the in-tree driver probes. This is what normally
   wins the race.
2. **Kernel cmdline** equivalent, when `vfio-pci` is built in:
   `vfio-pci.ids=<vendor:device>` (or `pci-stub.ids=...`).
3. **Forced device-scoped bind** (runtime, non-persistent):
   ```bash
   echo <BDF> > /sys/bus/pci/drivers/<current-driver>/unbind
   echo <BDF> > /sys/bus/pci/drivers/vfio-pci/bind   # only if vfio-pci is loaded
   ```
   Unbinding **one function** does not affect the driver's other devices.
4. **Persistent device-scoped bind** via `driver_override` (a udev rule matched
   on the exact vendor:device or BDF):
   ```
   # /etc/udev/rules.d/99-vfio-pci-passthrough.rules
   ACTION=="add", SUBSYSTEM=="pci", ATTR{vendor}=="0x<vvvv>", ATTR{device}=="0x<dddd>", ATTR{driver_override}="vfio-pci"
   ```
5. **Module ordering** with `softdep` instead of blacklisting:
   `/etc/modprobe.d/vfio-order.conf` → `softdep snd_hda_intel pre: vfio-pci`.

So the answer to "shared driver ⇒ forever un-passable" is **no**: force the
*specific device* to `vfio-pci`; never blacklist the *host-shared driver*. Only
if you are willing to lose the host's other users of that driver do you use
`vfio_blacklist_allow_host_shared_drivers: true` (e.g. give up onboard audio).

### When a device genuinely can't be passed through (last resort)

Two root causes — diagnose which one before acting:

```bash
# A. IOMMU-group isolation: list the members of the device's group
readlink -f /sys/bus/pci/devices/<BDF>/iommu_group
for x in /sys/kernel/iommu_groups/<N>/devices/*; do lspci -nns "$(basename "$x")"; done
#   Does the bridge/root port support ACS?
lspci -vvv -s <bridge/port-BDF> | grep -i acs

# B. Driver can't release the function
modinfo <driver> 2>/dev/null || echo "no module -> likely built-in"
grep -E "CONFIG_.*=y" /boot/config-$(uname -r) | grep -i <driver>
```

**Decision order — prefer hardware/topology over kernel hacks:**

1. **Reseat the card into another PCIe slot** whose root port yields a clean
   IOMMU group. This is the single most effective fix for (A) and costs nothing
   risky. (Server/consumer root ports differ; the same card can be isolated in
   one slot and not another.)
2. **Pass the WHOLE IOMMU group** — acceptable only when *every* member can go to
   the same VM (e.g. a GPU + its audio + its PCIe bridge). If any member is
   host-critical, stop.
3. **Change the mechanism** instead of fighting the group: SR-IOV Virtual
   Function / vGPU, an independent **USB controller** (USB mappings) instead of a
   PCI function, or a **network-shared** service (NFS/iSCSI/SMB).
4. **`pcie_acs_override=downstream,multifunction`** (kernel cmdline) — **LAST
   RESORT and a security compromise**: it fakes ACS so the IOMMU can split groups
   that the hardware does not actually isolate, breaking DMA-isolation
   guarantees. Only on hardware you fully control, never on a shared/hostile-GPU
   host, and document it. This repo does **not** set it for you.
5. **Built-in driver (B)**: try device-scoped `driver_override` + a udev rule; if
   the driver exposes a parameter to skip the device (e.g. a per-card
   `enable=`/`probe_mask`), use that. Rebuilding PVE kernels is out of scope.
6. **Give up gracefully**: keep the device on the host and expose its function
   another way (NFS/iSCSI, a container with `/dev` access, a small service). A
   device you cannot isolate safely is not worth compromising the whole host.

**Safety rails:** keep IPMI/console access; keep a fallback kernel/GRUB entry;
back up first; never blacklist the boot disk / management NIC / console; test
with the target VM stopped; and record *why* the exception exists in
`host_vars/<host>/main.yml`.

### Automated prechecks (warn by default, fail in strict mode)

The passthrough slice runs two **advisory** prechecks on every run. They change
nothing on the host; they surface, *before* you try to boot a VM, the exact
conditions above. Default is a **warning**; add
`-e datacenter_mappings_pci_strict=true` to make them **fatal** (same
warn-first style as the BIOS prerequisite gate):

1. **IOMMU-group viability** — for each declared device it enumerates the group;
   if a member is **not** in `datacenter.resource_mappings.pci.devices`, it warns. Fix: pass the
   whole group, reseat the card into a slot with a clean group, or drop the
   device. (This host: GPU + GPU-audio share group 17 and are both declared, so
   it is clean.)
2. **Built-in drivers** — reads `/lib/modules/$(uname -r)/modules.builtin`:
   - if `vfio_pci` is built-in, `options vfio-pci ids=` is **ignored** → use
     `vfio-pci.ids=<ids>` on the kernel cmdline;
   - if a candidate in-tree driver is built-in, `blacklist` is **ineffective** →
     use a device-scoped udev `driver_override` rule (the device may otherwise be
     unpassable).

If you ignore a warning, the failure still appears later at `qm start` as
`Error: VM start` (PVE/QEMU "group not viable" / bind failure) — the precheck
just moves it earlier and tells you why.

### HBA passthrough — manual detection steps

An HBA (SAS/SATA controller) is passed as a **whole card**; once bound to vfio
the host loses the disks behind it, so verify before you flip it.

1. **Identify the controller**
   ```bash
   lspci -nnk | grep -iA3 -E 'sas|raid|scsi|sata'
   # -> BDF <BDF> ; vendor:device [<vendor:device>] ; "Kernel driver in use: mpt3sas"
   ```
2. **Check IOMMU-group isolation** (the group must be safe to hand over):
   ```bash
   readlink -f /sys/bus/pci/devices/<BDF>/iommu_group
   for x in /sys/kernel/iommu_groups/<N>/devices/*; do lspci -nns "$(basename "$x")"; done
   ```
   If the group also contains a boot-critical device, pass the **whole group** or
   (last resort) isolate with ACS override — not recommended.
3. **Map the disks behind the HBA** and confirm none is the PVE boot disk:
   ```bash
   lsblk -S -o NAME,HCTL,SIZE,MODEL   # HCTL maps a disk to its SCSI host
   lsscsi -H                           # host<N> -> controller
   ls -l /sys/block/sdX/device         # -> .../hostN/... owning HBA
   ```
4. **Ensure the host is not using those disks**: `zpool import` (list only),
   `cat /proc/mdstat`, `pvs`, `blkid`. The PVE host must NOT import a pool that
   belongs to the guest.
5. **Declare + blacklist**, e.g.:
   ```yaml
   datacenter:
     resource_mappings:
       pci:
         devices:
           - id: hba
             map:
               id: "<vendor:device>"
               path: "<BDF>"
   vfio_blacklist_drivers: ["mpt3sas"]
   ```
6. **Apply + reboot**, then verify the card moved to vfio:
   ```bash
   make pve TAGS=base,passthrough
   ssh <pve> 'lspci -nnk -s 02:00.0 | grep -i "driver in use"'   # expect vfio-pci
   ```
7. **Attach in Terraform**: `passthrough = [{ name = "hba" }]` on the storage VM (`storage-1`).

> Data safety: back up before the first attempt and keep a console/IPMI path — a
> wrong group or blacklist can make the disks (or the host) unreachable.

### USB passthrough

Individual USB devices (PC/SC smart-card readers, cellular modems, dongles,
radios, license keys) use PVE's **USB resource mappings** — a different table
from PCI. Declare them in `host_vars/<host>/main.yml`; the `passthrough` slice
creates, updates and removes the mappings for you (same slice as PCIe; run it
with `make pve TAGS=base,passthrough`):

```yaml
datacenter:
  resource_mappings:
    usb:
      enable: true
      devices:
        - id: estkme-dot        # mapping name used by Terraform
          map:
            id: "0bda:0165"     # vendor:product from `lsusb`
            # path omitted on purpose: matches the device on ANY USB port
        - id: usb-modem
          map:
            id: "<vendor:product>"
```

The role scans `/sys/bus/usb/devices` for each `map.id` (vendor:product) and
registers a PVE mapping with `id=<vendor:product>,node=<node>`; **without
`map.path` the mapping matches the device on any USB port** (PVE only uses
`path` when it is present). Both a USB CCID reader and a USB cellular modem are
USB devices at this layer; a pure PCIe/M.2 module is not and belongs under
`datacenter.resource_mappings.pci`. Free-text `description` is optional and is appended to the
role's marker so the role can clean it up later; manual mappings without the
marker are never removed.

Gate behaviour:

- **Device absent**: the role warns and creates no new mapping. If an
  Ansible-managed mapping already exists for a declared device it is kept, so
  runtime USB hotplug (unplug/replug into another USB port) can reattach
  without a VM restart; if no mapping exists, the bridge (`var.usb_mappings`)
  has no entry and Terraform soft-skips (`no usb entry`) instead of failing
  the plan.
- **`enable: false` or device removed from `devices`**: the role deletes the
  Ansible-managed PVE USB mappings, refreshes the bridge, and the next
  `make fleet` removes the VM's `usb` entry (a running VM may need a
  stop/start or reboot for QEMU to detach the device).

Hotplug behaviour: the mapping has no `map.path`, so PVE resolves it to
`usb-host,vendorid=...,productid=...` and QEMU can reacquire the device on
another USB port while the VM keeps running. The role does not watch udev
events; hotplug persistence relies on the retained mapping/VM `usbN` entry.
If a running VM does not show the device after replug, verify
`/sys/bus/usb/devices` on the VM and restart the VM (or re-run
`make pve TAGS=base,passthrough` followed by `make fleet`). A declared device
that is merely unplugged keeps its mapping; remove it from `devices` (or set
`enable: false`) only when you intend to delete its mapping.

Reference a mapping by name in the VM's `passthrough` list:

```hcl
passthrough = [
  { name = "estkme-dot", kind = "usb" },
  { name = "usb-modem", kind = "usb", usb3 = true },
]
```

The bridge exports `/cluster/mapping/usb` into `var.usb_mappings`; the mapping
name is checked against the VM's node when present. Missing USB mappings are
soft-gated (skipped); missing PCI mappings still fail at plan time. The raw
`usb { host = "<vendor:product>" }` escape hatch is not used by this project —
prefer the mapping so the role and bridge stay authoritative.

### Common passthrough hardware

| Hardware | Mechanism | Notes |
|----------|-----------|-------|
| GPU + GPU audio | PCIe mapping | one mapping per function; HDMI/DP audio separate |
| SAS/SATA HBA | PCIe mapping | whole card; host loses the disks |
| Dedicated NVMe | PCIe mapping | often shares its group with the PCIe port |
| NIC (10/25/40G) | PCIe mapping | one per port; SR-IOV VFs configured differently |
| USB host card | PCIe mapping | pass the whole xHCI card |
| Sound / capture / tuner | PCIe mapping | — |
| Intel iGPU (Quick Sync) | NOT a mapping | `/dev/dri` to containers, or Arc SR-IOV |
| Single raw disk/partition | NOT a mapping | attach by `/dev/disk/by-id` |

## NUT (UPS power) — master only

Playbook: `ansible/playbooks/site.yml` (hosts: `all_clusters`).
Role: `ansible/roles/host` (nut slice; `--tags nut` for a solo run).

- The **PVE host is the only NUT master** (netserver) for the single UPS
  (e.g. APC Back-UPS via `usbhid-ups`).
- **Hardware pre-detection**: `nut-scanner` probes the USB bus; if no supported
  UPS is found the UPS configuration is skipped (no failure).
- **Passwords**: `vault_nut_admin_password` and `vault_nut_slave_password` are
  auto-generated (unless present) into the encrypted host vault
  (`host_vars/<host>/vault.yml`); read them with `make view HOST=<host>` (no
  generated-secrets summary is printed).
- **Slaves are SELF-MANAGED** — this repo does NOT run a `nut_slave` role.
  Every protected machine configures itself and connects to the master:

  | Device | How it consumes the master |
  |--------|----------------------------|
  | Raspberry Pi (RPi OS/Debian) | manual `nut-client` (netclient) or monitoring script |
  | Home Assistant OS | built-in NUT integration (read-only + automations) or a community add-on |
  | TrueNAS Core/SCALE | Services → UPS → Mode: **Slave** (its own UI/API) |

  Connection recipe for all slaves:
  `ups@<pve-ip>` on TCP `3493`, account **`slave`**, password =
  `vault_nut_slave_password` (stored in the vault; read with `make view`).

## PBS (backup) — local on the PVE host

Proxmox Backup Server runs **locally on the PVE host** (host role pbs slice).
Datastore path defaults to `/mnt/pbs_datastore`; the filesystem
`pbs.datastore.fs` (default `ext4`, allowed: `ext4` / `xfs` / `zfs`) selects the
backing model:

- **`ext4` / `xfs`** — block-device filesystem. Set `pbs.datastore.device_id`
  (the enable switch) to the disk's stable `/dev/disk/by-id` name; the role
  resolves it and mounts that path via fstab with `defaults,noatime,nofail`.
- **`zfs`** — pre-mounted dataset. Leave `pbs.datastore.device_id` empty and
  point `pbs.datastore.path` at an already-mounted ZFS dataset (create the
  zpool/dataset yourself); the role skips the fstab mount and asserts the path
  is really a mounted ZFS dataset.

- **Recommended repository**: a dedicated internal disk or an external PSSD,
  **never the system disk** (system-disk failure would destroy the backups).
  Manual one-time prep: attach disk → `lsblk -f` → `mkfs.ext4` (or `mkfs.xfs`
  matching `pbs.datastore.fs`) → `ls -l /dev/disk/by-id/` → set
  `pbs.datastore.device_id` in `host_vars/<host>/main.yml` to that disk's stable
  by-id name (prefer the `wwn-*` link; `ata-*` / `nvme-*` / `usb-*` are the
  fallback; for a partition use the `-partN` link). The filesystem UUID is NOT
  used — it changes on every `mkfs`, so the by-id name is the durable locator.
  For `zfs`: create the pool/dataset first and make sure it is mounted at
  `pbs.datastore.path` instead.
- **Formatting is opt-in and destructive; by default the role never writes to
  the disk.** On every run the pbs slice **detects** the current state and
  reacts:
  - the by-id device is missing → fails with `ls -l /dev/disk/by-id/` guidance;
  - the device exists but its filesystem differs from `pbs.datastore.fs` → by
    default fails with the detected vs configured type (no silent reformat);
  - the device exists and the filesystem matches → skips and mounts it
    idempotently by the by-id path.

  To let the role format the device instead of doing it by hand, pass the
  opt-in knobs — **prefer a one-shot `-e`, not a value persisted in
  `host_vars`**:

  | Knob | Default | Effect |
  |------|---------|--------|
  | `pbs.datastore.format` | `false` | Allow the role to create the filesystem (`mkfs.<pbs.datastore.fs>`) when the device is unformatted or holds a different one; an already-correct filesystem is skipped (idempotent). |
  | `pbs.datastore.format_force` | `false` | Also **re**format a device that already holds `pbs.datastore.fs` (unconditional wipe). Requires `pbs.datastore.format` too. |

  Examples (both destroy data on the datastore device):

  ```bash
  make pve ANSIBLE_FLAGS='-e pbs_datastore_format=true'                              # format if not already correct
  make pve ANSIBLE_FLAGS='-e pbs_datastore_format=true -e pbs_datastore_format_force=true'  # force rebuild
  ```

  One-shot extra-vars target the **flat role aliases** (`pbs_datastore_format`,
  `pbs_datastore_format_force`): a nested
  `-e '{"pbs":{"datastore":{"format":true}}}'` would replace the whole mapping
  and drop `device_id`, so the slice would skip PBS instead of formatting.

  The slice always **refuses to format a mounted device** and prints a warning
  before writing. There is deliberately **no interactive "format this disk?"
  prompt**: a question mid-run breaks idempotency (and `--check`, CI,
  `deploy`) and cannot protect a non-interactive operator from
  fat-fingering the wrong disk; the explicit opt-in variable is the safe
  automation path.
- The dedicated **`backup@pbs`** user (`pbs_user`) gets a `DatastorePowerUser`
  ACL (`pbs_role`) on the datastore. The role must include `Datastore.Prune`
  (PowerUser prunes only OWNED backups); with `DatastoreBackup` the backup
  itself succeeds but PVE's `prune-backups` step fails the whole job with
  `permission check failed - missing Datastore.Modify|Datastore.Prune`. Its
  password is auto-generated into
  `host_vars/<host>/vault.yml` (`vault_pbs_backup_password`); read it with
  `make view` (no generated-secrets summary is printed).

### Finding `pbs.datastore.device_id` (hardware names are error-prone)

`pbs.datastore.device_id` is the **name under `/dev/disk/by-id/`** — never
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
| Disk replaced | Update `pbs.datastore.device_id` to the new disk's by-id. Re-formatting changes the UUID anyway, so the by-id name is the durable locator. |

After the PBS side is ready:

1. **Register the repository as PVE storage** (Ansible, host role pbs slice):
   the local datastore is registered AUTOMATICALLY as PVE storage id
   `pbs-local` (fingerprint read from the local PBS cert) — nothing to fill.
   Then `make pve`.

2. **Per-VM backup jobs** (Terraform, `proxmox_backup_job`): declare a
   `backup = { storage = ..., schedule?, mode?, compress?, prune-backups? }`
   block on the VM in `terraform/envs/<CLUSTER>/terraform.tfvars` (`vms` map);
   `prune-backups` uses the raw PVE retention keys (`keep-daily`, `keep-weekly`,
   `keep-monthly`). Use `pbs-local` for the local datastore. Defaults:
   snapshot/zstd, nightly `02:00` (PVE systemd-calendar event, NOT cron), GFS
   retention (`keep-daily=7`, `keep-weekly=4`, `keep-monthly=3`). Omit the block
   → no backup job for that VM.

## Package mirror (Debian suite root)

Two independent mirror knobs cover the PVE host and the VMs:

- **PVE host** — `system.apt.debian.uri` in `host_vars/<host>/main.yml` is the Debian
  suite root ending in `/debian` (e.g.
  `https://mirrors.tuna.tsinghua.edu.cn/debian`); the security suite derives
  from the same root (`…/debian-security`). The host role's `mirror` slice
  redirects the PVE host's Debian base sources (deb.debian.org /
  security.debian.org, one-line, deb822 and Debian 13 `mirror+file://` lists
  under `/etc/apt/mirrors/`) before any apt operation. Empty keeps official
  repositories; there are no provider aliases.
- **VM guests** — Terraform `vm_defaults.vm_mirrors.package.apt` (and the other
  `vm_defaults.vm_mirrors.package.*` managers) in
  `terraform/envs/<CLUSTER>/terraform.tfvars`, overridable per VM via
  `vms.<name>.vm_mirrors.package.*`; consumed by cloud-init user-data per VM.

Proxmox repositories (enterprise / no-subscription) are **never** redirected —
they are configured by the `pve` role.

## Vault (ansible-vault)

- Vault password: `~/.config/projects/proxmox-iac/ansible_vault_password` (**outside the
  repo**, chmod 600); decryption is automatic via
  `ANSIBLE_VAULT_PASSWORD_FILE` (exported by the Makefile).
- Vault files are **gitignored (NOT committed)** — secrets stay local-only:
  one encrypted `host_vars/<host>/vault.yml` per host (operator-set values plus
  the auto-generated passwords). Only the `*.example` templates are committed
  (e.g. `host_vars/example/vault.yml.example`).

```bash
# The 256-bit password is created by the first prep/edit/view; back it up:
cat ~/.config/projects/proxmox-iac/ansible_vault_password
make view HOST=<host>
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
| Ansible can't find a host | The static inventory `ansible/inventory/hosts.yml` holds PVE hosts only (cluster groups under `all_clusters`); opted-in VMs appear dynamically in the `vms` group from Terraform `vm_inventory` via `scripts/vm_inventory_dynamic.py` |
| No qemu-agent data in PVE | Guest agent enabled in VM options (module sets it); service must be started inside the VM |
| Subscription popup reappears | Re-run `make pve` (or `--tags nag`) after a PVE upgrade (replace keeps a backup) |
| `openipmi.service` fails on a host/guest without IPMI BMC | Default `openipmi` package behavior (PVE base install; on Debian guests `prometheus-node-exporter` Recommends pulls it in). Harmless when no IPMI hardware is present; not managed by this repo. |
## Manual verification on a disposable host

The cases `tests/` cannot cover: they need a real PVE host, the provider API and
destructive steps. Run them on a disposable host (or a throwaway cluster) with
its own Terraform state backend and a dedicated `iac@pve` token, read-only checks
first, destructive ones last, and evidence under
`/tmp/opencode/test-run-<stamp>/artifacts/<case>/`, redacted. The expected result
is the contract — a deviation is a defect to record, not a reason to skip.

### Terraform

- [ ] `make init` + `make plan` on a fresh cluster produce the expected resource set;
      `make fleet` creates it and a second `make plan` is empty.
- [ ] `terraform.tfvars.example` covers every operator variable (`make lint` runs
      `audit_tfvars.py`); the real `terraform.tfvars` and the bootstrap
      `*.auto.tfvars` stay gitignored.
- [ ] State is encrypted and locked as documented; `make save` / `make
      restore` round-trip without touching the resources.
- [ ] A `destroy` of the test cluster removes every resource it created (no orphaned
      disks, bridges or tokens) and leaves the rest of the cluster alone.
- [ ] `make fmt` and `terraform validate` are clean after a documented knob change.

### PVE host

- [ ] `make deploy`: `iac` created with passwordless sudo and the configured
      keys; the `iac@pve` user and token exist with the documented privileges; a
      second run changes nothing.
- [ ] `make pve` converges the host (packages, subscription nag, networking, NUT,
      mirrors) and a second run is `changed=0`.
- [ ] The host's secrets live in the vault (`0600`, encrypted) and `-vvv` shows no
      value; the token bridge file is not tracked by git.

### VM fleet

- [ ] `make fleet` converges the declared fleet; every VM is visible in PVE and
      reachable over SSH, and a second run reports no change.
- [ ] Cloud-init runs (user, keys, network) and a resized VM picks up the new
      memory/cores after the documented restart.
- [ ] `make configure` converges the guest runtime modules (network, zfs, samba, exporters, houston, gpu, honk, region) and
      a second run is `changed=0`.
- [ ] A GPU passthrough VM's `gpu` module converges and `nvidia-smi` works after
      the documented reboot.
- [ ] The documented backup path produces a guest backup that can be restored into
      the test cluster.
- [ ] `make lint` and `make test` are green; `git ls-files` shows only `example/`
      under `ansible/inventory/host_vars`.
- [ ] `AGENTS.md`, `docs/` and this runbook match observed behaviour; a
      contradiction is recorded as a defect.
