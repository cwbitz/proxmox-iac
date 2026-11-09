# Terraform variables (shared cluster stack). Assign real values per unit in
# terraform/envs/<unit>/tfvars/terraform.tfvars (gitignored).
# [REQUIRED] = you must set it; [OPTIONAL] = has a working default.

# --- Connection (one endpoint per unit; see providers.tf) --------------------

variable "tls_insecure" {
  description = "[OPTIONAL] Skip TLS verification (self-signed PVE cert)"
  type        = bool
  default     = true
}

variable "snippet_storage_id" {
  description = "[OPTIONAL] PVE storage that stores cloud-init snippets (must enable 'Snippets' content)"
  type        = string
  default     = "local"
}

variable "image_storage_id" {
  description = "[OPTIONAL] PVE storage used to cache downloaded images and to hold preprocessed/prebuilt disks. Must support 'Import' (for method=import) and 'Iso' content (for method=iso), e.g. the default `local` directory storage."
  type        = string
  default     = "local"
}

# --- VM guest-wide settings (cloud-init) -------------------------------------

variable "timezone" {
  description = "[OPTIONAL] Timezone set inside each VM at first boot (cloud-init)."
  type        = string
  default     = "UTC"
}

variable "ntp_servers" {
  description = "[OPTIONAL] NTP servers configured inside each VM (systemd-timesyncd). Empty => leave the image default."
  type        = list(string)
  default     = []
}

variable "mirror_sites" {
  description = "[OPTIONAL] Named mirror sites (name => base URL). `vm_mirrors.package` values are KEYS into this map, so each base URL lives in exactly one place. Add your own regional/self-hosted sites."
  type        = map(string)
  default = {
    ustc   = "https://mirrors.ustc.edu.cn"
    tuna   = "https://mirrors.tuna.tsinghua.edu.cn"
    aliyun = "https://mirrors.aliyun.com"
  }
}

variable "vm_mirrors" {
  description = <<-EOT
    [OPTIONAL] Guest mirror / proxy settings, in THREE categories:
      * package         - one entry per PACKAGE MANAGER (apt / pacman / suse /
                          rhel / freebsd). Each value is a `mirror_sites` KEY
                          ("" => that manager keeps its official repositories).
      * docker_registry - Docker Hub registry mirrors (list) for the Docker
                          daemon.json / podman registries.conf.
      * github          - GitHub proxy ROOT for git `url.insteadOf`.
  EOT
  type = object({
    package = optional(object({
      apt     = optional(string, "")
      pacman  = optional(string, "")
      suse    = optional(string, "")
      rhel    = optional(string, "")
      freebsd = optional(string, "")
    }), { apt = "", pacman = "", suse = "", rhel = "", freebsd = "" })
    docker_registry = optional(list(string), [])
    github          = optional(string, "")
  })
  default = {}
}

variable "vm_image_mirror_root" {
  description = "[OPTIONAL] Base-image download mirror ROOT. Each `vm_images` entry is fetched from `<root><mirror_path>` unless it sets its own `url`. Empty (default) => each entry must provide its own `url`. Most public mirrors host package repos, NOT cloud images, so entries generally carry explicit urls."
  type        = string
  default     = ""
}

# --- Shared VM admin identity (defaults; per-VM overrides live in the vms map) --
# Credentials of the user cloud-init creates INSIDE each VM. Terraform-only and
# fully decoupled from the PVE host's `host_ssh_identities.admin.user` (Ansible owns the host
# OS user and all PVE RBAC). Set explicitly to create the VM admin user; empty
# => no admin user in the VM.
# Both are sensitive: plan/apply output is redacted. NOTE: `sensitive` is display
# redaction only — values remain plaintext in terraform/envs/<unit>/terraform.tfvars and in the state
# file. At-rest protection is a separate concern (roadmap: SOPS / encrypted state).

variable "admin_user" {
  description = "[OPTIONAL] Shared cloud-init admin username created inside each VM. Empty => no admin user. Per-VM override: vms.<name>.admin_user"
  type        = string
  sensitive   = true
  default     = ""
}

variable "admin_password" {
  description = "[OPTIONAL] Shared cloud-init admin password (password sudo) for the in-VM user. Empty => no admin password. Per-VM override: vms.<name>.admin_password"
  type        = string
  sensitive   = true
  default     = ""
}

