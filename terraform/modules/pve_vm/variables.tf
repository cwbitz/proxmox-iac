variable "vm_name" {
  description = "VM display name (PVE name == cloud-init hostname)"
  type        = string
}

variable "vm_id" {
  description = "Unique Proxmox VM ID (IPAM-allocated, see docs/ipam.md)"
  type        = number
}

variable "node_name" {
  description = "PVE node the VM is scheduled on"
  type        = string
}

variable "clone" {
  description = "Cloud-Init template to clone from (built by the pve role templates slice)"
  type = object({
    datastore_id = string
    vm_id        = number
    retries      = optional(number, 3)
  })
}

variable "cpu" {
  description = "vCPU topology"
  type = object({
    cores   = number
    sockets = optional(number, 1)
    type    = optional(string, "host")
  })
  default = { cores = 2 }
}

variable "memory_mb" {
  description = "RAM in MiB (ballooning disabled, fixed allocation)"
  type        = number
  default     = 2048
}

variable "disk" {
  description = "Root disk. size_gb > template size triggers live resize at clone time"
  type = object({
    datastore_id = string
    size_gb      = number
    discard      = optional(string, "on")
    iothread     = optional(bool, false)
  })
}

variable "network" {
  description = "Primary NIC (virtio)"
  type = object({
    bridge  = string
    vlan_id = optional(number)
    model   = optional(string, "virtio")
  })
}

variable "ip_config" {
  description = "Static IPv4 injected via Cloud-Init (IPAM is the single source of truth)"
  type = object({
    ipv4_address = string
    ipv4_gateway = string
  })
}

variable "dns" {
  description = "DNS settings injected via Cloud-Init"
  type = object({
    domain  = optional(string, "lan")
    servers = optional(list(string), [])
  })
  default = {}
}

# --- Per-VM admin user (explicit override > common_* shared defaults) --------

variable "common_admin_user" {
  description = "Shared default cloud-init admin username for all VMs"
  type        = string
}

variable "common_admin_pass" {
  description = "Shared default cloud-init admin password (REQUIRED for password sudo; no default)"
  type        = string
  sensitive   = true
}

variable "common_admin_groups" {
  description = "Shared default supplementary groups for the admin user (e.g. sudo)"
  type        = list(string)
  default     = ["sudo"]
}

variable "admin_user" {
  description = "Per-VM override: admin username"
  type        = string
  default     = ""
}

variable "admin_pass" {
  description = "Per-VM override: admin password"
  type        = string
  sensitive   = true
  default     = ""
}

variable "admin_groups" {
  description = "Per-VM override: supplementary groups"
  type        = list(string)
  default     = []
}

variable "ssh_pubkey_file" {
  description = "Per-VM override: SSH public key FILE path on the control node"
  type        = string
  default     = ""
}

variable "common_ssh_pubkey_file" {
  description = "Shared default SSH public key FILE path on the control node (optional)"
  type        = string
  default     = ""
}

variable "sshd_harden_enable" {
  description = "Per-VM override: harden sshd (only effective when a public key is set)"
  type        = bool
  default     = false
}

variable "common_sshd_harden_enable" {
  description = "Shared default: harden sshd on VMs (only effective when a public key is set)"
  type        = bool
  default     = false
}

variable "snippet_datastore_id" {
  description = "PVE datastore that stores cloud-init snippets (must enable 'Snippets' content)"
  type        = string
}

variable "tags" {
  description = "Proxmox tags, e.g. [\"infra\"]"
  type        = list(string)
  default     = []
}

variable "on_boot" {
  description = "Autostart VM with node"
  type        = bool
  default     = true
}

variable "startup_order" {
  description = "Start order (0 = no ordering), e.g. router=1, DNS=2"
  type        = number
  default     = 0
}