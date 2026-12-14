---
name: vm-bootstrap
description: "Use when setting up or recovering infrastructure on an ephemeral container VM that gets replaced wholesale (only the home directory survives), or when choosing, deploying, and making rebuildable the services (monitoring probes, heartbeats, SSH tunnel, agent gateway) that run on it."
title: "易失容器型 VM 基建初始化与灾后恢复"
type: skill
tags: [infrastructure, vm-bootstrap, systemd, disaster-recovery, ephemeral-vm, cloudflare, cloudflared, tunnel, ssh]
created: 2026-09-30
updated: 2026-12-14
author: scriptsmay
status: active
---

## 目标

易失容器型 VM 是一台**随时会被整机替换的容器**：替换后 `/etc`、`/opt`、`/tmp` 全丢，只有 `/home` 保留。本技能沉淀"初始化即考虑恢复"的基建工程方法——**所有服务按"可一键重建"标准部署**，配合看门狗实现无人值守自愈。

**所有可选服务（frp / komari / uptime-kuma / Hermes Agent / CF Tunnel 等）一律按需勾选**，不是默认必备；先按下面「服务选择菜单」定范围，再动手部署。技能只固化"怎么把选中的服务做成可重建 + 可告警"，不要求把示例里的服务全套搬上去。

## 前置认知（动手前先确认）

1. **VM 会丢东西**：整机替换时 `/etc` 下自建 systemd unit、apt 源修改都会消失。
2. **出站走代理**：经 HTTP 代理出站（带认证），systemd 服务**不继承**代理环境变量，必须用 `EnvironmentFile` 注入。
3. **TLS 中间人**：出口代理对部分站点做 TLS MITM，Python（httpx）需 `SSL_CERT_FILE` 指向系统 CA 包，否则报 `CERTIFICATE_VERIFY_FAILED`。
4. **Tailscale 仅 outbound**：本机（Tailscale 分配的 `100.x.x.x` 地址）不能被 tailnet 主动连入；访问 tailnet TCP 服务走 3130 隧道代理。
5. **无 Docker**：内核限制，容器内起不来 Docker，已卸载。别装。

## 步骤

### 0. 服务选择菜单（动手前先定范围）

下面的服务**全部可选**。动手前让用户逐项确认"要 / 不要"，只部署选中的项；没选的服务**不装、不留 `.bak`、不进 `restore-infra.sh` 的 unit 列表、不配通知**。本技能附带的脚本/unit 模板是"按需取用的示例库"，不是"必须全装的清单"。

| 可选服务 | 作用 | 选中后才需要 | 不选时的影响 |
|---|---|---|---|
| **Cloudflare SSH Tunnel** | 外部 SSH 运维入口（token-only，见 §6） | 中心发放 hostname+token、`cloudflared-setup/`、`~/.cloudflared/` 凭证 | 无此入口；若也不选 frp，VM 只能从平台侧访问 |
| **frp**（`frp-relay` + `frpc`） | 另一条入站/中继通道（示例） | `references/scripts/frp-relay.py` + `frpc.toml`、两个 unit `.bak`、`<FRP_*>` 占位符 | 不留 frp unit/脚本，恢复脚本里删掉这两项 |
| **komari-agent** | 监控探针上报 | `komari-agent.service.bak`、`<KOMARI_PANEL_URL>`/`<KOMARI_AGENT_TOKEN>` | 不留探针 unit |
| **uptime-kuma**（`kuma-push` timer） | 心跳上报到 Uptime Kuma | `kuma-push.sh` + service/timer `.bak`、`<KUMA_*>` 占位符 | 不留心跳 unit/timer |
| **Hermes Agent**（`hermes-gateway`） | 消息平台网关 + cron 调度 | `hermes-gateway.service.bak`、`~/.hermes/`、出站代理 env；**QQ/TG 通知脚本依赖它的配置** | 不留网关 unit；通知脚本不可用（见 §5 的降级） |
| **demo-site** / **ops-collect** | 演示站点与 ops 状态采集/卡片（历史示例） | `demo-site.service.bak`、`ops-collect.service/timer.bak`、`ops-card.py`/`ops-collect.py`、`status.json` | 不留站点/采集 unit 与 ops 卡片 |
| **基础一键恢复**（`restore-infra.sh` + 看门狗 cron） | 把上面选中的 unit 做成可重建、可告警 | 始终建议选；按所选服务裁剪 unit 列表（§4） | 不选则无自动恢复，整机替换后需手动重建 |