# Fixed UID:GID allocation scheme (project convention). The admin user is the
# "shared data identity": the SAME numeric identity on the PVE host
# (host_admin_uid/gid) and inside every VM, so shared data (e.g. NFS exports)
# has consistent ownership. Per-VM override: vms.<name>.admin_uid / admin_gid.
variable "admin_uid" {
  description = "[OPTIONAL] Fixed UID for the in-VM admin user (shared data identity; matches the PVE host admin UID). Per-VM override: vms.<name>.admin_uid"
  type        = number
  default     = 5000
}

variable "admin_gid" {
  description = "[OPTIONAL] Fixed primary GID for the in-VM admin user (matches admin_uid; useradd gives the same-named group this GID). Per-VM override: vms.<name>.admin_gid"
  type        = number
  default     = 5000
}

variable "root_password" {
  description = "[OPTIONAL] Shared cloud-init root password (console/sudo) set inside each VM. Empty => no root password. Per-VM override: vms.<name>.root_password. Root SSH PASSWORD login stays disabled by the sshd hardening (key-only root)."
  type        = string
  sensitive   = true
  default     = ""
}

# Fleet-wide defaults merged into each VM when the per-VM field is unset. Per-VM
# values override (an explicit [] overrides admin_groups to "no groups").
variable "vm_defaults" {
  description = "[OPTIONAL] Fleet-wide defaults merged into each VM when the per-VM field is unset."
  type = object({
    # Unset => the per-OS family default is used (sudo/wheel, /bin/bash or /bin/sh).
    admin_groups = optional(list(string))
    shell        = optional(string)
    # Public key installed for the ADMIN user (per-VM override:
    # vms.<name>.admin_ssh_pubkey_file). Root's key is root_ssh_pubkey_file.
    admin_ssh_pubkey_file = optional(string)
    # Public key installed for the IAC automation user (uid/gid 6000,
    # NOPASSWD sudo) that the optional Ansible guest layer connects as. Empty
    # => no iac user. Per-VM override: vms.<name>.iac_ssh_pubkey_file.
    iac_ssh_pubkey_file    = optional(string)
    root_ssh_pubkey_file   = optional(string)
    permit_root_login      = optional(string, "prohibit-password")
    sshd_hardening_enabled = optional(bool, false)
    dns = optional(object({
      domain  = optional(string)
      servers = optional(list(string))
    }))
    # Console/display defaults (per-VM override: vms.<name>.console). noVNC needs
    # only a VGA display; xterm.js uses a serial device and coexists with either;
    # SPICE replaces the display (qxl) so it is mutually exclusive with noVNC.
    # `xtermjs` unset => family default: true except `windows` (client Windows has
    # no usable interactive serial console, so its xterm.js tab is dead weight).
    console = optional(object({
      xtermjs = optional(bool)
      spice   = optional(bool, false)
    }), {})
    # Install + enable prometheus-node-exporter in every cloud-init VM (default
    # ON). The NixOS image bakes it declaratively from the same flag. Per-VM
    # override: vms.<name>.node_exporter; false => the cloud-init block is not
    # rendered at all (no install, no service).
    node_exporter = optional(bool, true)
    # Guest OS upgrade policy (per-VM override: vms.<name>.upgrade_policy).
    #   off            - install nothing (default)
    #   notify         - install the checker; WRITE metrics only (no auto-apply/reboot)
    #   upgrade        - also auto-apply SECURITY updates (blacklist excluded), never reboot
    #   upgrade-reboot - also auto-apply and reboot when required
    upgrade_policy = optional(string, "off")
    # Package-name regexes excluded from auto-apply AND counted separately in the
    # metrics (the runtime/kernel/GPU driver that must only be updated in a
    # maintenance window). Per-VM override: vms.<name>.upgrade_blacklist.
    upgrade_blacklist = optional(list(string), [
      "^docker\\.io$", "^docker-ce", "^docker-ce-cli", "^containerd", "^runc$",
      "^linux-image", "^linux-headers", "^linux-modules", "^nvidia",
    ])
    # Preferred guest upgrade / reboot window (HH:MM, 24h). Per-VM override:
    # vms.<name>.upgrade_time. Used for the reboot time (apt) and the update
    # timers (rhel/suse/arch/freebsd) / system.autoUpgrade.dates (nixos).
    upgrade_time = optional(string, "03:00")
    # Guest swap size in GiB, backed by a /swapfile created at first boot
    # (cloud-init families / FreeBSD nuageinit) or declaratively (NixOS). 0
    # (default) => no swap. Per-VM override: vms.<name>.swap_size_gb.
    swap_size_gb = optional(number, 0)
  })
  default = {}
  validation {
    condition = contains(
      ["prohibit-password", "no"],
      var.vm_defaults.permit_root_login,
    )
    error_message = "vm_defaults.permit_root_login must be 'prohibit-password' or 'no'."
  }
  validation {
    condition = contains(
      ["off", "notify", "upgrade", "upgrade-reboot"],
      var.vm_defaults.upgrade_policy,
    )
    error_message = "vm_defaults.upgrade_policy must be one of: off, notify, upgrade, upgrade-reboot."
  }
  validation {
    condition     = can(regex("^([01][0-9]|2[0-3]):[0-5][0-9]$", var.vm_defaults.upgrade_time))
    error_message = "vm_defaults.upgrade_time must be HH:MM (24-hour), e.g. 03:00."
  }
  validation {
    condition     = var.vm_defaults.swap_size_gb >= 0
    error_message = "vm_defaults.swap_size_gb must be >= 0 (GiB; 0 disables swap)."
  }
}

