output "vm_summary" {
  description = "Fleet summary for humans (VMID / node / IP / tags)"
  value = {
    for name, vm in proxmox_virtual_environment_vm.this : name => {
      vm_id  = vm.vm_id
      node   = vm.node_name
      ip     = split("/", var.vms[name].ip_cidr)[0]
      tags   = vm.tags
      backup = var.vms[name].backup != null ? var.vms[name].backup.storage : null
    }
  }
}

output "backup_jobs" {
  description = "Per-VM backup jobs managed by Terraform"
  value = {
    for name, job in proxmox_backup_job.this : name => {
      id       = job.id
      storage  = job.storage
      schedule = job.schedule
      vmid     = job.vmid
    }
  }
}