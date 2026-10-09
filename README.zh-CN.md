# proxmox-iac

统一管理个人机房基础设施的 IaC 仓库：**PVE 宿主机**（Ansible）与**其上的虚拟机**（Terraform）。
其他物理设备（OpenWrt、TrueNAS、PBS 等）不在本仓库范围，由各自独立项目管理。

[English](README.md) | [简体中文](README.zh-CN.md)

## 技术分工与边界

| 层 | 工具 | 职责 |
|----|------|------|
| PVE 宿主机（裸金属） | **Ansible**（role `pve`） | 用户、base、升级、NUT、PBS-local + 存储 |
| 虚拟机 | **Terraform**（bpg/proxmox） | VM 生命周期 + cloud-init user-data + 逐台备份任务 |
| 应用栈 | 外部项目 `ansible-docker-stack-deployer` | Docker 运行时与应用；本仓库只交付干净节点 |

## 架构总览

```
make deploy
  ├── host-bootstrap    ansible/playbooks/pve.yml        (hosts: pve, inventory/hosts.yml)
  │     └── roles/pve  base/users/sshd/repo/nag/rbac/network + upgrade + nut + pbs
  │           └── PVE RBAC：terraform@pve token + <host_ssh_identities.admin.user>@pam（Administrator）
  └── vm-fleet    terragrunt -> terraform/envs/<unit>   (bpg/proxmox)
        ├── VM 资源 + user-data 片段  （for_each 遍历 vms map）
        └── proxmox_backup_job  逐台备份任务
```

核心设计决策：
- **只有两层**：PVE 宿主是唯一被 Ansible 管理的设备；VM 完全归 Terraform，
  永不被 Ansible 管理（VM 上没有 `ansible` 用户）。
- **Terraform 按单元（unit）划分（Terragrunt）**：每个独立的 PVE 单元（一个集群，
  或单节点）是 `terraform/envs/<unit>/` 下的一个单元，各自独立 state；共享代码
  只在 `terraform/stacks/cluster/` 存一份。新增集群 = 复制单元目录。详见
  `docs/design-terraform-env-terragrunt.md`。
- **IPAM 即事实源**：静态 IP 只写在 `terraform/envs/<unit>/terraform.tfvars`
  （`vms` map）；PVE 宿主静态写在 `ansible/inventory/hosts.yml`。Terraform 不渲染清单。
- **cloud-init user-data 片段**：用户在创建 VM 时以 `#cloud-config` 对象（`yamlencode`，
  位于 `terraform/stacks/cluster/modules/node`）注入（用户名/密码/组/公钥/sshd 加固）；
  支持顶层 `admin_user` / `admin_password` / `root_password` 共享默认值 + `vm_defaults`
  对象 + `vms` map 内逐台覆盖（root 为密钥-only，root 公钥默认取 admin 公钥）。
- **VM 基础镜像（Terraform 原生导入）**：由 Terraform 下载官方 cloud 镜像并直接
  导入为 VM 磁盘（镜像目录 `terraform/stacks/cluster/images.tf` 的 `vm_images`）——无 PVE 模板、无
  clone。首启定制（时区 / NTP / 镜像源 / 软件包 / qemu-guest-agent）由按 OS 家族
  渲染的 cloud-init user-data 注入。唯一例外是 NixOS（控制节点 Nix 构建器）。
- **PVE 单一 playbook + 单一 role**：`pve.yml`（hosts `pve`）+ `roles/pve`；
  用 tags 选择切片（`--tags base`、`--tags nut` ...）。
- **敏感信息隔离**：`terraform/envs/<unit>/terraform.tfvars` 被 gitignore；vault 口令与 `terraform@pve`
  API token 均留在仓库外（环境变量 / `~/.config/projects/proxmox-iac/`）。

## 目录结构

