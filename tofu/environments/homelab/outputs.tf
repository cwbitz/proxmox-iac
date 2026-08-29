output "vm_summary" {
  description = "Fleet summary for humans (VMID / node / IP / tags)"
  value = {
    for name, vm in module.vms : name => {
      vm_id        = vm.vm_id
      node         = vm.node_name
      ansible_host = vm.ansible_host
      tags         = vm.tags
    }
  }
}

output "ansible_inventory_path" {
  description = "Rendered Ansible static inventory"
  value       = local_file.ansible_inventory.filename
}
