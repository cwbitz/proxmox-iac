# 操作手册 (Runbooks)

## 0. 首次引导 (Day 0)

```bash
# 1) 准备 PVE Cloud-Init 模板 (Debian 12 genericcloud + qemu-guest-agent)
#    https://pve.proxmox.com/wiki/Cloud-Init_Support  (VMID 建议 9000)

# 2) 准备密钥与凭据
cp tofu/environments/homelab/terraform.tfvars.example \
   tofu/environments/homelab/terraform.tfvars   # 填入真实值

# 3) 创建 PVE API Token: Datacenter -> Permissions -> API Tokens
#    (权限: PVEVMAdmin + Datastore.Allocate)

# 4) 一键交付
make deploy-all     # = tf-apply -> ans-bootstrap -> ans-baseline
```

## 新增一台 VM

1. `docs/ipam.md` 登记 IP / VMID
2. `terraform.tfvars` 的 `vms` map 增加条目（role 决定 Ansible 组）
3. `make tf-apply && make ans-baseline`

## 变更 VM 规格（纵向扩容）

修改 `cores` / `memory_mb` / `disk_size_gb` 后 `make tf-plan` 预览：
- 内存/CPU 变更 → 重启生效
- 磁盘扩容 → ZFS 在线 resize，VM 内 `growpart + resize2fs`（qemu-guest-agent 保证盘符可见）

## 只跑部分 Ansible

```bash
make ans-baseline                              # 全量基线
ansible-playbook -i ansible/inventory/hosts.ini \
  ansible/playbooks/02-vm-baseline.yml --limit k8s-w-01 -t baseline
```

## 状态移交备选方案（Dynamic Inventory）

当前默认：Tofu `local_file` 渲染静态清单（确定性强、可 diff、无额外依赖）。

备选（社区插件 `community.general.proxmox` + constructed groups）：
```yaml
# ansible/inventory/pve.yml
plugin: community.general.proxmox
url: https://pve-01.lan:8006
user: terraform@pve
token_id: homelab
token_secret: "{{ lookup('env', 'PROXMOX_VE_API_TOKEN_SECRET') }}"
keyed_groups:
  - key: proxmox_tags_parsed | default([])
    prefix: tag_
```
- 优点：实时感知 PVE 状态（IP 漂移、手改）；适合大规模
- 缺点：依赖 API 可达性；SSH 连接信息需额外 mapping；静态 IPAM 方案下收益有限
- 结论：**homelab 规模优先静态渲染**；节点 >100 或出现手动作业时切换

## 故障排查

| 现象 | 处置 |
|------|------|
| VM 起来后 SSH 拒绝 | 检查 Cloud-Init 是否执行（PVE: Cloud-Init 状态）、密钥格式 |
| ansible 找不到主机 | 确认 `tf-apply` 已重新生成 `ansible/inventory/hosts.ini` |
| qemu-agent 数据不显示 | PVE VM 选项启用 guest agent（模块已开启），VM 内服务已 start |
| 订阅弹窗复现 | 升级 PVE 后重跑 `make ans-bootstrap`（replace 有 backup） |
