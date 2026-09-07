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
  └── ans-site
        ├── pve.yml       (hosts: pve)          # 完整 PVE role
        ├── pbs.yml       (hosts: pbs)          # 独立 PBS 物理机
        ├── openwrt.yml   (hosts: openwrt)      # 路由器 UCI 配置
        └── vm.yml        (hosts: vm_baseline)  # 全部 Linux VM
```

核心设计决策：
- **IPAM 即事实源**：静态 IP 只写在 `terraform.tfvars`，Terraform 同时注入 Cloud-Init
  并渲染 Ansible 清单，两端永不漂移（备选 Dynamic Inventory 见 docs/runbooks.md）
- **清单由代码生成**：`hosts.ini` 被 gitignore，`tf-apply` 后自动重建；VM 只落位到
  各自功能角色组（无 catch-all 的 `[vms]` 组），`[vm_baseline:children]` 是这些角色
  组的并集，因此 `vm` playbook 仍能覆盖全部 VM
- **每台被控机一个 Playbook**（被控机即最小单位）：`pve.yml / pbs.yml / openwrt.yml /
  vm.yml`，各自幂等、可独立执行；设备的完整配置在单一 playbook 中运行，需要子集时用
  role 内部 tags 选择（`--tags baseline`、`--tags nut`）。执行顺序仅由
  site.yml 定义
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
│   ├── inventory/              # hosts.ini(生成) + bare_metal.yml + group_vars/{all,pve,pbs,vm_baseline,openwrt}
│   ├── playbooks/              # pve / pbs / openwrt / vm（每台被控机一个）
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

> 全新装机?PVE 安装后、创建 VM 前，先 `make ans-pve`：引导源 + 受守卫的升级
> （dist-upgrade + 内核重启）。后期生产升级用 `make ans-upgrade`
> （会先给出风险提示）。
>
> **PVE 全新首次 bootstrap** 以 `root` 连接，凭据二选一（root 密码或 root 密钥，
> preflight 要求至少其一）。随后创建标准用户——`ansible`（密钥-only、NOPASSWD
> sudo、恒建）与可选管理员用户（`common_admin_user`）——并仅在 sshd 有效值不同
> 时加固（`PasswordAuthentication no` + `PermitRootLogin prohibit-password`）。
> 每台主机用户配置写在 `ansible/inventory/host_vars/<host>/main.yml`
> （见 `example/` 模板）；Terraform 托管的 VM 改用其角色组的 group vars（无需逐台
> `main.yml`）。

## Makefile 目标

| 命令 | 作用 |
|------|------|
| `make tf-plan/apply/destroy` | Terraform 规划 / 应用 / 销毁（apply 自动生成清单） |
| `make ans-lint` | ansible-playbook --syntax-check + ansible-lint |
| `make pve-day0` | **路径 A**：PVE 宿主 day-0 — baseline（含 RBAC）、升级（守卫、旧内核清理）、NUT、PBS-local + 存储（Ansible） |
| `make vm-fleet` | **路径 B**：创建 VM（Terraform）→ 逐台初始化 + 逐台备份任务（Ansible） |
| `make ans-backup-prune` | 对账/清理孤儿 PVE 备份任务 |
| `make ans-pve` | PVE 宿主：用户、baseline、升级、NUT、PBS-local + 存储 |
| `make ans-upgrade` | PVE 在线 dist-upgrade（强制；重启会中断运行中 VM） |
| `make ans-pbs` | 独立 PBS 物理机（PBS ISO；hosts: [pbs]） |
| `make ans-openwrt` | OpenWrt：接口与防火墙（UCI） |
| `make ans-vm` | Linux VM：qemu-guest-agent、node-exporter、逐台备份任务 |
| `make deploy-all` | 端到端 Day0→Day2 流水线（PVE 需已完成 day-0） |

## 扩展路径（平滑升级）

- **物理交换机**：新增 `ansible/roles/switch_config`（如 `netbox_*`/`napalm` 或 `raw ssh`），
  接在 `openwrt-*.yml` 之后；VLAN 规划已预留（docs/topology.md）
- **K8s 节点**：`vms` map 中 `role = "k8s_worker"` 即自动入组 `[k8s_worker]`；
  后续只需新增 `roles/k8s_node` + `k8s.yml`（每台被控机一个 playbook），
  或引入 Kubespray 外部编排
- **多环境**：复制 `terraform/environments/homelab` → `environments/dev`，`make deploy-all ENV=dev`
- **远程 state**：providers.tf 已内置 pg / S3 后端注释，多人协作时启用即可