> 运维入口二选一或都不选均可：CF Tunnel 与 frp/Tailscale 不是必须项。选了任一入口，才能保证整机替换后仍能从外部 SSH 进来。

### 1. 部署新 systemd 服务：必须遵守 .bak 规范

每个自建 unit 在 `/etc/systemd/system/` 落盘的同时，**必须在 `~` 下留一份 `.bak`**：

下表是**可选服务的示例对照**，只落地 §0 中勾选的那些（未勾选的行直接忽略，不建 `.bak`）：

| 服务（可选） | unit 名 | .bak 位置 |
|---|---|---|
| komari-agent | `komari-agent.service` | `~/.komari/komari-agent.service.bak` |
| kuma-push | `kuma-push.service` + `kuma-push.timer` | `~/bin/kuma-push.service.bak` 等 |
| frp-relay | `frp-relay.service` | `~/.frp/frp-relay.service.bak` |
| frpc | `frpc.service` | `~/.frp/frpc.service.bak` |
| demo-site | `demo-site.service` | `~/workspace/demo-site.service.bak` |
| hermes-gateway | `hermes-gateway.service` | `~/.hermes/hermes-gateway.service.bak` |
| ops-collect | `ops-collect.service` + `ops-collect.timer` | `~/workspace/ops-collect.service.bak` 等 |

.bak 与线上 unit 内容**必须完全一致**（`cmp` 校验），否则恢复后行为漂移。

### 2. 需要出站的服务：代理环境注入

systemd 服务看不到 shell 的代理变量，选中且需出站的服务，其 unit 里加（路径按所选服务定，非固定 `.frp`/`.hermes`）：

```ini
EnvironmentFile=<所选服务的持久家目录>/proxy.env   # 如 ~/.frp/proxy.env 或 ~/.hermes/proxy.env，600 权限
```

注意两点：

- **密码轮换陷阱**：用 `printenv` 抓到的代理密码只在当前 exec 会话有效，别 baked 进脚本长期用；`proxy.env` 里老的硬编码密码反而长期有效。
- **curl 经 systemd 连代理会 hang**（CONNECT 后卡死，exit 56）：需要访问 tailnet 的服务改走 3130 隧道代理：`curl --proxy "${https_proxy%:*}:3130"`。

### 3. Python 服务的 TLS 信任

凡选中经出口代理访问外网 HTTPS 的 Python 进程（例：选了 Hermes 时的 Telegram adapter），环境里加：

```ini
Environment=SSL_CERT_FILE=/run/hatch/egress-tls/ca-bundle.pem
```

症状对照：Telegram adapter 日志出现 `CERTIFICATE_VERIFY_FAILED: self-signed certificate in certificate chain` 即是此问题。

### 4. 维护 restore-infra.sh（幂等重建脚本）

`restore-infra.sh` 是恢复的总入口（放在持久目录，如 `<PERSIST_HOME>/workspace/`），约定：

- **`PERSIST_HOME` 必须显式设置**：指向整机替换后仍保留的目录（绝对路径）。脚本不猜这个值——登录用户的 `$HOME` 不一定保留，而以 root 运行的看门狗会把 `~` 解析成 `/root`。未设置或目录不存在时脚本输出 `WARN` 并退出
- 幂等：逐个 `cmp` 比对 unit 与 `.bak`（`.bak` 路径相对 `PERSIST_HOME`），只恢复不一致的
- 以**启动后的实际状态**为准：`systemctl start` 返回后复查 `is-active`，没起来就记为失败，而不是当作已启动
- 输出契约（看门狗按首个单词判断）：
  - `OK: ...` —— 无需动作，看门狗静默
  - `RESTORED: ...` —— 重建过，且所有选中 unit 现已健康，需通知
  - `WARN: ...` —— 有 unit 无法恢复、启用或启动，**必须告警**；行内点名失败的 unit 及原因（如 `missing backup for x`、`x did not start`）
