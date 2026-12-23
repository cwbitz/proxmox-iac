# Terraform variables (shared cluster stack). Assign real values per unit in
# terraform/envs/<unit>/terraform.tfvars (gitignored).
# [REQUIRED] = you must set it; [OPTIONAL] = has a working default.
#
# PVE-backed operator keys mirror the raw PVE API/config field names and
# hierarchy. Project-only containers, gates and cross-resource derivations are
# documented extensions.

# --- Connection (one endpoint per unit; see providers.tf) --------------------

variable "insecure" {
  description = "[OPTIONAL] Skip TLS verification (self-signed PVE cert); raw provider `insecure`"
  type        = bool
  default     = true
}

variable "image_storage" {
  description = "[OPTIONAL] PVE storage id (raw `/storage` `storage` field) used to cache downloaded images and to hold preprocessed/prebuilt disks. Must support 'Import' (for method=import) and 'Iso' content (for method=iso), e.g. the default `local` directory storage."
  type        = string
  default     = "local"
}

variable "snippet_storage" {
  description = "[OPTIONAL] PVE storage id (raw `/storage` `storage` field) that stores cloud-init snippets (must enable 'Snippets' content)"
  type        = string
  default     = "local"
}

# --- Base-image download mirror ROOT (Terraform download, not a VM knob) -----

variable "vm_image_mirror_root" {
  description = "[OPTIONAL] Base-image download mirror ROOT. Each `vm_images` entry is fetched from `<root><mirror_path>` unless it sets its own `url`. Empty (default) => each entry must provide its own `url`. Most public mirrors host package repos, NOT cloud images, so entries generally carry explicit urls."
  type        = string
  default     = ""
}

