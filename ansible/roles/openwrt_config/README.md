# openwrt_config — 架构规划 (Architecture Plan)

## 目标
把 OpenWrt 主路由的 UCI 配置纳入 GitOps 收敛：接口、防火墙、DHCP、WireGuard。

## 技术路线（轻量化）
OpenWrt 默认无 Python，因此放弃 `community.general.uci`（依赖目标端 Python），
采用 **声明式 `uci batch` 模板 + raw/command 模块**：

1. **声明式**：`templates/*.batch.j2` 为唯一事实源（与 group_vars 联动）
2. **原子性**：`uci batch` 单文件事务，失败不残留半套配置
3. **幂等**：batch 内全量 `set`，重复执行结果一致（register.changed 控制应用时机）
4. **可回滚**：执行前 `uci export` 快照（tasks 中 `_uci_snapshot`），失败 `uci import` 恢复

## 扩展路线
| 阶段 | 内容 | 新增文件 |
|------|------|----------|
| M1 | lan/wan 接口 + 防火墙 | 当前已实现 |
| M2 | DHCP 静态绑定（与 IPAM 对齐） | `templates/dhcp.batch.j2` |
| M3 | WireGuard 隧道 + 路由策略 | `templates/wireguard.batch.j2` + vault |
| M4 | VLAN / 桥接与物理交换机联动 | group_vars/openwrt/vlans.yml |

## 与 Tofu 联动
在 `tofu/environments/<env>/terraform.tfvars` 中声明 `role = "openwrt"` 的 VM，
Tofu 渲染出的清单自动生成 `[openwrt]` 组，`01-network-openwrt.yml` 直接收敛。

## 敏感信息
PPPoE 账号等存入 ansible-vault：`inventory/group_vars/openwrt/vault.yml`（已 gitignore）。