```
proxmox-iac/
├── terraform/                  # 按单元划分（Terragrunt）；一个单元一个 state
│   ├── root.hcl                # Terragrunt root：生成每单元 backend + encryption
│   ├── stacks/cluster/         # 共享 stack（作为每个 unit 的 root 配置运行）
│   │   ├── versions.tf         # required_version + required_providers
│   │   ├── providers.tf        # bpg/proxmox（ssh 用户 = terraform）
│   │   ├── variables.tf        # 运维变量
│   │   ├── variables.bootstrap.tf  # 生成的管道输入（DO NOT SET）
│   │   ├── images.tf           # vm_images 目录
│   │   ├── main.tf             # module "node" for_each var.nodes
│   │   ├── outputs.tf
│   │   └── modules/node/       # 单节点 VM/snippet/备份模块（+ tests/、README.md）
│   ├── envs/cluster-1/         # 一个单元：terragrunt.hcl + terraform.tfvars(.example)
│   ├── templates/              # encryption.*.tofu.tpl（OpenTofu 密钥提供者）
│   ├── backends/               # S3 后端配置（*.tfbackend.example）
│   └── examples/               # 按 OS 的 vms 复制示例
├── ansible/
│   ├── inventory/             # hosts.yml（本地，由 .example 复制）+ group_vars/pve + host_vars/
│   ├── playbooks/             # pve.yml（唯一 playbook）
│   ├── roles/pve/             # device-as-role（唯一 role；common 已折叠进来）
│   ├── requirements.yml       # collections
│   └── ansible.cfg
├── docs/                      # runbooks / 设计文档
├── .github/workflows/         # ci.yml（检查）+ release-please.yml（发布）
├── .tool-versions              # 固定的控制机工具链（asdf/mise）
├── Makefile                   # 统一调度
├── README.md / README.zh-CN.md
```

## 快速开始

```bash
# 0) 控制机工具链：asdf/mise 在 .tool-versions 中固定
#    python + ansible-core + terraform/opentofu。一次性安装：
mise install           # 或：asdf install

# 1) 清单：从示例创建本地 hosts.yml，填入你的 PVE 主机名与 IP
cp ansible/inventory/hosts.yml.example ansible/inventory/hosts.yml

# 2) PVE 主机：复制 host_vars 示例，填密钥路径（改名为你的主机）
cp ansible/inventory/host_vars/example/main.yml \
   ansible/inventory/host_vars/pve-node-1/main.yml
cp ansible/inventory/host_vars/example/vault.yml.example \
   ansible/inventory/host_vars/pve-node-1/vault.yml
#    加密该 per-host vault：
#    make vault-edit VAULT_FILE=ansible/inventory/host_vars/pve-node-1/vault.yml

# 3) 凭据（Terraform 单元；一个单元 = 一个 PVE 集群/节点）
cp terraform/envs/cluster-1/terraform.tfvars.example \
   terraform/envs/cluster-1/terraform.tfvars   # 填 token / 密钥 / 地址

make install         # 安装 collections + 控制机前置（sshpass、passlib、Keychain）
make vault-init      # 一次性: 生成 vault 口令（记得备份）
make agent-setup     # ssh-agent = Keychain 3（自动安装）；写入 ~/.bashrc

# 4) PVE day-0（新机自动以 root 连接，否则用 ansible 用户）:
#    一次性填入 root 凭据：
make vault-edit      # 在 group_vars/pve/vault.yml 加 vault_host_root_password
#    由 Keychain 提供 ssh-agent；先把 PVE 密钥载入其中：
make ssh-agent-load
make host-bootstrap
#    会创建 terraform@pve API token 并写入
#    terraform/envs/<unit>/ansible.auto.tfvars（gitignored，Terraform 自动加载）

# 5) VM 生命周期（Terraform）：创建 VM + 备份任务
make vm-fleet
```