# Optional tag discipline (fleet-wide). Non-empty => EVERY guest tag must start
# with one of these dimension prefixes and each prefix may appear at most ONCE
# per guest (["role-", "env-"] therefore means "one role-* and one env-*").
# Empty (default) => only the structural rules apply (PVE charset, no
# duplicates), so an operator-invented tag is never rejected. Enforced as a
# resource precondition, because a variable validation cannot read another
# variable.
variable "vm_tag_prefixes" {
  description = "[OPTIONAL] Guest-tag dimension prefixes (e.g. [\"role-\", \"env-\"]); empty = structure-only validation."
  type        = list(string)
  default     = []
  validation {
    condition     = alltrue([for p in var.vm_tag_prefixes : can(regex("^[a-z0-9_][a-z0-9_+.-]*-$", p))])
    error_message = "vm_tag_prefixes entries must be lowercase PVE tag prefixes ending in '-', e.g. \"role-\"."
  }
}

# Fleet-wide PBS backup default. When `enabled = true` every VM gets a
# `proxmox_backup_job` unless it overrides with `vms.<name>.backup` or opts out
# with `vms.<name>.backup_enabled = false`.
variable "vm_backup_defaults" {
  description = "[OPTIONAL] Fleet-wide PBS backup default. enabled=true auto-adds every VM to a backup job (per-VM `backup` overrides; `backup_enabled=false` opts out)."
  type = object({
    enabled      = optional(bool, false)
    storage      = optional(string, "pbs-local")
    schedule     = optional(string, "02:00")
    keep_daily   = optional(number, 7)
    keep_weekly  = optional(number, 4)
    keep_monthly = optional(number, 3)
    mode         = optional(string, "snapshot")
    compress     = optional(string, "zstd")
  })
  default = {}
  validation {
    condition = contains(
      ["snapshot", "suspend", "stop"],
      var.vm_backup_defaults.mode,
    )
    error_message = "vm_backup_defaults.mode must be 'snapshot', 'suspend' or 'stop'."
  }
  validation {
    condition = contains(
      ["none", "lzo", "gzip", "zstd"],
      var.vm_backup_defaults.compress,
    )
    error_message = "vm_backup_defaults.compress must be 'none', 'lzo', 'gzip' or 'zstd'."
  }
}

# --- VM fleet -----------------------------------------------------------------

