# cloud-skills

可公开复用的云服务器 / AI 助手运维技能目录。

A public catalog of reusable skills for cloud servers and AI-agent ops.

每个技能独立一个目录，包含 `SKILL.md` 方法文档，以及可直接部署的脚本与配置模板（`references/`）。
Each skill lives in its own directory: a `SKILL.md` playbook plus deployable scripts and config templates under `references/`.

## 技能索引 / Skills

| 技能 | 说明 |
|---|---|
| [vm-bootstrap](vm-bootstrap/) | 易失容器型 VM（整机替换只保留 `/home`）的基建初始化与灾后恢复：`.bak` unit 规范、出站代理与 TLS MITM 处理、幂等 `restore-infra.sh`、看门狗与多通道告警；frp / komari / uptime-kuma / Hermes / CF Tunnel 均为可选服务按需勾选，完整 CF Tunnel 实现见 [cloudflared-ssh-tunnel](cloudflared-ssh-tunnel/) |
| [free-model-probe](free-model-probe/) | 免费推理模型三层可用性探测：动态发现、价格校验、真实推理；目录≠可用，告警只在默认模型失效时触发 |
| [cloudflared-ssh-tunnel](cloudflared-ssh-tunnel/) | 敌对沙箱网络中的 Cloudflare Tunnel SSH 入口：强制 TCP 传输、DNS 污染绕过、出站代理穿越、无 sudo 可用，整机替换后一键重建 + 内外两层自救 |
| [easyimage-upload](easyimage-upload/) | EasyImage 自建图床 API 上传取直链：`image` 字段名 / token 表单传递契约、204/202/400 错误码对照、curl 与 Python 双路径、`thumb.php` 按需派生展示尺寸（1080 卡片图 / 3:4 缩略图）、凭据安全（token 不落盘、删除链接默认脱敏）与 Agent 执行约定 |
| [komari-agent-auto-discovery](komari-agent-auto-discovery/) | Komari agent 自动发现接管：凭一个主服务级密钥 self-register 到已有面板，不逐台发 token；官方安装脚本 / systemd 模板、密钥走 EnvironmentFile、验收与故障排查 |
| [cueim-cloud-pc-bootstrap](cueim-cloud-pc-bootstrap/) | Cue.im Linux 云电脑开荒：交互收集必要字段，接入 CFSM 与 Cloudflare SSH Tunnel，并设置 30 分钟唤醒后自愈检查 |
| [weibo-qr-login](weibo-qr-login/) | 云端 Linux 容器上微博扫码登录：Playwright + 系统 Chromium 持久化 profile、二维码 10 分钟时效与防缓存发码、一次性扫码成功确认；凭据与日志不出本机 |
| [weibo-video-post](weibo-video-post/) | 云端 Linux 容器上发视频微博：保存的会话发单条视频、等上传完成再点发送、个人主页核验链接；凭据与日志不出本机 |
| [narrated-story-video](narrated-story-video/) | 朗读音频 + 原文 → 逐句同步硬字幕视频（全本地零云端 ASR；支持中/英文及两级 DP 句级配对双语字幕、横/竖屏与插画模糊画框、12s 亚像素梦幻微光层、`ffprobe` 可选兜底） |
| [urnetwork-residential-proxy](urnetwork-residential-proxy/) | URnetwork 住宅代理全流程：账号注册与 API 鉴权、单槽位节点固定、出口 IP 稳定性/ip-api/Scamalytics/测速验收、3x-ui 托管与数据库写客户端、Quantumult X 格式转换、掉线巡检与重固定 |
| [remote-cdp-browser](remote-cdp-browser/) | 远端 Linux 常驻有头 Chromium 跨机自动化与人工接管：XFCE + TigerVNC + noVNC（含 ARM64 非 Snap Chromium 与 Ubuntu 24.04 AppArmor 沙箱）、回环 CDP 经 SSH 隧道转发、`agent-browser` / Playwright / MCP 接入与登录/验证码/付款人工接管护栏 |

## 使用 / Usage

1. 按目录阅读 `SKILL.md`，先理解前置认知与检查清单。
2. 把 `references/` 下脚本 / 模板里的 `<PLACEHOLDER>` 按自己的环境填写（密钥只放 600 权限的本地文件，不进仓库）。
3. 按文档步骤部署，用检查清单验收。

## 贡献 / Contributing

- 新技能单独一个目录，保持 `SKILL.md` + `references/` 结构。
- **不要提交任何个人信息**：密钥、token、密码、IP 地址、域名、账号 ID 等一律用 `<PLACEHOLDER>` 占位。
- 文档只写技术中立内容，不写事故叙事与个人上下文。

## License

MIT — see [LICENSE](LICENSE).
