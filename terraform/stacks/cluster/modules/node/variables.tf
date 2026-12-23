# Child module: everything Terraform owns on ONE PVE node (VMs + cloud-init
# snippets + template precheck + per-VM backup jobs + PVE RBAC). The root
# instantiates it once per node and passes the node's provider configuration.
#
# PVE-backed inputs mirror the raw PVE API/config field names; internal locals
# translate them to the provider's resource schema.

# --- Provider ----------------------------------------------------------------

terraform {
  required_version = ">= 1.9.0" # cross-variable input validation
  required_providers {
    proxmox = {
      source = "bpg/proxmox"
    }
    external = {
      source = "hashicorp/external"
    }
  }
}

# --- Node topology (from the generated `nodes` map) ---------------------------

variable "node_hostname" {
  description = "PVE node name this module manages (the actual hostname)."
  type        = string
}

variable "node" {
  description = "This node's topology: SSH host (image preparation) and VM-disk storage (raw PVE `storage` id)."
  type = object({
    host    = string
    storage = string
  })
}

variable "pci_mappings" {
  description = "PVE PCI resource mappings (name -> device info) from the generated passthrough bridge. VMs reference them by name via `passthrough`."
  type = map(object({
    node         = string
    path         = string
    device       = string
    subsystem_id = optional(string, "")
    iommu_group  = optional(string, "")
  }))
  default = {}
}

variable "usb_mappings" {
  description = "PVE USB resource mappings (name -> device info) from the generated passthrough bridge. VMs reference them by name via `passthrough` (kind = \"usb\")."
  type = map(object({
    node         = string
    path         = string
    device       = string
    subsystem_id = optional(string, "")
    iommu_group  = optional(string, "")
  }))
  default = {}
}

variable "images" {
  description = "The VM image catalog (root `vm_images`)."
  type = map(object({
    os      = string
    method  = string
    prepare = optional(string, "none")
    url     = optional(string)
    # Path under `vm_image_mirror_root` used when `url` is not set.
    mirror_path        = optional(string)
    file_name          = string
    archive_name       = optional(string)
    ostype             = optional(string, "l26")
    checksum           = optional(string)
    checksum_algorithm = optional(string, "sha256")
  }))
}

variable "image_storage" {
  description = "PVE storage id for cached downloads and preprocessed/prebuilt disks (Import + Iso content)."
  type        = string
}

variable "vm_image_mirror_root" {
  description = "Base-image download mirror ROOT; catalog entries use `<root><mirror_path>` unless they set an explicit `url`. Empty => entries must set `url`."
  type        = string
  default     = ""
}

