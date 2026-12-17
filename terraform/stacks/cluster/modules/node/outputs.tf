output "vm_summary" {
  description = "Fleet summary for this node (VMID / node / IP / tags)."
  value = {
    for name, vm in proxmox_virtual_environment_vm.this : name => {
      vm_id  = vm.vm_id
      node   = vm.node_name
      ip     = split("/", var.vms[name].ip_cidr)[0]
      tags   = var.vms[name].tags
      backup = var.vms[name].backup != null ? var.vms[name].backup.storage : null
    }
  }
}

output "vm_inventory" {
  description = "Non-sensitive VM connection contract for the Ansible guest inventory (name, node, IP, DHCP flag, tags)."
  value = {
    for name, vm in proxmox_virtual_environment_vm.this : name => {
      vm_id = vm.vm_id
      node  = vm.node_name
      ip    = split("/", var.vms[name].ip_cidr)[0]
      dhcp  = var.vms[name].ip_cidr == ""
      tags  = var.vms[name].tags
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
