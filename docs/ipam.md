# IPAM 分配表 (IP Address Management)

**单一事实源**: `tofu/environments/<env>/terraform.tfvars` 中的 `vms` map。
Tofu 以此渲染 `ansible/inventory/hosts.ini`，Ansible 不再手工维护 IP。

## 网段规划

| 网络 | CIDR | 网关 | 用途 | VLAN |
|------|------|------|------|------|
| LAN  | 10.10.10.0/24 | 10.10.10.1 | 全部主机 | 1 |
| MGMT | 10.10.9.0/24  | 10.10.9.1  | 带外/IPMI (预留) | 10 |

## IP 段划分 (10.10.10.x)

| 区间 | 用途 |
|------|------|
| 1-9   | 网络设备 (路由器/交换机) |
| 10-19 | PVE 宿主机 |
| 20-29 | 基础设施服务 (DNS/NTP/CA) |
| 30-39 | K8s controlplane |
| 40-49 | K8s worker |
| 50-59 | Docker 应用节点 |
| 100+ | 实验/临时 |

## VM ID 段

| 区间 | 用途 |
|------|------|
| 9000+ | Cloud-Init 模板 (不入本仓库管理) |
| 100-199 | 网络设备 (OpenWrt) |
| 200-299 | 基础设施 |
| 300-399 | K8s 集群 |

## 当前分配

| 主机 | IP | VMID | 角色 | 说明 |
|------|----|------|------|------|
| router-01 | 10.10.10.1 | 101 | openwrt | 未来主路由 |
| pve-01 | 10.10.10.10 | - | hypervisor | 手工装机 |
| pve-02 | 10.10.10.11 | - | hypervisor | 手工装机 |
| dns-01 | 10.10.10.21 | 201 | infra | AdGuard/Pi-hole |
| k8s-cp-01 | 10.10.10.31 | 301 | k8s_controlplane | |
| k8s-w-01 | 10.10.10.41 | 311 | k8s_worker | |

> 新增主机流程：先在此表登记 → 更新 terraform.tfvars → `make tf-apply` → `make ans-baseline`。
