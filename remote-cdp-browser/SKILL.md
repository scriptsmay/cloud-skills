---
name: "remote-cdp-browser"
title: "Remote Persistent Chromium over SSH-Tunneled CDP + noVNC Human Handoff"
description: "需要跨机器复用远端 Linux 主机上的持久化有头 Chromium、执行浏览器自动化并支持 noVNC 人工接管（登录/2FA/验证码/付款）时，经 SSH 端口转发连接远端 CDP 并按安全护栏协作。"
type: skill
tags: [browser, chromium, cdp, playwright, agent-browser, novnc, ssh-tunnel, human-in-the-loop]
created: 2026-12-31
updated: 2026-12-31
author: scriptsmay
status: active
---

# Remote Persistent Chromium over SSH-Tunneled CDP + noVNC Human Handoff

在远端 Linux 主机（支持 x86_64 与 ARM64）运行常驻虚拟桌面（XFCE + TigerVNC + noVNC）与持久化有头 Chromium（CDP 仅绑定回环 `127.0.0.1:9222`），其他机器上的 AI Agent 或脚本通过 SSH 本地端口转发接入，实现「登录态持久化 + 跨机器自动化 + 随时浏览器人工接管」。

Drive a persistent, headed Chromium instance running on a remote Linux host (inside XFCE + TigerVNC + noVNC) from any peer machine over an SSH-tunneled Chrome DevTools Protocol (CDP) port, with instant web-based human takeover for login, 2FA, CAPTCHA, and payment gates.

> **本技能不含任何真实主机、IP、域名、账号与密码。** 所有示例地址与路径均为 `<PLACEHOLDER>`；VNC 密码、HTTP Basic Auth 凭据与浏览器 Profile 仅保存在各自机器的受限目录（权限 `600`），**严禁写入仓库、提示词或共享日志**。
> This skill contains no real hosts, IPs, domains, accounts, or passwords. Keep all credentials and browser profiles local (`0600`) and never commit them.

## 适用场景与触发条件（WHEN）

- **触发场景**：
  - 需要从其他机器（开发机、容器、同网节点）驱动远端一台长期在线的持久化 Chromium，复用已登录 Cookie 与扩展；
  - 目标站点在中途需要人工登录、扫码、短信/邮箱验证码、滑块/人机验证或付款确认，希望 Agent 暂停后由人通过浏览器（noVNC）直接接管同一窗口，完成后继续自动化；
  - 不希望将无鉴权的 Chrome DevTools Protocol（`9222`）端口暴露到公网或共享局域网。
- **典型请求**：
  - 「用远端那台持久化浏览器打开某个站点帮我操作，遇到验证码或登录叫我接管。」
  - 「把远端 Linux 机器的常驻 Chromium 接给本地 Playwright / `agent-browser` / MCP 用。」
- **不适用情形**：
  - 只需无状态无头页面抓取/截图且无需登录态或人工接管：直接用无头服务（如 Browserless）或本地无头 Playwright 更轻。
  - 只需操作当前本机浏览器或本地桌面应用：直接用本机 `agent-browser` CLI。
  - 需要在无 GPU 软渲染主机上 24 小时高频播放/解码高清视频流。

## 目标、输入与输出（WHAT）

- **目标**：通过 SSH 本地转发安全连通远端常驻 Chromium 的回环 CDP 端口，在不干扰已有标签页的前提下复用持久化登录态完成页面任务，并在遇到敏感门禁时规范交接给人工。
- **必需输入**（通过环境变量或提示词注入，不硬编码）：
  - `REMOTE_SSH_HOST`：可免密 SSH 登录的远端主机别名或 `user@<REMOTE_HOST>`；
  - `REMOTE_HANDOFF_URL`：远端 noVNC 网页入口（如 `https://desk.example.com/`），供人工接管；
  - 目标页面 URL 与操作要求。
- **可选输入 / 默认值**：
  - `REMOTE_CDP_PORT`：远端回环 CDP 端口，默认 `9222`；
  - `LOCAL_CDP_PORT`：本地 SSH 转发端口，默认 `19222`；
  - 驱动方式：CLI 交互探索优先 `agent-browser --cdp <port>`；可复用脚本优先 Playwright `connect_over_cdp`；对话零代码操控可选 `@playwright/mcp` / `chrome-devtools-mcp`。
