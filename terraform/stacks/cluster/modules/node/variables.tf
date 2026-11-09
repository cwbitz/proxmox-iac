# Child module: everything Terraform owns on ONE PVE node (VMs + cloud-init
# snippets + template precheck + per-VM backup jobs + PVE RBAC). The root
# instantiates it once per node and passes the node's provider configuration.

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
  description = "This node's topology: SSH host (image preparation) and VM-disk storage."
  type = object({
    host       = string
    storage_id = string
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

variable "image_storage_id" {
  description = "PVE storage for cached downloads and preprocessed/prebuilt disks (Import + Iso content)."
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
    vm_id              = number
    node_name          = string
    ip_cidr            = optional(string, "")
    gateway            = optional(string, "")
    cores              = optional(number, 2)
    memory_mb          = optional(number, 2048)
    memory_floating_mb = optional(number)
    disk_storage_id    = optional(string, "")
    disk_size_gb       = optional(number, 20)
    scsihw             = optional(string, "virtio-scsi-pci")
    disk_discard       = optional(bool, true)
    disk_iothread      = optional(bool, false)
    disk_ssd           = optional(bool, false)
    bridge             = optional(string, "vmbr0")
    vlan_id            = optional(number)
    nic_model          = optional(string, "virtio")
    # PVE guest tags (OPTIONAL). Always validated structurally: PVE charset and
    # no duplicates. The optional `vm_tag_prefixes` knob adds a vocabulary
    # discipline (e.g. exactly one `role-*` + one `env-*`). See
    # docs/terraform-vms.md -> Tags.
    tags    = optional(list(string), [])
    on_boot = optional(bool, false)
    # Initial power state at creation: "true" | "false" | "ignored" (default).
    # Terraform never reconciles the power state after creation (manual start /
    # stop is preserved). Use `on_boot` for host-boot behaviour.
    started       = optional(string, "ignored")
    startup_order = optional(number, 0)
    agent_enabled = optional(bool, true)
    console = optional(object({
      xtermjs = optional(bool)
      spice   = optional(bool)
    }))
    machine_type = optional(string, "q35")
    cpu_type     = optional(string, "host")
    bios         = optional(string, "seabios")
    tpm          = optional(bool, false)
    # OVMF Secure Boot (pre-enrolled keys); OFF unless explicitly enabled.
    secure_boot = optional(bool)
    hostpci = optional(list(object({
      device  = string
      mapping = optional(string, "")
      id      = optional(string, "")
      pcie    = optional(bool, true)
      xvga    = optional(bool, false)
      rombar  = optional(bool, true)
    })), [])
    # Ergonomic passthrough by MAPPING NAME (from `passthrough.auto.tfvars.json`
    # -> var.pci_mappings / var.usb_mappings). Each entry resolves to a
    # `hostpciN` (kind = "pci") or `usb` (kind = "usb") device. The name must
    # exist in the corresponding mapping table AND belong to this VM's node
    # (validated below). `kind` defaults to "pci". `index` order = hostpci slot.
    passthrough = optional(list(object({
      name   = string
      kind   = optional(string, "pci")
      pcie   = optional(bool, true)
      xvga   = optional(bool, false)
      rombar = optional(bool, true)
      usb3   = optional(bool, false)
    })), [])
    # Set EXACTLY ONE of `image` (a `vm_images` catalog key) or `nixos`.
    image = optional(string)
    # First-class per-VM NixOS: selects a DEDICATED image built from the flake
    # (file `<name>.qcow2`, iso/none) by the generated bridge, with the base
    # tools + these extra nixpkgs packages.
    nixos = optional(object({
      packages = optional(list(string), [])
      docker   = optional(bool, true)
    }))
    packages = optional(list(string))
    # Ad-hoc first-boot commands appended to the base runcmd (single document).
    # Idempotent runtime configuration belongs in the guest layer (`make vms`).
    extra_runcmd           = optional(list(string), [])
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
    # Per-VM node-exporter toggle (unset => vm_defaults.node_exporter => true).
    node_exporter = optional(bool)
    # Per-VM upgrade policy / blacklist / time (unset => vm_defaults.*).
    upgrade_policy    = optional(string)
    upgrade_blacklist = optional(list(string))
    upgrade_time      = optional(string)
    # Per-VM guest swap size in GiB (unset => vm_defaults.swap_size_gb => 0).
    # Backed by a /swapfile created at first boot; unsupported for os = "none"
    # / "windows" (validated). 0 => no swap.
    swap_size_gb = optional(number)
    dns = optional(object({
      domain  = optional(string)
      servers = optional(list(string))
    }))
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
      for name, vm in var.vms :
      contains(["true", "false", "ignored"], vm.started)
    ])
    error_message = "vms.<name>.started must be \"true\", \"false\" or \"ignored\" (Terraform never reconciles the power state after creation; use on_boot for host-boot behaviour)."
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
    # Swap is backed by a guest /swapfile; os = "none" / "windows" have no
    # cloud-init family template, so swap must stay 0 for them.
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
    # Static networking needs BOTH ip_cidr and gateway; DHCP needs neither.
    condition = alltrue([
      for name, vm in var.vms :
      (try(trimspace(vm.ip_cidr), "") == "") == (try(trimspace(vm.gateway), "") == "")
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

# Optional tag discipline (fleet-wide). Non-empty => EVERY guest tag must start
# with one of these dimension prefixes and each prefix may appear at most ONCE
# per guest (["role-", "env-"] therefore means "one role-* and one env-*").
# Empty (default) => only the structural rules apply (PVE charset, no
# duplicates), so an operator-invented tag is never rejected. Enforced as a
# resource precondition, because a variable validation cannot read another
# variable.
variable "vm_tag_prefixes" {
  description = "Optional guest-tag dimension prefixes (e.g. [\"role-\", \"env-\"]); empty = structure-only validation."
  type        = list(string)
  default     = []
  validation {
    condition     = alltrue([for p in var.vm_tag_prefixes : can(regex("^[a-z0-9_][a-z0-9_+.-]*-$", p))])
    error_message = "vm_tag_prefixes entries must be lowercase PVE tag prefixes ending in '-', e.g. \"role-\"."
  }
}

# Fleet-wide PBS backup default (mirrors the root variable).
variable "vm_backup_defaults" {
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
}

# --- PVE-side knobs -----------------------------------------------------------

variable "snippet_storage_id" {
  description = "PVE storage for cloud-init snippets."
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

variable "mirror_sites" {
  description = "Named mirror sites (name => base URL); `vm_mirrors.package` values are keys into this map."
  type        = map(string)
}

variable "vm_mirrors" {
  description = "Guest mirror/proxy settings: package (per manager -> mirror_sites key), docker_registry (list), github (proxy ROOT)."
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
# These are the credentials of the user created INSIDE each VM by cloud-init.
# They are a Terraform-only concern and are UNRELATED to the PVE host's
# `host_ssh_identities.admin.user` (which Ansible owns, along with all PVE RBAC).

variable "admin_user" {
  description = "Shared cloud-init admin username (per-VM override: vms.<name>.admin_user). Empty => no admin user in the VM."
  type        = string
  sensitive   = true
}

variable "admin_password" {
  description = "Shared cloud-init admin password (per-VM override: vms.<name>.admin_password). Empty => no admin password."
  type        = string
  sensitive   = true
}

variable "admin_uid" {
  description = "Fixed UID for the in-VM admin user (shared data identity; matches the PVE host admin UID). Per-VM override: vms.<name>.admin_uid."
  type        = number
  default     = 5000
}

variable "admin_gid" {
  description = "Fixed primary GID for the in-VM admin user (matches admin_uid). Per-VM override: vms.<name>.admin_gid."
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
    # Unset => the per-OS family default is used (sudo/wheel, /bin/bash or /bin/sh).
    admin_groups           = optional(list(string))
    shell                  = optional(string)
    admin_ssh_pubkey_file  = optional(string)
    iac_ssh_pubkey_file    = optional(string)
    root_ssh_pubkey_file   = optional(string)
    permit_root_login      = optional(string, "prohibit-password")
    sshd_hardening_enabled = optional(bool, false)
    dns = optional(object({
      domain  = optional(string)
      servers = optional(list(string))
    }))
    console = optional(object({
      # Unset => the OS-family default (true, except windows => false).
      xtermjs = optional(bool)
      spice   = optional(bool, false)
    }), {})
    # Install + enable prometheus-node-exporter in every cloud-init VM (default
    # ON); false omits the cloud-init block. Per-VM override: vms.<name>.node_exporter.
    node_exporter = optional(bool, true)
    # Guest OS upgrade policy: off | notify | upgrade | upgrade-reboot (see root
    # variables.tf). Per-VM override: vms.<name>.upgrade_policy.
    upgrade_policy = optional(string, "off")
    upgrade_blacklist = optional(list(string), [
      "^docker\\.io$", "^docker-ce", "^docker-ce-cli", "^containerd", "^runc$",
      "^linux-image", "^linux-headers", "^linux-modules", "^nvidia",
    ])
    # Preferred upgrade / reboot window (HH:MM). Per-VM override: vms.<name>.upgrade_time.
    upgrade_time = optional(string, "03:00")
    # Guest swap size in GiB, backed by a /swapfile. 0 => no swap. Per-VM
    # override: vms.<name>.swap_size_gb.
    swap_size_gb = optional(number, 0)
  })
  validation {
    condition = contains(
      ["prohibit-password", "no"],
      var.vm_defaults.permit_root_login,
    )
    error_message = "vm_defaults.permit_root_login must be 'prohibit-password' or 'no'."
  }
}
