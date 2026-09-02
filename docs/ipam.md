# IP Address Management (IPAM)

**Single source of truth**: the `vms` map in `terraform/environments/<env>/terraform.tfvars`.
Terraform renders `ansible/inventory/hosts.ini` from it, so Ansible never maintains
IP addresses by hand.

## Subnet Plan

| Network | CIDR          | Gateway    | Purpose              | VLAN |
|---------|---------------|------------|----------------------|------|
| LAN     | 10.10.10.0/24 | 10.10.10.1 | All hosts            | 1    |
| MGMT    | 10.10.9.0/24  | 10.10.9.1  | Out-of-band / IPMI (reserved) | 10 |

## IP Ranges (10.10.10.x)

| Range | Purpose |
|-------|---------|
| 1-9   | Network devices (router/switch) |
| 10-19 | PVE hypervisors |
| 20-29 | Infrastructure services (DNS/NTP/CA) |
| 30-39 | K8s controlplane |
| 40-49 | K8s worker |
| 50-59 | Docker application nodes |
| 100+  | Experimental / temporary |

## VM ID Ranges

| Range  | Purpose |
|--------|---------|
| 9000+  | Cloud-Init templates (not managed by this repo) |
| 100-199| Network devices (OpenWrt) |
| 200-299| Infrastructure |
| 300-399| K8s cluster |

## Current Allocations

| Host        | IP          | VMID | Role             | Note              |
|-------------|-------------|------|------------------|-------------------|
| router-01   | 10.10.10.1  | 101  | openwrt          | Future main router |
| pve-01      | 10.10.10.10 | -    | hypervisor       | Installed by hand |
| pve-02      | 10.10.10.11 | -    | hypervisor       | Installed by hand |
| dns-01      | 10.10.10.21 | 201  | infra            | AdGuard/Pi-hole    |
| k8s-cp-01   | 10.10.10.31 | 301  | k8s_controlplane |                    |
| k8s-w-01    | 10.10.10.41 | 311  | k8s_worker       |                    |

> Adding a host: register it here first -> update `terraform.tfvars` -> `make tf-apply` -> `make ans-baseline`.