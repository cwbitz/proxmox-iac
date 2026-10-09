# Unit outputs: merged per-node summaries. `merge([...]...)` flattens the
# list of per-node maps (each keyed by VM name) into a single map.

output "vm_summary" {
  description = "Fleet summary for humans (VMID / node / IP / tags)"
  value       = merge([for node, m in module.node : m.vm_summary]...)
}

output "backup_jobs" {
  description = "Per-VM backup jobs managed by Terraform"
  value       = merge([for node, m in module.node : m.backup_jobs]...)
}
