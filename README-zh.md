# homelab-iac

统一管理个人机房基础设施（Compute / Network / Storage）的 IaC Monorepo。

> English docs: [README.md](./README.md)

## 技术分工与边界

| 层 | 工具 | 职责 (Day 0 → Day 2) |
|----|------|----------------------|
| 有状态资源 | **Terraform** + bpg/proxmox | PVE VM 生命周期：创建 / 规格调整 / 静态 IP / 销毁 |
| 无状态收敛 | **Ansible** | PVE 宿主基线、VM 基线、OpenWrt UCI 配置 |
| 应用栈 | 外部项目 `ansible-docker-stack-deployer` | Docker 运行时与应用；本仓库只交付干净节点 |

## 架构总览

```
make deploy-all
  ├── tf-apply      terraform/environments/homelab
  │     ├── modules/pve_vm (Cloud-Init clone, ZFS disk, guest-agent)
  │     └── local_file ──► ansible/inventory/hosts.ini   ← 状态移交
  ├── ans-bootstrap ansible/playbooks/pve-bootstrap.yml  (hosts: pve)
  └── ans-baseline  ansible/playbooks/pve-vm-baseline.yml (hosts: vm_baseline)
```

核心设计决策：
- **IPAM 即事实源**：静态 IP 只写在 `terraform.tfvars`，Terraform 同时注入 Cloud-Init
  并渲染 Ansible 清单，两端永不漂移（备选 Dynamic Inventory 见 docs/runbooks.md）
- **清单由代码生成**：`hosts.ini` 被 gitignore，`tf-apply` 后自动重建
- **阶段化 Playbook**：`pve-bootstrap → pve-upgrade → pve-nut-master →
  pve-pbs → pbs-standalone → pve-backup → openwrt-network → pve-vm-baseline`，
  各自幂等、可独立执行（执行顺序仅由 site.yml 定义）
  各自幂等、可独立执行
- **敏感信息隔离**：terraform.tfvars 被 gitignore；OpenWrt 凭据存放于
  ansible-vault 加密的 `vault.yml`（AES-256 + PBKDF2，可安全提交）；vault 口令与
  PVE API token 均留在仓库外（环境变量 / `~/.config/projects/homelab-iac/`）

## 目录结构

```
homelab-iac/
├── terraform/
│   ├── environments/homelab/   # 每个环境是一个独立 Terraform root
│   │   ├── main.tf             # module 调用 + inventory 渲染
│   │   ├── inventory.tmpl      # 静态清单模板
│   │   ├── variables.tf / terraform.tfvars.example
│   │   └── providers.tf        # bpg/proxmox + 可选远程 state
│   └── modules/pve_vm/         # Cloud-Init 克隆 VM 模块
├── ansible/
│   ├── inventory/              # hosts.ini(生成) + bare_metal.yml + group_vars/{all,pve,pbs,vms,openwrt}
│   ├── playbooks/              # pve-bootstrap / pve-upgrade / pve-nut-master / pve-pbs / pbs-standalone / pve-backup / openwrt-network / pve-vm-baseline
│   ├── roles/                  # pve / pbs / openwrt / vm / common (device-as-role)
│   ├── requirements.yml        # collections
│   └── ansible.cfg
├── docs/                       # topology / ipam / runbooks
├── Makefile                    # 统一调度
├── README.md / README-zh.md
```

## 快速开始

```bash
# 前置: PVE 上已准备 Debian 12 genericcloud Cloud-Init 模板 (VMID 9000)
cp terraform/environments/homelab/terraform.tfvars.example \
   terraform/environments/homelab/terraform.tfvars      # 填 API token / SSH key / IPAM

make ans-deps        # 安装 collections
make ans-vault-init  # 一次性: 生成 vault 口令 + 加密的 OpenWrt vault（口令记得备份）
make tf-plan         # 预览
make deploy-all      # 一键: 建 VM -> 生成清单 -> PVE 基线 -> VM 基线
```

> 全新装机?PVE 安装后、创建 VM 前，先 `make ans-site`：引导源 + 受守卫的
> `01-pve-upgrade`（dist-upgrade + 内核重启）。后期生产升级用 `make ans-upgrade`
> （会先给出风险提示）。

## Makefile 目标

| 命令 | 作用 |
|------|------|
| `make tf-plan/apply/destroy` | Terraform 规划 / 应用 / 销毁（apply 自动生成清单） |
| `make ans-lint` | ansible-playbook --syntax-check + ansible-lint |
| `make ans-bootstrap` | PVE 宿主：免订阅源、去弹窗、node-exporter |
| `make ans-upgrade` | PVE 在线 dist-upgrade（强制；重启会中断运行中 VM） |
| `make ans-nut-master` | PVE NUT Master（UPS netserver；自动生成 NUT 口令） |
| `make ans-pbs` | PVE Proxmox Backup Server（本机；未设置 pbs_datastore_device 则跳过） |
| `make ans-pbs-standalone` | 独立 PBS 物理机（PBS ISO；hosts: [pbs]） |
| `make ans-backup` | PVE 备份任务（PBS 调度；全 VM、夜间、GFS 保留） |
| `make ans-network` | OpenWrt：UCI batch 接口与防火墙（未来） |
| `make ans-baseline` | VM：qemu-guest-agent、node-exporter、系统基线 |
| `make deploy-all` | 端到端 Day0→Day2 流水线 |

## 扩展路径（平滑升级）

- **物理交换机**：新增 `ansible/roles/switch_config`（如 `netbox_*`/`napalm` 或 `raw ssh`），
  接在 `openwrt-*.yml` 之后；VLAN 规划已预留（docs/topology.md）
- **K8s 节点**：`vms` map 中 `role = "k8s_worker"` 即自动入组 `[k8s_worker]`；
  后续只需新增 `pve-k8s-bootstrap.yml` + `roles/k8s_node`，或引入 Kubespray 外部编排
- **多环境**：复制 `terraform/environments/homelab` → `environments/dev`，`make deploy-all ENV=dev`
- **远程 state**：providers.tf 已内置 pg / S3 后端注释，多人协作时启用即可