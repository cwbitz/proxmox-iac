# Day 0-1: create VMs from cloud-init templates (built by the pve role
# templates slice on the PVE host). Per-VM backup jobs and PVE RBAC are also
# managed by Terraform (proxmox_backup_job / proxmox_acl). The provider's SSH
# access uses the dedicated `terraform` user (key-only, NOPASSWD sudo).

module "vms" {
  source   = "../../modules/pve_vm"
  for_each = var.vms

  vm_name   = each.key
  vm_id     = each.value.vm_id
  node_name = each.value.node_name

  clone     = var.clone_template
  cpu       = { cores = each.value.cores }
  memory_mb = each.value.memory_mb

  disk = {
    datastore_id = each.value.disk_datastore_id
    size_gb      = each.value.disk_size_gb
  }

  network = {
    bridge  = each.value.bridge
    vlan_id = each.value.vlan_id
  }

  ip_config = {
    ipv4_address = each.value.ip_cidr
    ipv4_gateway = each.value.gateway
  }

  dns = var.dns

  # Shared defaults (fall back) + per-VM overrides.
  common_admin_user         = var.common_admin_user
  common_admin_pass         = var.common_admin_pass
  common_admin_groups       = var.common_admin_groups
  common_ssh_pubkey_file    = var.common_ssh_pubkey_file
  common_sshd_harden_enable = var.common_sshd_harden_enable
  admin_user                = each.value.admin_user
  admin_pass                = each.value.admin_pass
  admin_groups              = each.value.admin_groups
  ssh_pubkey_file           = each.value.ssh_pubkey_file
  sshd_harden_enable        = each.value.sshd_harden_enable

  snippet_datastore_id = var.clone_template.datastore_id
  tags                 = concat(["vm_base"], each.value.tags)
  on_boot              = each.value.on_boot
  startup_order        = each.value.startup_order
}

# --- Per-VM backup jobs (one proxmox_backup_job per VM that declares backup) --

resource "proxmox_backup_job" "this" {
  for_each = { for name, vm in var.vms : name => vm if vm.backup != null }

  id       = "${each.key}-backup"
  schedule = each.value.backup.schedule
  storage  = each.value.backup.storage
  vmid     = [module.vms[each.key].vm_id]

  mode     = "snapshot"
  compress = "zstd"
  prune_backups = {
    keep-daily   = tostring(each.value.backup.keep_daily)
    keep-weekly  = tostring(each.value.backup.keep_weekly)
    keep-monthly = tostring(each.value.backup.keep_monthly)
  }
}

# --- PVE RBAC (managed by Terraform; the terraform@pve bootstrap token is ---
# --- created by Ansible day-0 and `terraform import`ed below) -----------------

resource "proxmox_virtual_environment_user" "ansible" {
  user_id = "ansible@pam"
  comment = "Automation user (host OS user created by Ansible)"
  enabled = true
}

resource "proxmox_acl" "ansible_admin" {
  user_id = proxmox_virtual_environment_user.ansible.user_id
  role_id = "PVEAdmin"
  path    = "/"
}

resource "proxmox_virtual_environment_user" "admin" {
  count   = var.common_admin_user != "" ? 1 : 0
  user_id = "${var.common_admin_user}@pam"
  comment = "Operator daily-driver (host OS user created by Ansible)"
  enabled = true
}

resource "proxmox_acl" "admin_administrator" {
  count   = var.common_admin_user != "" ? 1 : 0
  user_id = proxmox_virtual_environment_user.admin[0].user_id
  role_id = "Administrator"
  path    = "/"
}

# The terraform@pve bootstrap token was created by Ansible (rbac slice). Adopt
# it here so Terraform owns the resource lifecycle going forward.
resource "proxmox_user_token" "terraform_bootstrap" {
  user_id    = "terraform@pve"
  token_name = "terraform"
}