- 重建后 `daemon-reload`；长驻服务和 timer 都 ensure `enable + active`，oneshot 服务只 ensure enable
- **unit 列表 = §0 勾选的服务**：脚本用三个清单（`SERVICES` / `TIMERS` / `ONESHOTS`）管理。新增服务时加入对应清单；**取消某服务时同步从清单移除**（连同它的 `.bak`）——脚本只处理清单内的 unit，清单里留着已不用的服务会在每次巡检时被重新拉起，等于裁剪失效
- 脚本示例里的清单是历史全量基线，不是推荐默认值；按实际勾选裁剪后，输出里的 `all N units` 数字随之变化（一个服务都不选时为 `all 0 units`）

### 5. 看门狗（宿主调度侧，跨重建存活）

cron `infra-watchdog-restore`（每 10 分钟；其他调度器可用 systemd timer / cron 替代）：

- 正常（`OK`）时静默，只写 daily log
- `RESTORED` 或 `WARN` 时按 §0 勾选的渠道通知，**不是固定三路**。`WARN` 表示有服务没恢复成功，只靠下一轮巡检不一定能自愈，必须让人看到：
  - **宿主 Agent 会话通道**：运行在本 VM 上的 AI Agent 的会话通道，默认可用
  - **QQ DM**（`~/workspace/qq-notify.py`）/ **Telegram DM**（`~/workspace/tg-notify.py`，最稳、无时间窗口限制）：**仅当选中 Hermes Agent** 时可用——这两个脚本从 `~/.hermes/` 读 bot 凭据与 recipient，没装 Hermes 就没有凭据源
  - **ops 状态卡片**（`~/workspace/ops-card.py` → `tg-notify.py --photo`）：还需额外选中 demo-site / ops-collect（卡片数据来自 `status.json`）
- **不选 Hermes（也不选 QQ/TG）时**：通知降级为只走宿主 Agent 会话通道 + 写 daily log，不要调用缺失 `~/.hermes/` 配置的 `qq-notify.py`/`tg-notify.py`（会直接报错）；也不生成 ops 卡片
- 通知渠道的裁剪必须与 §0 的选择一致，避免"通知脚本找不到凭据"的假故障

### 6. 可选：接入 Cloudflare SSH Tunnel

目标 VM 可以**选择接入** Cloudflare Tunnel 作为 SSH 入口（也可维持现有的 frp/Tailscale 方案）。接入遵循一条硬原则 + 一个明确边界：**token-only**（目标机只消费中心发放的 tunnel token，不自建隧道）+ **双恢复体系并存**（CF 隧道有自己的一键重建与外部巡检，VM 的统一恢复脚本保持独立）。

#### 6.0 决策门：先确认"接不接、找谁要 token"

- 用户要先在 Cloudflare Zero Trust 中心为这台 VM 建好一条**独立 tunnel**（推荐一机一 tunnel，不要两台共用同一 token——共享 token 会把流量随机分到各副本，无法指定连哪台；DNS/ingress 也是 tunnel 级，做不到确定性路由）、配好 Public Hostname → Service `SSH` / `localhost:22`，再把 token 带外交给目标机。
- **token 只能由中心发放**。目标机侧**严禁** `cloudflared tunnel create/delete`、`cloudflared tunnel route dns`、`cloudflared login`（放 `cert.pem`）、任何 `api.cloudflare.com` 调用或 Cloudflare 连接器/MCP/OAuth 授权。缺 token 时**停下向中心要**，不要为了满足前置条件自动申请账户级权限或自建隧道。Cloudflare 账户级 `Cloudflare Tunnel: Edit`、zone 级 `DNS: Edit` 只留在中心（发放脚本、权限契约、手工 API 步骤见姊妹技能 [`cloudflared-ssh-tunnel/references/provision-contract.md`](../cloudflared-ssh-tunnel/references/provision-contract.md)）。
- token 在目标机只放 600 权限文件（与 §检查清单一致），不进 unit、命令行、日志、聊天或仓库；泄露即由中心刷新。

#### 6.1 与现有基建共用的约束

