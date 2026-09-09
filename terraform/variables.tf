# Terraform variables. Assign real values in terraform/terraform.tfvars
# (gitignored). [REQUIRED] = you must set it; [OPTIONAL] = has a working default.

# --- Provider credentials -----------------------------------------------------

variable "proxmox_endpoint" {
  description = "[REQUIRED] PVE API endpoint, e.g. https://pve.lan:8006/ (falls back to env PROXMOX_VE_ENDPOINT)"
  type        = string
  default     = ""
}

variable "proxmox_insecure" {
  description = "[OPTIONAL] Skip TLS verification (self-signed PVE cert)"
  type        = bool
  default     = true
}

variable "proxmox_api_token" {
  description = "Auto-filled by `make pve-day0` into the gitignored terraform/ansible.auto.tfvars; do not set here. Falls back to env PROXMOX_VE_API_TOKEN."
  type        = string
  sensitive   = true
  default     = ""
}

variable "proxmox_ssh_username" {
  description = "[OPTIONAL] SSH user for node access (the dedicated 'terraform' user; never root)"
  type        = string
  default     = "terraform"
}

variable "proxmox_host" {
  description = "[REQUIRED] PVE host for the SSH template precheck (defaults to the endpoint hostname)"
  type        = string
  default     = ""
}

variable "proxmox_nodes" {
  description = "[OPTIONAL] Multi-node only: node_name -> SSH host for the precheck. Empty = single node (uses proxmox_host)."
  type        = map(string)
  default     = {}
}

variable "snippet_datastore_id" {
  description = "[OPTIONAL] PVE datastore that stores cloud-init snippets (must enable 'Snippets' content)"
  type        = string
  default     = "local"
}

# --- Cloud-init templates to clone (built by `make ans-templates`) ------------

variable "templates" {
  description = "[REQUIRED] Template lookup table. Each key is a logical template name (align with pve_templates[].name in group_vars/pve/vars.yml) mapped to per-node entries [{node, vm_id, datastore_id, retries}]. Each VM clones the entry whose node matches its node_name."
  type = map(list(object({
    node         = string
    vm_id        = number
    datastore_id = string
    retries      = optional(number, 3)
  })))
}

# --- Shared VM admin user (all VMs; per-VM overrides live in the vms map) ----

variable "common_admin_user" {
  description = "[REQUIRED] Shared cloud-init admin username (should match pve_admin_user on the host)"
  type        = string
}

variable "common_admin_pass" {
  description = "[REQUIRED] Shared cloud-init admin password (password sudo). Per-VM override: vms.<name>.admin_pass"
  type        = string
  sensitive   = true
}

variable "common_admin_groups" {
  description = "[OPTIONAL] Supplementary groups for the admin user (aligned with pve_admin_groups on the host)"
  type        = list(string)
  default     = ["sudo"]
}

variable "common_ssh_pubkey_file" {
  description = "[OPTIONAL] Shared SSH public key FILE path on the control node. Per-VM override: vms.<name>.ssh_pubkey_file"
  type        = string
  default     = ""
}

variable "common_sshd_harden_enable" {
  description = "[OPTIONAL] Harden sshd on VMs (only effective when a public key is set)"
  type        = bool
  default     = false
}

variable "dns" {
  description = "[OPTIONAL] DNS domain + resolvers injected via Cloud-Init"
  type = object({
    domain  = optional(string, "lan")
    servers = optional(list(string), [])
  })
  default = {}
}

variable "vms" {
  description = "[REQUIRED] VM fleet definition. Keep your own IPAM; the ip_cidr values in the vms map are the code-side source of truth. Each VM must reference a template via vms.<name>.template (key into var.templates). Per-VM overrides: admin_user / admin_pass / admin_groups / ssh_pubkey_file / sshd_harden_enable"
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
    # Template to clone from (key into var.templates). [REQUIRED] — no default.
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