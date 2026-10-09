
# --- Per-VM backup jobs (one proxmox_backup_job per VM that declares backup) --

resource "proxmox_backup_job" "this" {
  # Effective config (explicit `backup` block > backup_enabled > fleet default).
  for_each = { for name, cfg in local.vm_backup : name => cfg if cfg != null }

  id       = "${each.key}-backup"
  schedule = each.value.schedule
  storage  = each.value.storage
  vmid     = [proxmox_virtual_environment_vm.this[each.key].vm_id]

  mode     = each.value.mode
  compress = each.value.compress
  prune_backups = {
    keep-daily   = tostring(each.value.keep_daily)
    keep-weekly  = tostring(each.value.keep_weekly)
    keep-monthly = tostring(each.value.keep_monthly)
  }
}

# PVE RBAC is owned entirely by Ansible (day-0 `rbac` slice): the terraform@pve
# bootstrap token AND the operator <host_ssh_identities.admin.user>@pam identity. Terraform only
# consumes the token (api_token) to manage VMs/snippets/backups — it does NOT
# create users/ACLs/tokens, so there is no import/self-reference problem.