| 现有认知 | 接到 CF Tunnel 后的对应处置 |
|---|---|
| VM 整机替换丢 `/etc`，只留 `/home` | 把 `cloudflared-ssh-tunnel/references/` 整套拷到持久家目录（如 `~/cloudflared-setup/`），token / `user.pub` / 主机密钥快照放 `$HOME/.cloudflared/`；`PERSIST_HOME`（替换后仍保留的家目录）指向它，供 `restore.sh` 与 watchdog 回退 |
| 出站走带认证 HTTP 代理、密码轮换 | `proxy.env` 只存 `http://<EGRESS_PROXY_HOST:PORT>`（纯 `host:port`，剥离 userinfo）；实测无鉴权 CONNECT 即返回 200，shim 从不发 `Proxy-Authorization`。这与 §2 的"别 baked 会话密码"一致 |
| 禁 UDP / DNS 污染 / 直连 CF edge 被墙 | 姊妹技能的四件套：`TUNNEL_TRANSPORT_PROTOCOL=http2` 强制 TCP；mount namespace 内 bind-mount 假 `/etc/hosts` 指向本地 shim；shim 经 `$HTTPS_PROXY` 做 HTTP CONNECT 到 `region1/2.v2.argotunnel.com:7844`；CONNECT 目标用域名（让代理自己的 DNS 解析，IP 字面量会被拒/超时），shim 只做字节转发、TLS 端到端 |
| systemd 服务不继承代理变量 | shim unit 用 `EnvironmentFile` 注入 `proxy.env`（600），cloudflared 本身不直连——只连本地 shim `127.0.0.1:7844` |
| 无 sudo / NoNewPrivs | SSH 用户直接设为 uid 0（root 等效），登录后即 root，**无需 sudo/su 提权**；`restore.sh` 的"root 执行"就是以此身份执行，不是要求先 `sudo` |
| 新增服务要同步恢复脚本 | 见 6.3：CF 单元的 `.bak` 与重建走自己的 `restore.sh`（不混入 `restore-infra.sh` 按 §0 勾选裁剪后的 unit 列表），巡检结果并入统一告警 |

#### 6.2 部署（在 6.0 决策门通过后）

1. 把姊妹技能 `cloudflared-ssh-tunnel/references/` 整目录拷到目标机持久家目录 `~/cloudflared-setup/`（保留 `files/` 子目录）；cloudflared `.deb` 放同目录，可选把 openssh 三个 `.deb` 放 `debs/` 离线兜底。
2. 写入持久输入：`~/.cloudflared/token`（中心发放，600）、`~/.cloudflared/user.pub`（允许登录的公钥）、`~/cloudflared-setup/ssh_user`（单行 uid-0 用户名）、`~/cloudflared-setup/proxy.env`（单行纯 `host:port`）。把部署脚本里的 `PERSIST_HOME` 占位符改成实际持久家目录。
3. 以 root 身份（即上节 uid-0 登录用户；**不是**靠 `sudo`）执行 `bash ~/cloudflared-setup/restore.sh`：8 步幂等（装 cloudflared → openssh + uid-0 用户 → 主机密钥持久化 + sshd 加固 → 装 shim/wrapper/watchdog/静态 unit → 生成 unit → 启服务 → 自检 → 完成）。缺 token 或 token 非法时会 `rc=2` 停下并提示向中心索取——这是预期行为，不要绕过。
4. 按 6.4 验收；按 6.3 纳入 VM 的恢复与告警体系。

> 关键实现细节（**不要用 `cloudflared service install`**——无配置文件会直接退出 1，用静态 unit + drop-in override；重建后删 `/run/nologin`、重建 `/run/sshd`；apt 源缺 `URIs` 行先补镜像源）：完整清单见姊妹技能 [`cloudflared-ssh-tunnel/SKILL.md`](../cloudflared-ssh-tunnel/SKILL.md)「关键实现细节 / 故障排查」。

#### 6.3 纳入 VM 的 .bak 与恢复体系

CF Tunnel 自带 `restore.sh` + 外部 `healthcheck.sh`（每 5 分钟、`HEALTHY`/`RESCUED`/`FAILED`）自救，但**不能与 VM 统一脚本相互替代**——两套恢复各自独立跑，避免一个脚本的 unit 列表漏掉对方服务或互相覆盖。按现有约定做两件事：