variable "vms" {
  description = "The subset of the fleet that runs on this node."
  type = map(object({
    vmid = number
    node = string
    ipconfig0 = optional(object({
      ip = optional(string, "")
      gw = optional(string, "")
    }), {})
    cores   = optional(number, 2)
    memory  = optional(number, 2048)
    balloon = optional(number)
    scsi0 = optional(object({
      storage  = optional(string, "")
      size     = optional(number, 20)
      discard  = optional(string, "on")
      iothread = optional(bool, false)
      ssd      = optional(bool, false)
    }), {})
    scsihw = optional(string, "virtio-scsi-pci")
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
    tags    = optional(list(string), [])
    onboot  = optional(bool, false)
    started = optional(string, "ignored")
    startup = optional(string, "order=0")
    agent   = optional(bool, true)
    vga     = optional(string)
    serial0 = optional(string)
    machine = optional(string, "q35")
    cpu     = optional(string, "host")
    bios    = optional(string, "seabios")
    tpmstate0 = optional(object({
      storage = optional(string, "")
      version = optional(string, "v2.0")
    }))
    secure_boot = optional(bool)
    hostpci = optional(list(object({
      device  = string
      mapping = optional(string, "")
      id      = optional(string, "")
      pcie    = optional(bool, true)
      xvga    = optional(bool, false)
      rombar  = optional(bool, true)
    })), [])
    passthrough = optional(list(object({
      name   = string
      kind   = optional(string, "pci")
      pcie   = optional(bool, true)
      xvga   = optional(bool, false)
      rombar = optional(bool, true)
      usb3   = optional(bool, false)
    })), [])
    image = optional(string)
    nixos = optional(object({
      packages = optional(list(string), [])
    }))
    ostype       = optional(string)
    packages     = optional(list(string))
    extra_runcmd = optional(list(string), [])
    timezone     = optional(string)
    ntp_servers  = optional(list(string))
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
    sshd = optional(object({
      PermitRootLogin              = optional(string)
      PasswordAuthentication       = optional(string)
      KbdInteractiveAuthentication = optional(string)
    }))
    node_exporter     = optional(bool)
    upgrade_policy    = optional(string)
    upgrade_blacklist = optional(list(string))
    upgrade_time      = optional(string)
    swap_size_gb      = optional(number)
    nameserver        = optional(string)
    searchdomain      = optional(string)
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
      for name, vm in var.vms :
      contains(["true", "false", "ignored"], vm.started)
    ])
    error_message = "vms.<name>.started must be \"true\", \"false\" or \"ignored\" (Terraform never reconciles the power state after creation; use onboot for host-boot behaviour)."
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
      length(vm.extra_runcmd) == 0 ||
      contains(
        ["debian", "rhel", "suse", "arch", "kali", "nixos"],
        vm.nixos != null ? "nixos" : try(var.images[vm.image].os, ""),
      )
    ])
    error_message = "vms.<name>.extra_runcmd is only supported for cloud-init OS families (debian/rhel/suse/arch/kali/nixos); it cannot be used with `none`, `freebsd` (nuageinit) or `windows` (cloudbase-init)."
  }
  validation {
    condition = alltrue([
      for name, vm in var.vms :
      (vm.upgrade_policy != null ? vm.upgrade_policy : var.vm_defaults.upgrade_policy) == "off" ||
      contains(
        ["debian", "kali", "rhel", "suse", "arch", "freebsd", "nixos"],
        vm.nixos != null ? "nixos" : try(var.images[vm.image].os, ""),
      )
    ])
    error_message = "upgrade_policy is not implemented for os = \"none\" / \"windows\"; set it to \"off\" for those."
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
        vm.nixos != null ? "nixos" : try(var.images[vm.image].os, ""),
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
      try(vm.sshd.KbdInteractiveAuthentication, null) == null ||
      contains(["yes", "no"], vm.sshd.KbdInteractiveAuthentication)
    ])
    error_message = "vms.<name>.sshd.KbdInteractiveAuthentication must be 'yes' or 'no'."
  }
}

# Fleet-wide PBS backup default (mirrors the root variable).
variable "vm_backup_defaults" {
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
}

# --- PVE-side knobs -----------------------------------------------------------

variable "snippet_storage" {
  description = "PVE storage id for cloud-init snippets."
  type        = string
}

# Fleet-wide defaults merged into each VM when the per-VM field is unset.
variable "vm_defaults" {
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
    nameserver     = optional(string, "")
    searchdomain   = optional(string, "internal")
    vga            = optional(string, "std")
    serial0        = optional(string)
    node_exporter  = optional(bool, true)
    upgrade_policy = optional(string, "off")
    upgrade_blacklist = optional(list(string), [
      "^docker\\.io$", "^docker-ce", "^docker-ce-cli", "^containerd", "^runc$",
      "^linux-image", "^linux-headers", "^linux-modules", "^nvidia",
    ])
    upgrade_time = optional(string, "03:00")
    swap_size_gb = optional(number, 0)
  })
  default = {}
  validation {
    condition     = length(trimspace(var.vm_defaults.timezone)) > 0
    error_message = "vm_defaults.timezone must be a non-empty IANA timezone name."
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
    error_message = "vm_defaults.users.admin.username must be empty or a valid Unix login name."
  }
  validation {
    condition     = var.vm_defaults.users.admin.uid >= 0 && var.vm_defaults.users.admin.uid <= 65535
    error_message = "vm_defaults.users.admin.uid must be an integer in 0..65535."
  }
  validation {
    condition     = var.vm_defaults.users.admin.gid >= 0 && var.vm_defaults.users.admin.gid <= 65535
    error_message = "vm_defaults.users.admin.gid must be an integer in 0..65535."
  }
}
