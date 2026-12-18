output "vm_summary" {
  description = "Fleet summary for this node (VMID / node / IP / tags)."
  value = {
    for name, vm in proxmox_virtual_environment_vm.this : name => {
      vmid   = vm.vm_id
      node   = vm.node_name
      ip     = local.vm_ip[name]
      tags   = var.vms[name].tags
      backup = var.vms[name].backup != null ? var.vms[name].backup.storage : null
    }
  }
}

output "vm_inventory" {
  description = "Non-sensitive VM connection contract for the Ansible guest inventory (name, node, IP, DHCP flag, tags)."
  value = {
    for name, vm in proxmox_virtual_environment_vm.this : name => {
      vmid = vm.vm_id
      node = vm.node_name
      ip   = local.vm_ip[name]
      dhcp = local.vm_ipconfig[name].ip == ""
      tags = var.vms[name].tags
    }
  }
}

output "backup_jobs" {
  description = "Per-VM backup jobs managed on this node."
  value = {
    for name, job in proxmox_backup_job.this : name => {
      id       = job.id
      storage  = job.storage
      schedule = job.schedule
      vmid     = job.vmid
    }
  }
}
