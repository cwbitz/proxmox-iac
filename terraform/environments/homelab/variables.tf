# --- Provider credentials (never commit real values; see terraform.tfvars.example) ---

variable "proxmox_endpoint" {
  description = "PVE API endpoint (falls back to env PROXMOX_VE_ENDPOINT when empty)"
  type        = string
  default     = ""
}

variable "proxmox_insecure" {
  description = "Skip TLS verification (self-signed PVE cert)"
  type        = bool
  default     = true
}

variable "proxmox_api_token" {
  description = "PVE API token 'user@realm!tokenid=uuid' (falls back to env PROXMOX_VE_API_TOKEN when empty)"
  type        = string
  sensitive   = true
  default     = ""
}

variable "proxmox_ssh_username" {
  description = "SSH user for node access (e.g. root)"
  type        = string
  default     = "root"
}

# --- VM fleet ---

variable "clone_template" {
  description = "Cloud-Init template to clone (Debian 12 genericcloud, prepared in PVE)"
  type = object({
    datastore_id = string
    vm_id        = number
    retries      = optional(number, 3)
  })
}

variable "ci_username" {
  description = "Bootstrap user created via Cloud-Init (becomes ansible_user)"
  type        = string
  default     = "ansible"
}

variable "ci_ssh_public_key" {
  description = "SSH public key injected into VMs (paste contents of ~/.ssh/id_ed25519.pub)"
  type        = string
}

variable "dns" {
  description = "DNS domain + resolvers injected via Cloud-Init"
  type = object({
    domain  = optional(string, "lan")
    servers = optional(list(string), [])
  })
  default = {}
}

variable "pve_hosts" {
  description = "PVE hypervisors (chicken-and-egg: not created by Terraform, but listed in generated inventory)"
  type = list(object({
    name = string
    ip   = string
  }))
}

variable "vms" {
  description = "VM fleet definition. IPAM (docs/ipam.md) is the source of truth for ip_cidr"
  type = map(object({
    vm_id             = number
    node_name         = string
    role              = string # -> Ansible inventory group
    ip_cidr           = string # static IPv4 with prefix, e.g. "10.10.10.21/24"
    gateway           = string
    hypervisor        = optional(string, "pve") # extension point for future hypervisors
    cores             = optional(number, 2)
    memory_mb         = optional(number, 2048)
    disk_datastore_id = string
    disk_size_gb      = optional(number, 20)
    bridge            = optional(string, "vmbr0")
    vlan_id           = optional(number)
    tags              = optional(list(string), [])
    on_boot           = optional(bool, true)
    startup_order     = optional(number, 0)
    # Optional per-VM backup policy (rendered as inventory host vars so the
    # vm role creates one PVE backup job per VM). Omit => no backup job.
    backup = optional(object({
      storage      = string
      schedule     = optional(string, "0 2 * * *")
      keep_daily   = optional(number, 7)
      keep_weekly  = optional(number, 4)
      keep_monthly = optional(number, 3)
    }), null)
  }))
}
