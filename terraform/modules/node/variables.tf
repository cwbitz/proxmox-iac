# Child module: everything Terraform owns on ONE PVE node (VMs + cloud-init
# snippets + template precheck + per-VM backup jobs + PVE RBAC). The root
# instantiates it once per node and passes the node's provider configuration.

# --- Provider ----------------------------------------------------------------

terraform {
  required_providers {
    proxmox = {
      source = "bpg/proxmox"
    }
  }
}

# --- Node topology (from the generated `nodes` map) ---------------------------

variable "node_hostname" {
  description = "PVE node name this module manages (the actual hostname)."
  type        = string
}

variable "node" {
  description = "This node's topology: SSH host (precheck), VM-disk storage, and the templates built on it."
  type = object({
    host       = string
    storage_id = string
    templates = map(object({
      vm_id      = number
      storage_id = string
      retries    = optional(number, 3)
    }))
  })
}

variable "vms" {
  description = "The subset of the fleet that runs on this node."
  type = map(object({
    vm_id           = number
    node_name       = string
    ip_cidr         = optional(string, "")
    gateway         = optional(string, "")
    cores           = optional(number, 2)
    memory_mb       = optional(number, 2048)
    disk_storage_id = optional(string, "")
    disk_size_gb    = optional(number, 20)
    bridge          = optional(string, "vmbr0")
    vlan_id         = optional(number)
    tags            = optional(list(string), [])
    on_boot         = optional(bool, false)
    startup_order   = optional(number, 0)
    agent_enabled   = optional(bool, true)
    console = optional(object({
      xtermjs = optional(bool)
      spice   = optional(bool)
    }))
    bios = optional(string, "seabios")
    hostpci = optional(list(object({
      device  = string
      mapping = optional(string, "")
      id      = optional(string, "")
      pcie    = optional(bool, true)
      xvga    = optional(bool, false)
      rombar  = optional(bool, true)
    })), [])
    template               = string
    admin_user             = optional(string)
    admin_pass             = optional(string)
    admin_groups           = optional(list(string))
    shell                  = optional(string)
    ssh_pubkey_file        = optional(string)
    root_pass              = optional(string)
    root_ssh_pubkey_file   = optional(string)
    permit_root_login      = optional(string)
    sshd_hardening_enabled = optional(bool)
    dns = optional(object({
      domain  = optional(string)
      servers = optional(list(string))
    }))
    backup = optional(object({
      storage      = string
      schedule     = optional(string, "0 2 * * *")
      keep_daily   = optional(number, 7)
      keep_weekly  = optional(number, 4)
      keep_monthly = optional(number, 3)
    }), null)
  }))
}

# --- PVE-side knobs -----------------------------------------------------------

variable "snippet_storage_id" {
  description = "PVE storage for cloud-init snippets."
  type        = string
}

variable "ssh_user" {
  description = "SSH user for the template precheck (the dedicated 'terraform' user)."
  type        = string
}

# --- Shared VM admin identity (per-VM overrides live in `vms`) ----------------
# These are the credentials of the user created INSIDE each VM by cloud-init.
# They are a Terraform-only concern and are UNRELATED to the PVE host's
# `host_admin_user` (which Ansible owns, along with all PVE RBAC).

variable "admin_user" {
  description = "Shared cloud-init admin username (per-VM override: vms.<name>.admin_user). Empty => no admin user in the VM."
  type        = string
  sensitive   = true
}

variable "admin_pass" {
  description = "Shared cloud-init admin password (per-VM override: vms.<name>.admin_pass). Empty => no admin password."
  type        = string
  sensitive   = true
}

variable "root_pass" {
  description = "Shared cloud-init root password (per-VM override: vms.<name>.root_pass). Empty => no root password. Root SSH password login stays disabled by the sshd hardening."
  type        = string
  sensitive   = true
  default     = ""
}

# Fleet-wide defaults merged into each VM when the per-VM field is unset.
variable "vm_defaults" {
  type = object({
    admin_groups           = optional(list(string), ["sudo"])
    shell                  = optional(string, "/bin/bash")
    ssh_pubkey_file        = optional(string)
    root_ssh_pubkey_file   = optional(string)
    permit_root_login      = optional(string, "prohibit-password")
    sshd_hardening_enabled = optional(bool, false)
    dns = optional(object({
      domain  = optional(string)
      servers = optional(list(string))
    }))
    console = optional(object({
      xtermjs = optional(bool, true)
      spice   = optional(bool, false)
    }), {})
  })
  validation {
    condition = contains(
      ["prohibit-password", "no"],
      var.vm_defaults.permit_root_login,
    )
    error_message = "vm_defaults.permit_root_login must be 'prohibit-password' or 'no'."
  }
}
