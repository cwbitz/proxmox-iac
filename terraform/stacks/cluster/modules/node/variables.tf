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
    ostype                 = optional(string)
    packages               = optional(list(string))
    extra_runcmd           = optional(list(string), [])
    ciuser                 = optional(string)
    cipassword             = optional(string)
    root_password          = optional(string)
    uid                    = optional(number)
    gid                    = optional(number)
    groups                 = optional(list(string))
    shell                  = optional(string)
    sshkeys                = optional(string)
    iac_sshkeys            = optional(string)
    root_sshkeys           = optional(string)
    PermitRootLogin        = optional(string)
    sshd_hardening_enabled = optional(bool)
    node_exporter          = optional(bool)
    upgrade_policy         = optional(string)
    upgrade_blacklist      = optional(list(string))
    upgrade_time           = optional(string)
    swap_size_gb           = optional(number)
    nameserver             = optional(string)
    searchdomain           = optional(string)
    backup_enabled         = optional(bool)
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
}

# Fleet-wide PBS backup default (mirrors the root variable).
variable "vm_backup_defaults" {
  type = object({
    enabled  = optional(bool, false)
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

variable "timezone" {
  description = "Timezone set inside each VM at first boot."
  type        = string
}

variable "ntp_servers" {
  description = "NTP servers configured inside each VM (systemd-timesyncd)."
  type        = list(string)
}

variable "vm_mirrors" {
  description = "Guest mirror/proxy settings: package (per manager -> base URL), docker_registry (list), github (proxy ROOT)."
  type = object({
    package = object({
      apt     = string
      pacman  = string
      suse    = string
      rhel    = string
      freebsd = string
    })
    docker_registry = list(string)
    github          = string
  })
}

# --- Shared VM admin identity (per-VM overrides live in `vms`) ----------------
# Raw PVE cloud-init `ciuser` / `cipassword`; project-only `uid`/`gid`/root
# password extensions stay separate.

variable "ciuser" {
  description = "Shared cloud-init admin username (raw PVE ciuser; per-VM override: vms.<name>.ciuser). Empty => no admin user in the VM."
  type        = string
  sensitive   = true
}

variable "cipassword" {
  description = "Shared cloud-init admin password (raw PVE cipassword; per-VM override: vms.<name>.cipassword). Empty => no admin password."
  type        = string
  sensitive   = true
}

variable "uid" {
  description = "Fixed UID for the in-VM admin user (shared data identity; matches the PVE host admin UID). Per-VM override: vms.<name>.uid."
  type        = number
  default     = 5000
}

variable "gid" {
  description = "Fixed primary GID for the in-VM admin user (matches uid). Per-VM override: vms.<name>.gid."
  type        = number
  default     = 5000
}

variable "root_password" {
  description = "Shared cloud-init root password (per-VM override: vms.<name>.root_password). Empty => no root password. Root SSH password login stays disabled by the sshd hardening."
  type        = string
  sensitive   = true
  default     = ""
}

# Fleet-wide defaults merged into each VM when the per-VM field is unset.
variable "vm_defaults" {
  type = object({
    groups                 = optional(list(string))
    shell                  = optional(string)
    sshkeys                = optional(string)
    iac_sshkeys            = optional(string)
    root_sshkeys           = optional(string)
    PermitRootLogin        = optional(string, "prohibit-password")
    sshd_hardening_enabled = optional(bool, false)
    nameserver             = optional(string, "")
    searchdomain           = optional(string, "internal")
    vga                    = optional(string, "std")
    serial0                = optional(string)
    node_exporter          = optional(bool, true)
    upgrade_policy         = optional(string, "off")
    upgrade_blacklist = optional(list(string), [
      "^docker\\.io$", "^docker-ce", "^docker-ce-cli", "^containerd", "^runc$",
      "^linux-image", "^linux-headers", "^linux-modules", "^nvidia",
    ])
    upgrade_time = optional(string, "03:00")
    swap_size_gb = optional(number, 0)
  })
  validation {
    condition = contains(
      ["prohibit-password", "no"],
      var.vm_defaults.PermitRootLogin,
    )
    error_message = "vm_defaults.PermitRootLogin must be 'prohibit-password' or 'no'."
  }
}