- **.bak 规范**：把 CF 单元（`cloudflared.service` 及其 `cloudflared.service.d/override.conf`、`cloudflared-edge-shim.service`、`cloudflared-watchdog.service`、`cloudflared-watchdog.timer`）的线上文件同步备份到持久家目录 `~/.cloudflared/unit-baks/`，用 `cmp` 校验一致；替换后由 CF 的 `restore.sh` 负责重建。
- **统一巡检接线**：在 `infra-watchdog-restore` cron 里加一条调用 `~/cloudflared-setup/healthcheck.sh`，把 `RESCUED`/`FAILED` 并入 §5 的告警——渠道按 §0 勾选（宿主 Agent 会话通道始终可用；QQ/TG 仅在选中 Hermes 时接），不要假设一定有三路通知。由于该 cron 在宿主调度侧、跨重建存活，CF 的外部巡检落在同一调度器上即可，无需另起定时器。

> 注意与 §4 的区别：`restore-infra.sh` 只管它列表里**按 §0 勾选裁剪后**的 unit；CF 单元的重建交给自己的 `restore.sh`。**不要**把 CF unit 加进 `restore-infra.sh` 的列表却不同步 `.bak`/`proxy.env`/token 的持久副本——那样只能恢复 unit 文件，恢复不了隧道凭证，反而制造"unit active 但隧道不通"的假象。

#### 6.4 验收（隧道真通，而非 unit active）

```bash
# 三个 CF 相关 unit 应 active
systemctl is-active cloudflared cloudflared-edge-shim ssh

# 注册两条连接、protocol=http2
journalctl -u cloudflared --since '2 min ago' | grep 'Registered tunnel connection'
# metrics 期望 ha_connections=2（不是 0）
curl -s http://127.0.0.1:20241/metrics | grep '^cloudflared_tunnel_ha_connections'

# 端到端：期望 HTTP/1.1 101 + SSH-2.0- banner
HTTPS_PROXY="http://<EGRESS_PROXY_HOST:PORT>" python3 ~/cloudflared-setup/ws_ssh_e2e.py <PUBLIC_HOSTNAME>
```

客户端 `~/.ssh/config`：

```ini
Host <ALIAS>
    HostName <PUBLIC_HOSTNAME>
    User <SSH_USER>
    ProxyCommand cloudflared access ssh --hostname %h
```

首次连接核对主机密钥指纹（已快照到 `~/.cloudflared/ssh_host_keys/`，重建后不变）；出现 `REMOTE HOST IDENTIFICATION HAS CHANGED` 时先 `ssh-keygen -R <PUBLIC_HOSTNAME>` 再连。

## 附属物

本技能附带可直接部署的脚本与 unit 模板（均已脱敏，`<PLACEHOLDER>` 需按实际环境填写）。**按 §0 勾选的服务取用，不必全装**；括号标出所属可选服务：

- `references/scripts/restore-infra.sh` —— 幂等重建脚本（基础，无密钥）。部署前必须做两处适配：把 `PERSIST_HOME` 设为替换后保留的目录，并按勾选裁剪 `SERVICES` / `TIMERS` / `ONESHOTS` 三个清单；输出 `OK` / `RESTORED` / `WARN`（见 §4）
- `references/scripts/kuma-push.sh` —— Kuma 心跳推送（选 uptime-kuma；`<KUMA_PUSH_TOKEN>`、`<KUMA_BASE_URL>` 待填）
- `references/scripts/frp-relay.py` + `frpc.toml` —— frp 中继与客户端配置（选 frp；`<FRPS_HOST>`、`<FRPS_PORT>`、`<FRP_AUTH_TOKEN>` 待填）
- `references/scripts/qq-notify.py` / `tg-notify.py` —— QQ/Telegram 通知脚本（选 Hermes Agent 才可用：从 `~/.hermes/` 配置读密钥，无硬编码）
- `references/scripts/ops-collect.py` / `ops-card.py` —— ops 面板数据采集与状态卡片生成（选 demo-site / ops-collect）
- `references/systemd-units/` —— 各服务的 unit/timer `.bak` 模板（历史全量示例；按勾选取用，未选服务的模板不落盘；`komari-agent.service.bak` 的 `<KOMARI_PANEL_URL>`、`<KOMARI_AGENT_TOKEN>` 待填）
- **可选 CF Tunnel**：完整实现（脚本、`files/` 模板、发放契约、端到端验证脚本）在姊妹技能 [`cloudflared-ssh-tunnel`](../cloudflared-ssh-tunnel/SKILL.md)，不在本目录复制——其中 `PERSIST_HOME`、`PUBLIC_HOSTNAME`、`TUNNEL_TOKEN`、`EGRESS_PROXY_HOST:PORT`、`SSH_USER` 等 `<PLACEHOLDER>` 需按环境填写，token 只放 600 文件

