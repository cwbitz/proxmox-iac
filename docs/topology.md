# Network Topology

```
                            Internet (ISP)
                                  │
                          PPPoE / DHCP WAN
                                  │
                        ┌─────────▼─────────┐
                        │   OpenWrt Router   │  (role=openwrt, future)
                        │   10.10.10.1/24    │  firewall: default-deny
                        └─────────┬─────────┘
                                  │ vmbr0 (VLAN aware)
               ┌──────────────────┼──────────────────┐
               │                  │                  │
        ┌──────▼──────┐    ┌──────▼──────┐    ┌──────▼──────┐
        │    pve-01    │    │    pve-02    │    │  Mgmt/VPN   │
        │ 10.10.10.10  │    │ 10.10.10.11  │    │ 10.10.10.9  │
        │  (ZFS pool)  │    │  (ZFS pool)  │    └─────────────┘
        └──────┬──────┘    └──────┬──────┘
               │                  │
     ┌─────────┼─────┬────────────┼───────┐
     │         │     │            │       │
┌────▼────┐ ┌──▼──┐ ┌▼───────┐ ┌──▼──────┐ ┌▼──────────┐
│ dns-01  │ │k8s- │ │k8s-w-01│ │docker-01│ │ (nas/...) │
│ .21     │ │cp-01│ │ .41    │ │ .51     │ │           │
│ infra   │ │.31  │ │ worker │ │app-stack│ │           │
└─────────┘ └─────┘ └────────┘ └─────────┘ └───────────┘
```

## Design Notes
- Single L3 segment `10.10.10.0/24`, IP ranges allocated by purpose (see docs/ipam.md)
- VLAN reservations: 10=mgmt, 20=lan, 30=services, 40=k8s (vmbr0 is VLAN aware)
- Docker app stack deployment is owned by the external project
  `ansible-docker-stack-deployer`; this repo only delivers standardized Linux nodes