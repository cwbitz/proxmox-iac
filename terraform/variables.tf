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
  description = "SSH user for node access (terraform user with NOPASSWD sudo; never root)"
  type        = string
  default     = "terraform"
}

variable "proxmox_host" {
  description = "Default PVE host for the SSH template precheck (defaults to the endpoint hostname). Used when proxmox_nodes is empty (single node)."
  type        = string
  default     = ""
}

variable "proxmox_nodes" {
  description = "Per-node SSH host map for the template precheck in multi-node setups: node_name -> host (e.g. { pve-a = \"pve-a.lan\", pve-b = \"pve-b.lan\" }). When empty, all nodes precheck against proxmox_host."
  type        = map(string)
  default     = {}
}

variable "snippet_datastore_id" {
  description = "PVE datastore that stores cloud-init snippets (must enable 'Snippets' content)"
  type        = string
  default     = "local"
}

# --- Cloud-init templates to clone (built by the pve role templates slice) ---

variable "templates" {
  description = "Cloud-Init template table. Each key is a logical template short name (align with pve_templates[].name built by `make ans-templates`) mapped to the per-node template entries that exist on each PVE node. Each VM references one logical name via vms.<name>.template and clones the entry whose `node` matches the VM's node_name."
  type = map(list(object({
    node         = string
    vm_id        = number
    datastore_id = string
    retries      = optional(number, 3)
  })))
}

# --- Shared VM admin user (all VMs; per-VM overrides live in the vms map) ----

variable "common_admin_user" {
  description = "Shared cloud-init admin username for all VMs (should match pve_admin_user on the host)"
  type        = string
}

variable "common_admin_pass" {
  description = "Shared cloud-init admin password (REQUIRED for password sudo). Per-VM override: vms.<name>.admin_pass"
  type        = string
  sensitive   = true
}

variable "common_admin_groups" {
  description = "Shared supplementary groups for the admin user (aligned with pve_admin_groups on the host)"
  type        = list(string)
  default     = ["sudo"]
}

variable "common_ssh_pubkey_file" {
  description = "Shared SSH public key FILE path on the control node (optional). Per-VM override: vms.<name>.ssh_pubkey_file"
  type        = string
  default     = ""
}

variable "common_sshd_harden_enable" {
  description = "Shared default: harden sshd on VMs (only effective when a public key is set)"
  type        = bool
  default     = false
}

variable "dns" {
  description = "DNS domain + resolvers injected via Cloud-Init"
  type = object({
    domain  = optional(string, "lan")
    servers = optional(list(string), [])
  })
  default = {}
}

variable "vms" {
  description = "VM fleet definition. IPAM (docs/ipam.md) is the source of truth for ip_cidr. Each VM must reference a template via vms.<name>.template (key into var.templates; no default). Per-VM cloud-init admin overrides: admin_user / admin_pass / admin_groups / ssh_pubkey_file / sshd_harden_enable"
  type = map(object({
    vm_id             = number
    node_name         = string
    ip_cidr           = string # static IPv4 with prefix, e.g. "10.10.10.21/24"
    gateway           = string
    cores             = optional(number, 2)
    memory_mb         = optional(number, 2048)
    disk_datastore_id = string
    disk_size_gb      = optional(number, 20)
    bridge            = optional(string, "vmbr0")
    vlan_id           = optional(number)
    tags              = optional(list(string), [])
    on_boot           = optional(bool, true)
    startup_order     = optional(number, 0)
    # Template to clone from (key into var.templates). REQUIRED — no default.
    template = optional(string, "")
    # Per-VM cloud-init admin overrides (fall back to common_* shared defaults).
    admin_user         = optional(string, "")
    admin_pass         = optional(string, "")
    admin_groups       = optional(list(string), [])
    ssh_pubkey_file    = optional(string, "")
    sshd_harden_enable = optional(bool, false)
    # Optional per-VM backup job (created by Terraform proxmox_backup_job).
    backup = optional(object({
      storage      = string
      schedule     = optional(string, "0 2 * * *")
      keep_daily   = optional(number, 7)
      keep_weekly  = optional(number, 4)
      keep_monthly = optional(number, 3)
    }), null)
  }))
}