- **输出形式**：任务结果（提取数据、截图路径或操作确认）；若命中人工接管门禁，输出清晰的当前步骤说明与 `${REMOTE_HANDOFF_URL}`。
- **验收标准**：
  - `http://127.0.0.1:${LOCAL_CDP_PORT}/json/version` 返回 `200` 且包含 `webSocketDebuggerUrl`；
  - 全程复用 `browser.contexts[0]` 持久化登录态；
  - 结束时仅关闭本次任务新建的标签页，原有标签页与远端 Chromium 进程保持健康运行。

## 执行流程（HOW）

### 1. 远端主机部署参考（首次建机用）

若远端 Linux 主机尚未部署常驻桌面与持久化 Chromium，可按 `references/` 中的通用模板搭建：

- [references/host-setup.md](references/host-setup.md)：安装 XFCE + TigerVNC + noVNC + 非 Snap Chromium（含 ARM64 方案与 Ubuntu 24.04 AppArmor `userns` 沙箱放行）、`systemd --user` 常驻单元与 Nginx HTTPS Basic Auth + WebSocket 反代模板；
- [references/start-vnc.sh](references/start-vnc.sh)：启动固定 `DISPLAY=:1` 的常驻 TigerVNC（推荐默认 `1280x800`，关闭合成器与屏保）；
- [references/start-chromium.sh](references/start-chromium.sh)：启动带持久化 `--user-data-dir` 与回环 `--remote-debugging-address=127.0.0.1 --remote-debugging-port=9222` 的 Chromium；
- [references/healthcheck.sh](references/healthcheck.sh)：一键核对三项 systemd 用户单元、监听端口、noVNC、CDP 与内存/Swap/CPU 水位。

### 2. 建立或复用 SSH CDP 隧道（客户端侧）

远端 Chromium 的 `9222` 端口始终只绑定 `127.0.0.1`，从其他机器接入前先确认转发通道：

```bash
REMOTE_SSH_HOST="${REMOTE_SSH_HOST:?set REMOTE_SSH_HOST}"
LOCAL_CDP_PORT="${LOCAL_CDP_PORT:-19222}"
REMOTE_CDP_PORT="${REMOTE_CDP_PORT:-9222}"

# 1. 先探测本地转发端口是否已可用
if ! curl -fsS --max-time 3 "http://127.0.0.1:${LOCAL_CDP_PORT}/json/version" >/dev/null 2>&1; then
  # 2. 未通则后台建立保活 SSH 本地转发
  ssh -fN \
    -o ExitOnForwardFailure=yes \
    -o ServerAliveInterval=30 \
    -L "${LOCAL_CDP_PORT}:127.0.0.1:${REMOTE_CDP_PORT}" \
    "${REMOTE_SSH_HOST}"
fi

# 3. 验收 CDP 握手
curl -fsS --max-time 5 "http://127.0.0.1:${LOCAL_CDP_PORT}/json/version"
```

> 若直接在远端主机本机运行，跳过 SSH 隧道，直接连接 `http://127.0.0.1:${REMOTE_CDP_PORT}`。

### 3. 选择客户端驱动方式

**方式 A：`agent-browser` CLI（交互式探索首选，无需写代码）**

```bash
agent-browser --cdp "${LOCAL_CDP_PORT}" open "https://example.com"
agent-browser --cdp "${LOCAL_CDP_PORT}" snapshot -i
agent-browser --cdp "${LOCAL_CDP_PORT}" click @e1
agent-browser --cdp "${LOCAL_CDP_PORT}" screenshot /tmp/remote-page.png
```

**方式 B：Playwright Python（脚本/重复任务首选）**

```python
import asyncio
import os
from playwright.async_api import async_playwright

CDP_URL = os.environ.get("REMOTE_CDP_URL", "http://127.0.0.1:19222")

async def main():
    async with async_playwright() as p:
        browser = await p.chromium.connect_over_cdp(CDP_URL)
        # 必须取默认 contexts[0] 以复用持久化 Profile 登录态，切勿调用 new_context()
        context = browser.contexts[0]
        page = await context.new_page()
        try:
            await page.goto("https://example.com", wait_until="domcontentloaded", timeout=30000)
            print("Title:", await page.title())
        finally:
            # 仅关闭本次新建的标签页；绝不关闭已有标签页或终止远端浏览器
            await page.close()

asyncio.run(main())
```

