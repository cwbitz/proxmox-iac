output "id" {
  description = "Provider-internal resource ID"
  value       = proxmox_virtual_environment_vm.this.id
}

output "vm_id" {
  description = "Proxmox VM ID"
  value       = proxmox_virtual_environment_vm.this.vm_id
}

output "name" {
  description = "VM name / inventory hostname"
  value       = proxmox_virtual_environment_vm.this.name
}

output "node_name" {
  description = "PVE node hosting the VM"
  value       = proxmox_virtual_environment_vm.this.node_name
}

output "ansible_host" {
  description = "Deterministic static IP (IPAM source of truth) for Ansible"
  value       = split("/", var.ip_config.ipv4_address)[0]
}

output "ipv4_addresses" {
  description = "Addresses observed by the provider (agent/netinfo)"
  value       = proxmox_virtual_environment_vm.this.ipv4_addresses
}

output "mac_addresses" {
  description = "MAC addresses observed by the provider"
  value       = proxmox_virtual_environment_vm.this.mac_addresses
}

output "tags" {
  description = "Proxmox tags (role classification)"
  value       = var.tags
}