# --- Fleet-wide VM defaults (per-VM overrides live in `vms`) ------------------
# Every guest-wide setting is a default here; a VM overrides only the fields it
# needs via the same key path under `vms.<name>` (scalars replace, nested maps
# merge field-by-field). `users` follows the shared iac `users` hierarchy
# (`admin` / `root`), with `name`, `password` and `ssh.public_key`. Terraform
# does not create the `iac` account; each iac project provisions its own.
# Passwords are plaintext in gitignored tfvars + state (display-only redaction
# via `sensitive()`); use OpenTofu state encryption or an encrypted backend.
variable "vm_defaults" {
  description = "[OPTIONAL] Fleet-wide VM defaults merged into each VM when the per-VM field is unset (timezone, ntp_servers, vm_mirrors, users, sshd, nameserver, searchdomain, vga, serial0, node_exporter, upgrade_*, swap_size_gb)."
  type = object({
    timezone    = optional(string, "UTC")
    ntp_servers = optional(list(string), [])
    vm_mirrors = optional(object({
      package = optional(object({
        apt     = optional(string, "")
        pacman  = optional(string, "")
        suse    = optional(string, "")
        rhel    = optional(string, "")
        freebsd = optional(string, "")
      }), {})
      docker_registry = optional(list(string), [])
      github          = optional(string, "")
    }), {})
    users = optional(object({
      admin = optional(object({
        username = optional(string, "")
        password = optional(string, "")
        ssh = optional(object({
          public_key = optional(string, "")
        }), {})
        # Shared data identity (Linux cloud-init + FreeBSD; ignored on Windows).
        uid    = optional(number, 5000)
        gid    = optional(number, 5000)
        groups = optional(list(string))
        shell  = optional(string)
      }), {})
      root = optional(object({
        password = optional(string, "")
        ssh = optional(object({
          public_key = optional(string, "")
        }), {})
      }), {})
    }), {})
    sshd = optional(object({
      PermitRootLogin              = optional(string, "prohibit-password")
      PasswordAuthentication       = optional(string, "no")
      KbdInteractiveAuthentication = optional(string, "no")
    }), {})
    # Raw PVE cloud-init fields `nameserver` (space-separated servers) and
    # `searchdomain`. Empty nameserver => none configured.
    nameserver   = optional(string, "")
    searchdomain = optional(string, "internal")
    # Raw PVE display/serial keys: `vga` (std | qxl) and `serial0`
    # ("socket" enables xterm.js; "" disables). Unset serial0 => family
    # default: "socket" except `windows` (client Windows has no usable
    # interactive serial console).
    vga     = optional(string, "std")
    serial0 = optional(string)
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
    condition     = length(trimspace(var.vm_defaults.timezone)) > 0
    error_message = "vm_defaults.timezone must be a non-empty IANA timezone name (e.g. UTC, Asia/Shanghai)."
  }
  validation {
    condition = contains(
      ["yes", "prohibit-password", "no"],
      var.vm_defaults.sshd.PermitRootLogin,
    )
    error_message = "vm_defaults.sshd.PermitRootLogin must be 'yes', 'prohibit-password' or 'no'."
  }
  validation {
    condition     = contains(["yes", "no"], var.vm_defaults.sshd.PasswordAuthentication)
    error_message = "vm_defaults.sshd.PasswordAuthentication must be 'yes' or 'no'."
  }
  validation {
    condition     = contains(["yes", "no"], var.vm_defaults.sshd.KbdInteractiveAuthentication)
    error_message = "vm_defaults.sshd.KbdInteractiveAuthentication must be 'yes' or 'no'."
  }
  validation {
    condition     = var.vm_defaults.users.admin.username == "" || can(regex("^[a-z_][a-z0-9_-]*$", var.vm_defaults.users.admin.username))
    error_message = "vm_defaults.users.admin.username must be empty (no admin user) or a valid Unix login name (lowercase letters/digits/_/- starting with a letter or _)."
  }
  validation {
    condition     = var.vm_defaults.users.admin.uid >= 0 && var.vm_defaults.users.admin.uid <= 65535
    error_message = "vm_defaults.users.admin.uid must be an integer in 0..65535."
  }
  validation {
    condition     = var.vm_defaults.users.admin.gid >= 0 && var.vm_defaults.users.admin.gid <= 65535
    error_message = "vm_defaults.users.admin.gid must be an integer in 0..65535."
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
  validation {
    condition     = contains(["std", "qxl"], var.vm_defaults.vga)
    error_message = "vm_defaults.vga must be 'std' or 'qxl' (raw PVE vga type)."
  }
  validation {
    condition     = var.vm_defaults.serial0 == null || contains(["", "socket"], coalesce(var.vm_defaults.serial0, ""))
    error_message = "vm_defaults.serial0 must be \"\" (disabled) or \"socket\" (xterm.js)."
  }
}

# Fleet-wide PBS backup default. When `enable = true` every VM without its
# own `vms.<name>.backup` block gets a `proxmox_backup_job`; a per-VM `backup`
# block overrides it and omitting `backup` keeps backups off while `enable`
# stays false (the default). `prune-backups` holds the raw PVE retention keys
# (`keep-daily`, `keep-weekly`, `keep-monthly`).
variable "vm_backup_defaults" {
  description = "[OPTIONAL] Fleet-wide PBS backup default. enable=true auto-adds every VM without an explicit per-VM `backup` block to a backup job."
  type = object({
    enable   = optional(bool, false)
    storage  = optional(string, "pbs-local")
    schedule = optional(string, "02:00")
    mode     = optional(string, "snapshot")
    compress = optional(string, "zstd")
    prune-backups = optional(object({
      keep-daily   = optional(number, 7)
      keep-weekly  = optional(number, 4)
      keep-monthly = optional(number, 3)
    }), {})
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
  description = "[REQUIRED] VM fleet definition. Each VM uses raw PVE keys (`vmid`, `node`, `scsi0`, `net0`, `ipconfig0`, ...) and references a base image via vms.<name>.image (key into `vm_images`). Leave ipconfig0.gw empty for DHCP."
  type = map(object({
    vmid = number
    # PVE node the VM is placed on (raw PVE `node`). REQUIRED: a key of `nodes`.
    node = string
    # Static IPv4 with prefix + gateway (raw PVE `ipconfig0` properties `ip` and
    # `gw`), e.g. { ip = "10.10.10.21/24", gw = "10.10.10.1" }; use ip = "dhcp"
    # or omit both for DHCP.
    ipconfig0 = optional(object({
      ip = optional(string, "")
      gw = optional(string, "")
    }), {})
    cores  = optional(number, 2)
    memory = optional(number, 2048)
    # Balloon minimum in MiB (raw PVE `balloon`; omitted = no balloon device).
    # Set it below `memory` to let pvestatd reclaim guest memory under pressure.
    balloon = optional(number)
    # Boot disk raw PVE `scsi0` properties: `<storage>:<size>` plus `discard=on`,
    # `iothread=1`, `ssd=1`. Empty storage => use nodes.<node>.storage.
    scsi0 = optional(object({
      storage  = optional(string, "")
      size     = optional(number, 20)
      discard  = optional(string, "on")
      iothread = optional(bool, false)
      ssd      = optional(bool, false)
    }), {})
    # PVE SCSI controller model. `virtio-scsi-single` is required if
    # scsi0.iothread = true. Default matches the provider's own default.
    scsihw = optional(string, "virtio-scsi-pci")
    # Primary NIC (`net0`) and optional extra NICs (`net1`..`net3`) in raw PVE
    # netN property terms: `model` (virtio/e1000/e1000e/rtl8139/vmxnet3),
    # `bridge`, VLAN `tag` and optional `mac`. Model defaults to virtio.
    net0 = optional(object({
      model  = optional(string, "virtio")
      bridge = optional(string, "vmbr0")
      tag    = optional(number)
      mac    = optional(string)
    }), {})
    net1 = optional(object({
      model  = optional(string, "virtio")
      bridge = optional(string, "vmbr0")
      tag    = optional(number)
      mac    = optional(string)
    }))
    net2 = optional(object({
      model  = optional(string, "virtio")
      bridge = optional(string, "vmbr0")
      tag    = optional(number)
      mac    = optional(string)
    }))
    net3 = optional(object({
      model  = optional(string, "virtio")
      bridge = optional(string, "vmbr0")
      tag    = optional(number)
      mac    = optional(string)
    }))
    # PVE guest tags (OPTIONAL). Validated structurally: PVE charset (lowercase
    # letters/digits plus '_', '-', '+', '.'; must not start with '-') and no
    # duplicates. See docs/terraform-vms.md -> Tags.
    tags   = optional(list(string), [])
    onboot = optional(bool, false)
    # Initial power state at creation: "true" | "false" | "ignored" (default).
    # The power state is NOT reconciled afterwards: Terraform ignores it on every
    # later apply, so a manually started/stopped VM is left alone. Use `onboot`
    # for host-boot behaviour. See docs/terraform-vms.md -> Power state.
    started = optional(string, "ignored")
    # Raw PVE `startup` property string, currently `order=<n>` (default order=0).
    startup = optional(string, "order=0")
    # Raw PVE `agent` enabled flag (default true). false only for guests whose
    # image cannot run an agent, so plans/applies don't block on the agent
    # timeout (all catalog families install one, including FreeBSD).
    agent = optional(bool, true)
    # Per-VM raw display/serial overrides (unset fields fall back to vm_defaults).
    vga     = optional(string)
    serial0 = optional(string)
    # QEMU machine type (raw PVE `machine`). "q35" (default) or "pc".
    machine = optional(string, "q35")
    # CPU model presented to the guest (raw PVE `cpu`). "host" = passthrough.
    cpu = optional(string, "host")
    # Firmware: "seabios" (legacy BIOS, default) or "ovmf" (UEFI).
    bios = optional(string, "seabios")
    # TPM 2.0 state device (raw PVE `tpmstate0`; requires Windows 11). Omit to
    # disable. `storage` defaults to the VM's disk storage; `version` defaults
    # to "v2.0". Changing it forces a replacement.
    tpmstate0 = optional(object({
      storage = optional(string, "")
      version = optional(string, "v2.0")
    }))
    # OVMF Secure Boot (pre-enrolled keys). Requires bios = "ovmf". OFF by
    # default (project convenience over the raw efidisk0 pre-enrolled-keys).
    secure_boot = optional(bool)
    # Optional PCI(e) passthrough devices, one object per hostpciN. Prefer
    # `mapping` (a PVE resource mapping name created by the pve role).
    hostpci = optional(list(object({
      device  = string
      mapping = optional(string, "")
      id      = optional(string, "")
      pcie    = optional(bool, true)
      xvga    = optional(bool, false)
      rombar  = optional(bool, true)
    })), [])
    # Ergonomic passthrough by PVE resource-mapping NAME
    # (Ansible-generated `passthrough.auto.tfvars.json` -> var.pci_mappings /
    # var.usb_mappings), resolved to raw hostpciN/usbN devices.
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
    nixos = optional(object({
      packages = optional(list(string), [])
    }))
    # Raw PVE `ostype` override (default: from the selected image catalog entry).
    ostype = optional(string)
    # Optional package list override for first-boot bootstrap.
    packages = optional(list(string))
    # Optional extra first-boot commands appended to the base template's runcmd
    # inside the SAME cloud-config document.
    extra_runcmd = optional(list(string), [])
    # Per-VM guest-wide overrides (unset => vm_defaults.*).
    timezone    = optional(string)
    ntp_servers = optional(list(string))
    vm_mirrors = optional(object({
      package = optional(object({
        apt     = optional(string)
        pacman  = optional(string)
        suse    = optional(string)
        rhel    = optional(string)
        freebsd = optional(string)
      }))
      docker_registry = optional(list(string))
      github          = optional(string)
    }))
    # Per-VM guest identity overrides (unset => vm_defaults.users default;
    # partial nested entries override only the named leaves).
    users = optional(object({
      admin = optional(object({
        username = optional(string)
        password = optional(string)
        ssh = optional(object({
          public_key = optional(string)
        }))
        uid    = optional(number)
        gid    = optional(number)
        groups = optional(list(string))
        shell  = optional(string)
      }))
      root = optional(object({
        password = optional(string)
        ssh = optional(object({
          public_key = optional(string)
        }))
      }))
    }))
    # Per-VM sshd policy overrides (unset => vm_defaults.sshd default).
    sshd = optional(object({
      PermitRootLogin              = optional(string)
      PasswordAuthentication       = optional(string)
      KbdInteractiveAuthentication = optional(string)
    }))
    # Per-VM node_exporter toggle (unset => vm_defaults.node_exporter => true).
    node_exporter = optional(bool)
    # Per-VM upgrade policy / blacklist / time (unset => vm_defaults.*).
    upgrade_policy    = optional(string)
    upgrade_blacklist = optional(list(string))
    upgrade_time      = optional(string)
    # Per-VM guest swap size in GiB (unset => vm_defaults.swap_size_gb => 0).
    swap_size_gb = optional(number)
    # Per-VM raw PVE nameserver/searchdomain overrides (unset => vm_defaults.*).
    nameserver   = optional(string)
    searchdomain = optional(string)
    # Per-VM PBS backup. `prune-backups` uses raw PVE retention keys.
    backup = optional(object({
      storage  = string
      schedule = optional(string, "02:00")
      mode     = optional(string, "snapshot")
      compress = optional(string, "zstd")
      prune-backups = optional(object({
        keep-daily   = optional(number, 7)
        keep-weekly  = optional(number, 4)
        keep-monthly = optional(number, 3)
      }), {})
    }), null)
  }))
  validation {
    condition = alltrue([
      for name, vm in var.vms : length(trimspace(vm.node)) > 0
    ])
    error_message = "Every VM must set vms.<name>.node explicitly (the PVE node it runs on)."
  }
  validation {
    condition = alltrue([
      for name, vm in var.vms : contains(keys(var.nodes), vm.node)
    ])
    error_message = "vms.<name>.node must be a key of `nodes` (the pve role generates `nodes` from the PVE inventory)."
  }
  validation {
    condition = alltrue([
      for name, vm in var.vms :
      length(trimspace(vm.scsi0.storage != "" ? vm.scsi0.storage : try(var.nodes[vm.node].storage, ""))) > 0
    ])
    error_message = "VM disk storage is required: set vms.<name>.scsi0.storage or a non-empty nodes.<node>.storage. No default is applied."
  }
  validation {
    condition = alltrue([
      for name, vm in var.vms :
      contains(["on", "off"], vm.scsi0.discard)
    ])
    error_message = "vms.<name>.scsi0.discard must be 'on' or 'off' (raw PVE discard property)."
  }
  validation {
    condition = alltrue([
      for name, vm in var.vms : vm.scsi0.size > 0
    ])
    error_message = "vms.<name>.scsi0.size must be > 0 (GiB)."
  }
  validation {
    condition = alltrue([
      for name, vm in var.vms : (vm.image != null) != (vm.nixos != null)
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
        ["yes", "prohibit-password", "no"],
        try(vm.sshd.PermitRootLogin, null) != null ? vm.sshd.PermitRootLogin : var.vm_defaults.sshd.PermitRootLogin,
      )
    ])
    error_message = "vms.<name>.sshd.PermitRootLogin must be 'yes', 'prohibit-password' or 'no'."
  }
  validation {
    condition = alltrue([
      for name, vm in var.vms :
      try(vm.sshd.PasswordAuthentication, null) == null ||
      contains(["yes", "no"], vm.sshd.PasswordAuthentication)
    ])
    error_message = "vms.<name>.sshd.PasswordAuthentication must be 'yes' or 'no'."
  }
  validation {
    condition = alltrue([
      for name, vm in var.vms :
      try(vm.users.admin.uid, null) == null || (vm.users.admin.uid >= 0 && vm.users.admin.uid <= 65535)
    ])
    error_message = "vms.<name>.users.admin.uid must be an integer in 0..65535."
  }
  validation {
    condition = alltrue([
      for name, vm in var.vms :
      try(vm.users.admin.gid, null) == null || (vm.users.admin.gid >= 0 && vm.users.admin.gid <= 65535)
    ])
    error_message = "vms.<name>.users.admin.gid must be an integer in 0..65535."
  }
  validation {
    condition = alltrue([
      for name, vm in var.vms :
      vm.timezone == null || length(trimspace(vm.timezone)) > 0
    ])
    error_message = "vms.<name>.timezone must be a non-empty IANA timezone name."
  }
  validation {
    condition = alltrue([
      for name, vm in var.vms :
      try(vm.sshd.KbdInteractiveAuthentication, null) == null ||
      contains(["yes", "no"], vm.sshd.KbdInteractiveAuthentication)
    ])
    error_message = "vms.<name>.sshd.KbdInteractiveAuthentication must be 'yes' or 'no'."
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
    condition = alltrue([
      for name, vm in var.vms :
      (trimspace(vm.ipconfig0.ip) == "" && trimspace(vm.ipconfig0.gw) == "") ||
      (trimspace(vm.ipconfig0.ip) == "dhcp" && trimspace(vm.ipconfig0.gw) == "") ||
      (trimspace(vm.ipconfig0.ip) != "" && trimspace(vm.ipconfig0.ip) != "dhcp" && trimspace(vm.ipconfig0.gw) != "")
    ])
    error_message = "vms.<name>.ipconfig0: set BOTH ip and gw (static IP) or NEITHER (DHCP, or ip = \"dhcp\" with empty gw) — defining only one is not allowed."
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
  validation {
    condition = alltrue([
      for name, vm in var.vms :
      can(regex("^order=[0-9]+$", vm.startup))
    ])
    error_message = "vms.<name>.startup must be a raw PVE startup property string of the form order=<n>, e.g. order=10."
  }
  validation {
    condition = alltrue([
      for name, vm in var.vms :
      vm.vga == null || contains(["std", "qxl"], vm.vga)
    ])
    error_message = "vms.<name>.vga must be 'std' or 'qxl' (raw PVE vga type)."
  }
  validation {
    condition = alltrue([
      for name, vm in var.vms :
      vm.serial0 == null || contains(["", "socket"], coalesce(vm.serial0, ""))
    ])
    error_message = "vms.<name>.serial0 must be \"\" (disabled) or \"socket\" (xterm.js)."
  }
  validation {
    condition = alltrue(flatten([
      for name, vm in var.vms : [
        for idx, nic in [vm.net0, vm.net1, vm.net2, vm.net3] : nic == null || (
          contains(["virtio", "e1000", "e1000e", "rtl8139", "vmxnet3"], nic.model) &&
          (nic.tag == null || (nic.tag >= 1 && nic.tag <= 4094))
        )
      ]
    ]))
    error_message = "vms.<name>.netN model must be virtio|e1000|e1000e|rtl8139|vmxnet3 and optional tag must be 1..4094 (raw PVE netN properties)."
  }
  validation {
    condition = alltrue([
      for name, vm in var.vms :
      !vm.scsi0.iothread || vm.scsihw == "virtio-scsi-single"
    ])
    error_message = "vms.<name>.scsi0.iothread = true requires vms.<name>.scsihw = \"virtio-scsi-single\"."
  }
}