> localhost 探测 play 会**逐台**选择连接用户：先试 `root`（先密码，再经 Keychain ssh-agent 的
> root 密钥），再试 `ansible` 自动化用户（先密码后 agent 密钥）；全部失败则明确报错。
> `vault_host_root_password` 位于 `group_vars/pve/vault.yml`；密钥认证（root 与 ansible）
> 统一走 Keychain ssh-agent（由 `make ssh-agent-load` 载入）。随后创建标准用户——`ansible`（密钥优先、NOPASSWD sudo）、
> `terraform`（密钥-only、NOPASSWD sudo，供 provider 使用）、以及可选管理员用户
> （`host_admin_enabled` + 管理员身份的 `user`，密码 sudo）——并仅在 sshd 有效值不同时加固。
> 三个用户使用固定的 UID:GID 方案（默认 admin=5000:5000、ansible=6000:6000、
> terraform=6001:6001）：5000:5000 为共享数据身份（管理员用户，PVE 主机与各 VM 内
> uid:gid 一致，共享数据归属稳定），6000..6499 预留给服务/自动化账号（仅主机）。
> 每台主机用户配置写在 `ansible/inventory/host_vars/<host>/main.yml`
> （见 `example/` 模板）。`-e ansible_user=root -e ansible_password=...`
> 仍是支持的备选方式。控制机工具链（`python` + `ansible-core`）固定在
> `.tool-versions`（`mise install` 或 `asdf install`）；`sshpass`、`passlib`
> 与 `Keychain` 由 `make install` 安装。

## Makefile 目标

| 命令 | 作用 |
|------|------|
| `make plan/apply/destroy` | Terraform 规划 / 应用 / 销毁（不渲染清单） |
| `make host-bootstrap` | **路径 A**：PVE 宿主 bootstrap — base、升级、NUT、PBS-local + 存储 |
| `make vm-fleet` | **路径 B**：创建 VM（Terraform）+ 逐台备份任务；等价于 `apply` |
| `make pve` | PVE 宿主：用户、base、升级、NUT、PBS-local + 存储 |
| `make nixos-images` | 构建 NixOS 镜像供 Terraform 导入（控制节点 Nix 构建器） |
| `make upgrade` | PVE 在线 dist-upgrade（强制；重启会中断运行中 VM） |
| `make deploy` | 端到端：host-bootstrap + apply |

`make lint`（Ansible `--syntax-check` + `ansible-lint`）是**内部**目标，由 CI 调用；
它有意不在 `make help` 中展示，但开发者仍可直接执行。

## CI 与发布

- **CI**（`.github/workflows/ci.yml`）：`terraform` fmt/validate、Ansible
  syntax-check + ansible-lint + yamllint、`gitleaks`、Keychain pin 校验，
  以及（Renovate PR 上）逐工具 provider lock 刷新任务。
- **发布**（`.github/workflows/release-please.yml`）：release-please 在 `main`
  上打开 release PR（版本 + `CHANGELOG.md`）；CI 通过后合并即打 `vX.Y.Z` 标签。
  它使用三级回退认证 —— GitHub App（`RELEASE_PLEASE_APP_ID` +
  `RELEASE_PLEASE_APP_PRIVATE_KEY`）→ PAT（`RELEASE_PLEASE_TOKEN`）→
  `GITHUB_TOKEN`；需要 App/PAT 才能让 release PR 触发 CI。当前版本见
  `VERSION`（`0.1.0`）。

## 扩展路径（平滑升级）

- **多台 PVE**：在 `ansible/inventory/hosts.yml` 的 `[pve]` 中追加（`group_vars/pve` 为共享配置）。
  一个单元可含多台主机（一个集群）——按主机/组设置 `terraform_env` 选择单元。
- **更多 VM**：在 `terraform/envs/<unit>/terraform.tfvars` 的 `vms` map 中新增条目（逐台 `admin_*` 覆盖 + 可选 `backup`），
  然后 `make apply`。
- **更多单元（集群）**：把 `terraform/envs/cluster-1/` 复制成新目录，设置对应清单主机的
  `terraform_env`，再 `make apply ENV=<new-unit>`；每个单元有独立 state/后端。共享代码
  `terraform/stacks/cluster/` 被所有单元复用——无需复制。
- **远程 state**：设置 `TF_BACKEND=s3`（配置见 `terraform/backends/s3.tfbackend`）；
  `terraform/root.hcl` 会生成每单元后端。