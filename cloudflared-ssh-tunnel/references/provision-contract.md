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

## 一键脚本（推荐）

[`scripts/provision-slot.sh`](../scripts/provision-slot.sh) 在中心完成「建 tunnel → 写 ingress → 建 DNS → 取 token → 落 0600 文件」，只在中心运行，**不要拷到目标机**。

```bash
export CF_ACCOUNT_ID=<account-id>
export CF_API_TOKEN=<token>        # 或 CF_API_TOKEN_FILE=<0600 文件>

# 先验权限（不创建任何资源）
scripts/provision-slot.sh check --base sbx.maye7.com

# 演练（默认 dry-run，只打印计划）
scripts/provision-slot.sh create --slot sbx-test --base sbx.maye7.com

# 真正执行
scripts/provision-slot.sh create --slot sbx-test --base sbx.maye7.com --apply

# 其他形态
scripts/provision-slot.sh create --slot sbx-test --mode direct \
  --services web:8080,api:3000 --base sbx.maye7.com --apply
scripts/provision-slot.sh create --slot lon-01 --mode proxy \
  --proxy-port 8080 --base sbx.maye7.com --apply

# 重新领取 token / 查看清单 / 回收
scripts/provision-slot.sh token  --slot sbx-test
scripts/provision-slot.sh list
scripts/provision-slot.sh delete --slot sbx-test          # 演练
scripts/provision-slot.sh delete --slot sbx-test --yes    # 真删
```

- **权限**：`Account → Cloudflare Tunnel: Edit`；`Zone → DNS: Edit`（zone 查询还需 `Zone: Read`，或传 `--zone-id`）。
- **默认值**：`--base sbx.example.com`（可改）；ssh 模式 hostname `<slot>.<base>`、回源 `ssh://localhost:22`；直接模式 `<service>.<slot>.<base>`；proxy 模式 `*.<slot>.<base> → http://localhost:8080`。
- **产出**：token 在 `<state-dir>/tokens/<slot>.token`（0600），清单在 `<state-dir>/slots/<slot>.json`（含 tunnel UUID、hostnames，不含 token）；默认 state-dir 为 `~/.cloudflared/central`。
- **幂等**：同名 tunnel 默认报错，加 `--reuse` 复用并补齐 ingress/DNS/token；DNS 已指向本 tunnel 时跳过，指向别处需显式 `--update-dns`。
- **删除**：只删本槽位 tunnel 与指向它的 CNAME，不碰其他隧道。

## 手工步骤（没有脚本时）

1. 建隧道：`POST /accounts/{account_id}/cfd_tunnel`，body `{"name":"<name>","config_src":"cloudflare"}`；响应**不含 token**，记下 `result.id`（UUID）。**认 UUID 不认名字**。
2. 配 ingress：`PUT /accounts/{account_id}/cfd_tunnel/{tunnel_id}/configurations`，body `{"config":{"ingress":[{"hostname":"<PUBLIC_HOSTNAME>","service":"ssh://localhost:22"},{"service":"http_status:404"}]}}`。
3. 建 DNS：`POST /zones/{zone_id}/dns_records`，body `{"type":"CNAME","name":"<PUBLIC_HOSTNAME>","content":"<tunnel-uuid>.cfargotunnel.com","proxied":true,"ttl":1}`。
4. 取 token：`GET /accounts/{account_id}/cfd_tunnel/{tunnel_id}/token`，`result` 就是 token 字符串。
5. 通过安全通道把 token 放到目标机 `~/.cloudflared/token`（0600），并把 `PUBLIC_HOSTNAME` 告知目标机 agent。
6. 目标机按 SKILL.md 部署；验证 `ha_connections` 与 SSH banner。
7. 下线：`DELETE /accounts/{account_id}/cfd_tunnel/{tunnel_id}`，并删除指向 `<tunnel-uuid>.cfargotunnel.com` 的 CNAME。重建隧道会得到新 UUID/新 token，DNS 必须同步改。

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
