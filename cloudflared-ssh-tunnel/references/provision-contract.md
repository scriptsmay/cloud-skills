# 中心侧发放契约 / Provisioning contract

本技能在目标机上**只使用 tunnel token**。隧道、Public Hostname、DNS 全部由中心预建；目标机 agent 不持有任何 Cloudflare 账户级凭据。

## 凭据分工

| 凭据 | 谁持有 | 权限 | 用途 |
|---|---|---|---|
| tunnel token | 目标机（0600 文件） | 仅能连接**指定的那一条**隧道 | `cloudflared tunnel run --token-file` |
| Cloudflare API token | **仅中心** | Account → `Cloudflare Tunnel: Edit`；Zone（目标域名）→ `DNS: Edit` | 建/删隧道、写 ingress、建 CNAME |
| `cert.pem` | **仅中心**（如使用 `cloudflared tunnel create`） | 账户级 | 本地 CLI 建隧道/路由 DNS |
| Access service token | 请求方 | 仅能穿过指定 Access 应用 | 不参与建隧道 |

- `Cloudflare Tunnel: Edit` 是**账户级**（可建/删账户下任意隧道），不要下发给目标机或每个 agent。
- `DNS: Edit` 是 **zone 级**，同样只留在中心。
- tunnel token 是 bearer 凭证：拿到的人可以起副本加入该隧道。只放 0600 文件，不进 unit、日志、聊天；泄露即刷新。

## 中心步骤（每台目标机一次）

1. 建隧道：`cloudflared tunnel create <name>`（或 API `POST /accounts/{account_id}/cfd_tunnel`）；**记录 UUID，不靠名字认隧道**。
2. 配 Public Hostname：`<PUBLIC_HOSTNAME>` → Service Type `SSH` / URL `localhost:22`（Dashboard，或 `PUT /accounts/{account_id}/cfd_tunnel/{tunnel_id}/configurations` 写 ingress）。
3. 建 DNS：`<PUBLIC_HOSTNAME>` CNAME `<tunnel-uuid>.cfargotunnel.com`（proxied）。Dashboard 配 Public Hostname 时通常自动建；否则用 zone DNS API 手动建。
4. 取 token：Dashboard 复制，或 `GET /accounts/{account_id}/cfd_tunnel/{tunnel_id}/token`。
5. 通过安全通道把 token 放到目标机 `~/.cloudflared/token`（0600），并把 `PUBLIC_HOSTNAME` 告知目标机 agent。
6. 目标机按 SKILL.md 部署；验证 `ha_connections` 与 SSH banner。
7. 下线：删除隧道或刷新 token（刷新会使旧 token 立即失效）；清理 DNS 记录。

## 目标机上禁止

- ❌ `cloudflared tunnel create/delete`、`cloudflared tunnel route dns`
- ❌ `cloudflared login` / 放置 `cert.pem`
- ❌ 任何 `api.cloudflare.com` 调用、Cloudflare 连接器/MCP/OAuth 授权
- ❌ 把 token 写进 unit、命令行参数、日志或仓库

缺 token 时的正确行为：**停下并向中心索取**，不要自建隧道。

## 轮换与止损

- 目标机疑似泄露：在中心刷新该隧道 token（旧 token 立即失效），把新 token 重新放到 0600 文件并重跑 `restore.sh`。
- 目标机销毁：删除隧道（或保留 token 失效状态），删除对应 DNS 记录；不要把同名隧道直接复用给另一台机器（同名不同 UUID 的坑）。
- 中心 API token 疑似泄露：立即在 Cloudflare 控制台 roll，缩小 scope 到所需 account/zone。
