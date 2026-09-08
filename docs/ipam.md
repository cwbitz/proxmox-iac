# IP Address Management (IPAM)

**Single source of truth**: the `vms` map in `terraform/environments/pve/terraform.tfvars`.
VMs are fully owned by Terraform; the PVE host is static in
`ansible/inventory/hosts.yml` (`[pve]`). No inventory is rendered by Terraform.

## Subnet Plan

| Network | CIDR          | Gateway    | Purpose              | VLAN |
|---------|---------------|------------|----------------------|------|
| LAN     | 198.18.10.0/24  | 10.0.10.1  | All hosts            | 1    |
| MGMT    | 10.0.9.0/24   | 10.0.9.1   | Out-of-band / IPMI (reserved) | 10 |

## IP Ranges (10.0.10.x)

| Range | Purpose |
|-------|---------|
| 1-9   | Network devices (router/switch) |
| 10-19 | PVE hypervisors |
| 20-29 | Infrastructure services (DNS/NTP/CA) |
| 30-39 | Application nodes |
| 100+  | Experimental / temporary |

## VM ID Ranges

| Range    | Purpose |
|----------|---------|
| 91000+   | Cloud-Init templates (pve role templates slice, e.g. 91000/91001) |
| 100-199  | Network devices (router) |
| 200-299  | Infrastructure |
| 300-399  | Application nodes |

## Current Allocations

| Host          | IP           | VMID | Note                |
|---------------|--------------|------|---------------------|
| pve-node-1   | 192.0.2.10   | -    | Hypervisor (hosts.yml) |
| truenas-prod-01 | 10.0.10.21 | 201  | TrueNAS SCALE (HBA passthrough, ZFS) |
| router-01     | 10.0.10.1    | 101  | OpenWrt (future) |

> Adding a VM: register it here first -> update `vms` map in
> `terraform/environments/pve/terraform.tfvars` -> `make tf-apply`.