新 VM 重建流程：**先按 §0 勾选服务** → 只复制选中项的脚本到持久目录 → 填写占位符与 `PERSIST_HOME` → 按 `.bak` 规范部署选中 unit → 跑 `restore-infra.sh` 验证幂等。

## 检查清单

- [ ] 已让用户按 §0 逐项勾选服务，未选服务**不装、不留 `.bak`、不在恢复列表、不配通知**
- [ ] 新增/修改 unit 后，选中服务的 .bak 已同步（`cmp` 无差异）
- [ ] `restore-infra.sh` 的 unit 列表**等于勾选集合**：含新增项、已移除项已删去（不会把取消的服务重新拉起）
- [ ] 看门狗通知渠道与勾选一致：未选 Hermes 时不调用 `qq-notify.py`/`tg-notify.py`、不生成 ops 卡片
- [ ] 需要代理的服务有 `EnvironmentFile`（600 权限）
- [ ] 选中的 Python 出站服务配了 `SSL_CERT_FILE`
- [ ] `restore-infra.sh` 的 `PERSIST_HOME` 已设为替换后仍保留的目录（不是照抄模板里的示例路径）
- [ ] 在测试环境（或模拟删除 unit）跑过一次 `restore-infra.sh`：第一次输出 `RESTORED` 且选中服务恢复，紧接着再跑一次输出 `OK`
- [ ] 人为让一个选中服务启动失败，确认脚本输出 `WARN` 并点名该 unit（验证看门狗不会对故障静默）
- [ ] 密钥类（token/密码/secret）只在 600 文件里，不进文档不进 git
- [ ] **（接入 CF Tunnel 时）** `PUBLIC_HOSTNAME` 与 tunnel token 由中心发放；目标机没有任何 Cloudflare API / 连接器 / `cloudflared login` 自建痕迹
- [ ] **（接入 CF Tunnel 时）** `PERSIST_HOME` 指向替换后保留的家目录，token / `user.pub` / 主机密钥快照有持久副本
- [ ] **（接入 CF Tunnel 时）** `proxy.env` 为纯 `host:port`、无鉴权；`ha_connections == 2`、`Registered tunnel connection` × 2、`protocol=http2`
- [ ] **（接入 CF Tunnel 时）** CF 单元有 `.bak` 且其重建由 `restore.sh` + 外部 `healthcheck.sh` 接管，`RESCUED`/`FAILED` 已并入通知

## 经验教训

从多次整机替换的实战中沉淀，供复用时对照：

- **整机替换必丢 `/etc`**：自建 unit 与 apt 源修改都会消失，`.bak` 规范因此确立；`restore-infra.sh` 的幂等性用"模拟删除 unit"验证过。
- **看门狗自动恢复有效**：实测删 unit 后由 cron 看门狗重建并通知，恢复机制可用；通知渠道按勾选裁剪，别假设默认全开。
- **`curl` 经 systemd 走出口代理会 hang**：心跳推送类服务曾因此静默失败数小时，改走隧道代理解决。
- **出口代理的 TLS 中间人**：Python 出站进程需 `SSL_CERT_FILE` 指向系统 CA 包，否则 HTTPS 校验失败。
- **代理密码 per-session 轮换**：别把刚抓到的会话密码写进长期脚本；`proxy.env` 里过期的硬编码凭据反而长期"有效"却误导排查。
- **CF Tunnel 接入**：常见做法是"一机一独立 tunnel + token-only"作为 SSH 入口（免 UDP、抗 DNS 污染、走无鉴权 CONNECT shim 过出口代理）；本技能只负责把隧道纳入 `.bak`/恢复/告警体系，完整部署与自救流程见姊妹技能 [`cloudflared-ssh-tunnel`](../cloudflared-ssh-tunnel/SKILL.md)。