**方式 C：MCP 零代码直连（配置于客户端 `mcp.json`）**

```json
{
  "mcpServers": {
    "remote-cdp-browser": {
      "command": "npx",
      "args": ["-y", "@playwright/mcp@latest", "--cdp-endpoint", "http://127.0.0.1:19222"]
    }
  }
}
```

### 4. 人工接管协议（Human-in-the-Loop）

遇到以下任一门禁时，Agent **必须立即停止点击、输入与重试**：

1. 账号密码登录、扫码登录、短信/邮箱 OTP 或 2FA 验证；
2. 滑块、图形验证码、reCAPTCHA、hCaptcha、Cloudflare Turnstile 等人机挑战；
3. 支付、绑卡、下单购买、转账或不可逆删除确认。

暂停后向用户输出简短交接说明：
- 写明当前停在哪个页面、需要人工完成什么动作；
- 提供接管入口 `${REMOTE_HANDOFF_URL}`（桌面里就是同一个 Chromium 窗口，用户自行从密码管理器登录）；
- 保持该标签页打开且在人工操作期间不发送任何并发输入；
- 收到用户确认「已完成/继续」后，再重新读取页面状态继续执行。

### 5. 收尾清理

1. 仅关闭本次自动化新建的标签页（`page.close()`）；
2. 确认无后台脚本残留向 CDP 发送指令；
3. 临时建立的 SSH 转发可按需保留复用或关闭。

## 参考范例（REFERENCE）

- **跨机器给其他 Agent 的通用提示词模板**：

```text
本次浏览器操作请使用远端常驻持久化 Chromium（保留登录态，支持人工接管）：
- SSH 主机：<REMOTE_SSH_HOST>
- 远端接管地址：<REMOTE_HANDOFF_URL>

执行要求：
1. 先探测 http://127.0.0.1:19222/json/version；未通则先执行 ssh -fN -o ExitOnForwardFailure=yes -o ServerAliveInterval=30 -L 19222:127.0.0.1:9222 <REMOTE_SSH_HOST>。
2. 使用 agent-browser --cdp 19222 或 Playwright connect_over_cdp("http://127.0.0.1:19222") 连接，复用 browser.contexts[0] 的持久化登录态，在新建标签页中操作，不关闭已有标签页、不终止浏览器进程。
3. 遇到登录、验证码、2FA、风控挑战或支付确认页时立即暂停，保留标签页并提示我打开 <REMOTE_HANDOFF_URL> 人工接管，等我确认后再继续。
4. 任务完成后仅关闭你自己新建的标签页。
```

- **值得沿用**：CDP 严守 `127.0.0.1` + SSH 转发；Ubuntu 24.04 用专用 AppArmor 规则放行 `userns` 而非 `--no-sandbox`；noVNC 默认使用 `resize=scale&quality=3&compression=6` 提升高延迟链路体感。
- **应避免**：将 `9222` 监听在 `0.0.0.0`；在脚本里调用 `browser.new_context()` 丢失持久化登录态；在跨国高延迟链路使用 `resize=remote` 导致分辨率被大屏撑爆。

## 能力边界与安全约束（LIMITS）

- **不得**将无鉴权的 CDP 端口（`9222`）暴露到公网或 `0.0.0.0`。
- **不得**绕过或破解 CAPTCHA / 反爬人机验证，也不得代填密码、银行卡或触发付费操作。
- **不得**将 VNC 密码、HTTP Basic Auth 密码或站点凭据写入代码仓库、提示词模板或公开日志。
- **不得**关闭非本次任务创建的标签页，或在未获授权时重启/终止远端共享浏览器服务。
- 同一时刻只允许一个操作者（Agent 或人类）控制前台交互页面；人工接管期间严禁并发点击。

## 执行后检查清单

- [ ] CDP `/json/version` 已返回 `200` 且确认连向目标远端浏览器。
- [ ] 已复用 `browser.contexts[0]` 持久化会话，未误开空白隔离 context。
- [ ] 敏感门禁（登录 / 验证码 / 支付）均已暂停并交由用户经 `${REMOTE_HANDOFF_URL}` 人工接管。
- [ ] 仅关闭本次任务新建的标签页，未破坏原有挂机页面与常驻进程。
