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

variable "node_name" {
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
    on_boot         = optional(bool, true)
    startup_order   = optional(number, 0)
    bios            = optional(string, "seabios")
    hostpci = optional(list(object({
      device  = string
      mapping = optional(string, "")
      id      = optional(string, "")
      pcie    = optional(bool, true)
      xvga    = optional(bool, false)
      rombar  = optional(bool, true)
    })), [])
    template               = optional(string, "")
    admin_user             = optional(string, "")
    admin_pass             = optional(string, "")
    admin_groups           = optional(list(string), [])
    ssh_pubkey_file        = optional(string, "")
    sshd_hardening_enabled = optional(bool, false)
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

variable "ssh_username" {
  description = "SSH user for the template precheck (the dedicated 'terraform' user)."
  type        = string
}

# --- Cluster-level RBAC ownership ---------------------------------------------
# Standalone: each node owns its own users/ACLs/token (all modules true).
# Cluster: the objects are cluster-wide, so only ONE module may manage them.

variable "manage_rbac" {
  description = "Whether this module creates the PVE users/ACLs/bootstrap token. Must be true for exactly one module in cluster mode; true for every module in standalone mode."
  type        = bool
}

# --- Shared VM admin user (per-VM overrides live in `vms`) --------------------

variable "common_admin_user" {
  type = string
}

variable "common_admin_pass" {
  type      = string
  sensitive = true
}

variable "common_admin_groups" {
  type = list(string)
}

variable "common_ssh_pubkey_file" {
  type = string
}

variable "common_sshd_hardening_enabled" {
  type = bool
}

variable "dns" {
  type = object({
    domain  = optional(string, "lan")
    servers = optional(list(string), [])
  })
  default = {}
}