variable "vms" {
  description = "[REQUIRED] VM fleet definition. Each VM must reference a base image via vms.<name>.image (key into `vm_images`) and set its PVE node via vms.<name>.node_name. ip_cidr/gateway are the code-side IPAM source of truth; leave ip_cidr empty (\"\") for DHCP."
  type = map(object({
    vm_id = number
    # PVE node the VM is placed on. REQUIRED: must be a key of `nodes`.
    node_name = string
    # Static IPv4 with prefix (e.g. "10.10.10.21/24") or "" for DHCP.
    ip_cidr   = optional(string, "")
    gateway   = optional(string, "")
    cores     = optional(number, 2)
    memory_mb = optional(number, 2048)
    # Balloon minimum in MiB (0/omitted = no balloon device). Set it below
    # `memory_mb` to let pvestatd reclaim guest memory under host pressure.
    memory_floating_mb = optional(number)
    # Storage for the VM's disk. Empty => use nodes.<node_name>.storage_id
    # (which is required); both empty is an error.
    disk_storage_id = optional(string, "")
    disk_size_gb    = optional(number, 20)
    # Disk interface: PVE SCSI controller model. `virtio-scsi-single` is required
    # if `disk_iothread = true`. Default matches the provider's own default.
    scsihw        = optional(string, "virtio-scsi-pci")
    disk_discard  = optional(bool, true)  # advertise TRIM/discard to the guest
    disk_iothread = optional(bool, false) # dedicated IO thread (needs single queue)
    disk_ssd      = optional(bool, false) # present the disk as an SSD to the guest
    bridge        = optional(string, "vmbr0")
    vlan_id       = optional(number)
    # NIC model: virtio (best, needs guest drivers) | e1000e | e1000 | rtl8139 |
    # vmxnet3. Use e1000e for guests whose image lacks virtio-net drivers.
    nic_model = optional(string, "virtio")
    # PVE guest tags (OPTIONAL). Always validated structurally: PVE charset and
    # no duplicates. The optional `vm_tag_prefixes` knob adds a vocabulary
    # discipline (e.g. exactly one `role-*` + one `env-*`). See
    # docs/terraform-vms.md -> Tags.
    tags    = optional(list(string), [])
    on_boot = optional(bool, false)
    # Initial power state at creation: "true" | "false" | "ignored" (default).
    # The power state is NOT reconciled afterwards: Terraform ignores it on every
    # later apply, so a manually started/stopped VM is left alone. Use `on_boot`
    # for host-boot behaviour. See docs/terraform-vms.md -> Power state.
    started       = optional(string, "ignored")
    startup_order = optional(number, 0)
    # Whether the VM runs the QEMU guest agent. true => the provider waits for
    # the agent (IP reporting / graceful shutdown). Set false only for guests
    # whose image cannot run an agent, so plans/applies don't block on the agent
    # timeout (all catalog families install one, including FreeBSD).
    agent_enabled = optional(bool, true)
    # Per-VM console override (unset fields fall back to vm_defaults.console).
    console = optional(object({
      xtermjs = optional(bool)
      spice   = optional(bool)
    }))
    # QEMU machine type. "q35" (default, modern PCIe) or "pc" (i440fx, legacy).
    machine_type = optional(string, "q35")
    # CPU model presented to the guest. "host" = passthrough (fastest; blocks
    # live migration between heterogeneous hosts). Clusters should use a baseline
    # like "x86-64-v2-AES" or "kvm64".
    cpu_type = optional(string, "host")
    # Firmware: "seabios" (legacy BIOS, default) or "ovmf" (UEFI). "ovmf"
    # auto-creates the required EFI disk. GPU passthrough does NOT require
    # OVMF — enable it only for UEFI-only guests (e.g. Windows 11).
    bios = optional(string, "seabios")
    # TPM 2.0 state device (required by Windows 11; only add it when the guest
    # needs it). Emits a `tpm_state` block on the VM's disk storage.
    tpm = optional(bool, false)
    # OVMF Secure Boot (pre-enrolled keys). Requires bios = "ovmf". OFF by
    # default: it is never required to boot a PVE guest (Windows 11 installs and
    # boots without it). Most UEFI guests ship unsigned bootloaders (TrueNAS,
    # openwrt, ...) and are REJECTED when it is on ("Access Denied -- rejected
    # probably by Secure Boot"). Enable explicitly only for verified-boot guests
    # (e.g. a hardened Windows 11 build / BitLocker attestation).
    secure_boot = optional(bool)
    # Optional PCI(e) passthrough devices, one object per hostpciN. Prefer
    # `mapping` (a PVE resource mapping name created by the pve role) — it works
    # with api_token and survives hardware/slot changes. Raw `id` requires the
    # provider to run as root (incompatible with api_token), so leave it empty.
    hostpci = optional(list(object({
      device  = string
      mapping = optional(string, "")
      id      = optional(string, "")
      pcie    = optional(bool, true)
      xvga    = optional(bool, false)
      rombar  = optional(bool, true)
    })), [])
    # Ergonomic passthrough by PVE resource-MAPPING NAME (Ansible-generated
    # `passthrough.auto.tfvars.json` -> var.pci_mappings / var.usb_mappings), so
    # no raw BDF is written here. Each entry resolves to a `hostpciN`
    # (kind = "pci", default) or `usb` (kind = "usb") device; the name must exist
    # in the mapping table and belong to the VM's node (validated at plan time).
    passthrough = optional(list(object({
      name   = string
      kind   = optional(string, "pci")
      pcie   = optional(bool, true)
      xvga   = optional(bool, false)
      rombar = optional(bool, true)
      usb3   = optional(bool, false)
    })), [])
    # Base image to import (key into the `vm_images` catalog). Set EXACTLY ONE
    # of `image` or `nixos`; `nixos` selects a dedicated per-VM NixOS image.
    image = optional(string)
    # First-class per-VM NixOS: when set, this VM gets a DEDICATED NixOS image
    # built from the flake by the generated bridge (`<name>.qcow2`, iso/none),
    # containing the base tools plus these extra nixpkgs packages. Mutually
    # exclusive with `image`; use `image = "nixos-generic"` for the shared
    # fallback image instead.
    nixos = optional(object({
      packages = optional(list(string), [])
      docker   = optional(bool, true)
    }))
    # Optional package list override for the first-boot bootstrap (a per-family
    # default is used otherwise). Ignored by the nixos family (packages are
    # baked into the image via `nixos.packages`) and by images with os = "none".
    packages = optional(list(string))
    # Optional extra first-boot commands for THIS VM, appended to the base
    # template's `runcmd` inside the SAME cloud-config document. (Do NOT use a
    # separate cloud-init document/MIME part: cloud-init's cross-document merge
    # treats `runcmd` as last-wins and would DROP the base's runcmd.) Cloud-init
    # families only (debian/rhel/suse/arch/kali/nixos).
    #
    # NOTE: GPU driver installation/initialization is NOT maintained by this
    # project — vendors/OSes/hardware models differ too much. Add your own
    # commands here (the RTX 3050-on-Debian recipe is documented as tested).
    extra_runcmd = optional(list(string), [])
    # Per-VM cloud-init user overrides (unset => shared default; [] / "" override).
    admin_user             = optional(string)
    admin_password         = optional(string)
    admin_groups           = optional(list(string))
    admin_uid              = optional(number)
    admin_gid              = optional(number)
    shell                  = optional(string)
    admin_ssh_pubkey_file  = optional(string)
    iac_ssh_pubkey_file    = optional(string)
    root_password          = optional(string)
    root_ssh_pubkey_file   = optional(string)
    permit_root_login      = optional(string)
    sshd_hardening_enabled = optional(bool)
    # Per-VM node_exporter toggle (unset => vm_defaults.node_exporter => true).
    # false omits the cloud-init install/enable block entirely; ignored by the
    # nixos family (baked into the image via the generated bridge) and by
    # os = "none" / windows (no cloud-init).
    node_exporter = optional(bool)
    # Per-VM upgrade policy / blacklist / time (unset => vm_defaults.*).
    upgrade_policy    = optional(string)
    upgrade_blacklist = optional(list(string))
    upgrade_time      = optional(string)
    # Per-VM guest swap size in GiB (unset => vm_defaults.swap_size_gb => 0).
    # Backed by a /swapfile created at first boot; unsupported for
    # os = "none" / "windows" (must resolve to 0). 0 => no swap.
    swap_size_gb = optional(number)
    # Per-VM DNS override (unset => vm_defaults.dns => built-in default).
    dns = optional(object({
      domain  = optional(string)
      servers = optional(list(string))
    }))
    # Per-VM PBS backup. Precedence:
    #   `backup` block      -> explicit config (wins over everything below)
    #   `backup_enabled=false` -> never create a job (opt out of the fleet default)
    #   `backup_enabled=true`  -> use vm_backup_defaults
    #   unset                  -> use vm_backup_defaults.enabled
    backup_enabled = optional(bool)
    backup = optional(object({
      storage      = string
      schedule     = optional(string, "02:00")
      keep_daily   = optional(number, 7)
      keep_weekly  = optional(number, 4)
      keep_monthly = optional(number, 3)
      mode         = optional(string, "snapshot")
      compress     = optional(string, "zstd")
    }), null)
  }))
  validation {
    condition = alltrue([
      for name, vm in var.vms : length(trimspace(vm.node_name)) > 0
    ])
    error_message = "Every VM must set vms.<name>.node_name explicitly (the PVE node it runs on)."
  }
  validation {
    condition = alltrue([
      for name, vm in var.vms : contains(keys(var.nodes), vm.node_name)
    ])
    error_message = "vms.<name>.node_name must be a key of `nodes` (the pve role generates `nodes` from the PVE inventory)."
  }
  validation {
    condition = alltrue([
      for name, vm in var.vms :
      length(trimspace(vm.disk_storage_id != "" ? vm.disk_storage_id : try(var.nodes[vm.node_name].storage_id, ""))) > 0
    ])
    error_message = "VM disk storage is required: set vms.<name>.disk_storage_id or a non-empty nodes.<node_name>.storage_id. No default is applied."
  }
  validation {
    condition = alltrue([
      for name, vm in var.vms :
      (vm.image != null) != (vm.nixos != null)
    ])
    error_message = "Each VM must set EXACTLY ONE of `image` (a `vm_images` catalog key) or `nixos` (a dedicated per-VM NixOS image). Use image = \"nixos-generic\" for the shared NixOS fallback."
  }
  validation {
    condition = alltrue([
      for name, vm in var.vms :
      vm.nixos != null || contains(keys(var.vm_images), vm.image)
    ])
    error_message = "vms.<name>.image must be a key of the `vm_images` catalog (see images.tf)."
  }
  validation {
    condition = alltrue([
      for name, vm in var.vms :
      contains(
        ["prohibit-password", "no"],
        coalesce(vm.permit_root_login, var.vm_defaults.permit_root_login, "prohibit-password"),
      )
    ])
    error_message = "vms.<name>.permit_root_login must be 'prohibit-password' or 'no'."
  }
  validation {
    condition = alltrue([
      for name, vm in var.vms :
      vm.upgrade_policy == null || contains(["off", "notify", "upgrade", "upgrade-reboot"], vm.upgrade_policy)
    ])
    error_message = "vms.<name>.upgrade_policy must be one of: off, notify, upgrade, upgrade-reboot."
  }
  validation {
    condition = alltrue([
      for name, vm in var.vms :
      vm.upgrade_time == null || can(regex("^([01][0-9]|2[0-3]):[0-5][0-9]$", vm.upgrade_time))
    ])
    error_message = "vms.<name>.upgrade_time must be HH:MM (24-hour), e.g. 03:00."
  }
  validation {
    condition = alltrue([
      for name, vm in var.vms :
      coalesce(vm.swap_size_gb, var.vm_defaults.swap_size_gb, 0) >= 0
    ])
    error_message = "vms.<name>.swap_size_gb must be >= 0 (GiB; 0 disables swap)."
  }
  validation {
    # Swap is backed by a guest /swapfile; os = "none" (TrueNAS/OpenWrt) has no
    # cloud-init at all and "windows" uses cloudbase-init, so swap must stay 0.
    condition = alltrue([
      for name, vm in var.vms :
      coalesce(vm.swap_size_gb, var.vm_defaults.swap_size_gb, 0) == 0 ||
      contains(
        ["debian", "kali", "rhel", "suse", "arch", "freebsd", "nixos"],
        vm.nixos != null ? "nixos" : try(var.vm_images[vm.image].os, ""),
      )
    ])
    error_message = "vms.<name>.swap_size_gb is not implemented for os = \"none\" / \"windows\"; leave it 0 for those."
  }
  validation {
    # Static networking needs BOTH ip_cidr and gateway; DHCP needs neither.
    # Defining only one is ambiguous (an empty gateway would be passed to PVE /
    # the guest network-config).
    #
    # `ip_cidr`/`gateway` are `optional(string, "")`, so test the attributes
    # directly: `coalesce(x, "")` ERRORS on the empty string a DHCP VM carries
    # ("no non-null, non-empty-string arguments"), which is exactly the case this
    # validation is meant to allow.
    condition = alltrue([
      for name, vm in var.vms :
      (trimspace(vm.ip_cidr) == "") == (trimspace(vm.gateway) == "")
    ])
    error_message = "vms.<name>: set BOTH ip_cidr and gateway (static IP) or NEITHER (DHCP) — defining only one is not allowed."
  }
  validation {
    condition = alltrue([
      for name, vm in var.vms : alltrue([
        for tag in vm.tags : can(regex("^[a-z0-9_][a-z0-9_+.-]*$", tag))
      ])
    ])
    error_message = "vms.<name>.tags entries must be valid PVE tags: lowercase letters/digits plus '_', '-', '+' and '.'; the first character must not be '-' (PVE rejects ':' and '=')."
  }
  validation {
    condition = alltrue([
      for name, vm in var.vms : length(vm.tags) == length(distinct(vm.tags))
    ])
    error_message = "vms.<name>.tags must not repeat a tag."
  }
}
