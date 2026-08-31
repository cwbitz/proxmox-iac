variable "vm_name" {
  description = "VM display name (also used as Ansible inventory_hostname)"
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
  description = "Cloud-Init template to clone from (Debian 12 genericcloud recommended)"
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

variable "ci_user" {
  description = "Cloud-Init bootstrap user with SSH public key"
  type = object({
    username       = string
    ssh_public_key = string
  })
}

variable "tags" {
  description = "Proxmox tags, e.g. [\"vm_baseline\", \"k8s\"]. Also drive Ansible groups"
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
