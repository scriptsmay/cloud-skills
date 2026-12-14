#!/usr/bin/env bash
# 中心侧发放脚本 / Central-side provisioning for one sandbox slot.
#
# 在中心（持有账户级 API token）运行，为单个槽位完成：
#   建 tunnel -> 写 ingress -> 建 DNS CNAME -> 取 tunnel token -> 落 0600 文件
# 目标机永远拿不到 API token；它只需要领到 token 文件和一个 hostname。
#
# 作用范围：只动本脚本创建的 tunnel 与指向它的 DNS 记录；不碰其他隧道。
#
# 用法 / Usage:
#   provision-slot.sh check
#   provision-slot.sh create --slot sbx-test [--mode ssh|direct|proxy] [--apply]
#   provision-slot.sh token  --slot sbx-test
#   provision-slot.sh list
#   provision-slot.sh delete --slot sbx-test [--yes]
#
# 认证（环境变量，避免出现在命令行/进程列表）:
#   CF_ACCOUNT_ID         账户 ID
#   CF_API_TOKEN          API token；或 CF_API_TOKEN_FILE 指向 0600 文件
#   最小权限：
#     Account -> Cloudflare Tunnel: Edit
#     Zone    -> DNS: Edit（以及 Zone: Read；或显式传 --zone-id）
#
# 常用参数:
#   --base <domain>       槽位挂载域，默认 sbx.example.com
#                         Free 套餐请直接用 zone（如 maye7.com），否则主机名是二层，
#                         Universal SSL 的 *.zone 不覆盖，edge 会 TLS handshake failure
#   --zone <zone>          DNS zone，默认从 --base 去掉最左一段
#   --zone-id <id>         已知 zone id 时跳过 zone 查询（token 无 Zone:Read 也能用）
#   --hostname <fqdn>      ssh/proxy 模式下覆盖默认 hostname
#   --services a:8080,b:3000   direct 模式的 服务名:端口 列表
#   --proxy-port <port>    proxy 模式回源端口，默认 8080
#   --origin <host:port>   ssh 模式回源地址，默认 localhost:22
#   --state-dir <dir>      本地清单与 token 目录，默认 ~/.cloudflared/central
#   --reuse                同名 tunnel 已存在时复用它（补齐 ingress/DNS/token）
#   --update-dns           同名 DNS 记录指向别处时改为指向本 tunnel
#   --allow-deep-hostname  跳过证书层级检查（已签 Advanced Certificate / Total TLS）
#   --apply                真正执行；create/delete 默认只演练（dry-run）
#   --yes                  delete 的确认开关
#
# 依赖: bash, curl, jq

set -euo pipefail
umask 077

# 自动加载同目录 .env（本地未跟踪文件；可用 CF_ENV_FILE 指定别的路径）
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="${CF_ENV_FILE:-$SCRIPT_DIR/.env}"
if [ -f "$ENV_FILE" ]; then
  set -a
  # shellcheck disable=SC1090
  . "$ENV_FILE"
  set +a
fi

API_BASE="${CF_API_BASE:-https://api.cloudflare.com/client/v4}"
STATE_DIR="${CF_STATE_DIR:-$HOME/.cloudflared/central}"
DEFAULT_BASE="${CF_DEFAULT_BASE:-sbx.example.com}"

usage() {
  cat <<'EOF'
用法:
  provision-slot.sh check [--base <domain>] [--zone <zone> | --zone-id <id>]
  provision-slot.sh create --slot <slug> [--mode ssh|direct|proxy] [--apply]
  provision-slot.sh token --slot <slug>
  provision-slot.sh list
  provision-slot.sh delete --slot <slug> [--yes]

认证（环境变量，避免出现在命令行；同目录 .env 会自动加载）:
  CF_ACCOUNT_ID         账户 ID
  CF_API_TOKEN          API token；或 CF_API_TOKEN_FILE 指向 0600 文件
  最小权限: Account -> Cloudflare Tunnel: Edit
            Zone    -> DNS: Edit（zone 查询还需 Zone: Read，或传 --zone-id）

常用参数:
  --base <domain>        槽位挂载域（默认 sbx.example.com；Free 套餐建议直接用 zone，
                         如 maye7.com，主机名才是单层、被 *.zone 证书覆盖）
  --zone <zone>          DNS zone（默认从 --base 去掉最左一段）
  --zone-id <id>         已知 zone id，跳过查询
  --hostname <fqdn>      ssh/proxy 模式覆盖默认 hostname
  --services a:8080,b:3000   direct 模式的 服务名:端口 列表
  --proxy-port <port>    proxy 模式回源端口（默认 8080）
  --origin <host:port>   ssh 模式回源地址（默认 localhost:22）
  --tunnel-name <name>   自定义 tunnel 名（默认同 slot）
  --state-dir <dir>      清单/token 目录（默认 ~/.cloudflared/central）
  --reuse                同名 tunnel 已存在时复用它
  --update-dns           同名 DNS 指向别处时改写
  --allow-deep-hostname  跳过证书层级检查（已签 Advanced Certificate / Total TLS 时用）
  --apply                create/delete 真正执行（默认 dry-run）
  --yes                  delete 的确认开关

依赖: bash, curl, jq
EOF
}

CMD="${1:-}"
[ -n "$CMD" ] || { usage >&2; exit 2; }
case "$CMD" in
  -h|--help|help) usage; exit 0 ;;
  check|create|token|list|delete) shift ;;
  *) echo "未知子命令: $CMD" >&2; usage >&2; exit 2 ;;
esac

SLOT=""
MODE="ssh"
BASE="$DEFAULT_BASE"
ZONE=""
ZONE_ID=""
ACCOUNT="${CF_ACCOUNT_ID:-}"
API_TOKEN="${CF_API_TOKEN:-${CLOUDFLARE_API_TOKEN:-}}"
TOKEN_FILE="${CF_API_TOKEN_FILE:-}"
SERVICES=""
PROXY_PORT="8080"
ORIGIN="localhost:22"
HOSTNAME_OVERRIDE=""
TUNNEL_NAME=""
APPLY=0
REUSE=0
UPDATE_DNS=0
YES=0
ALLOW_DEEP=0
AUTH_CONF=""
BASE_SET=0
ZONE_SET=0
ZONE_ID_SET=0
ACCOUNT_SET=0
TUNNEL_NAME_SET=0

log()  { printf '[%s] %s\n' "$(date '+%H:%M:%S')" "$*" >&2; }
warn() { printf '[%s] WARN: %s\n' "$(date '+%H:%M:%S')" "$*" >&2; }
die()  { printf '[%s] ERROR: %s\n' "$(date '+%H:%M:%S')" "$*" >&2; exit 1; }

need_value() {
  [ $# -ge 2 ] && [ -n "$2" ] || die "参数 $1 需要值"
}

parse_common() {
  while [ $# -gt 0 ]; do
    case "$1" in
      --slot)        need_value "$@"; SLOT="$2"; shift 2 ;;
      --mode)        need_value "$@"; MODE="$2"; shift 2 ;;
      --base)        need_value "$@"; BASE="$2"; BASE_SET=1; shift 2 ;;
      --zone)        need_value "$@"; ZONE="$2"; ZONE_SET=1; shift 2 ;;
      --zone-id)     need_value "$@"; ZONE_ID="$2"; ZONE_ID_SET=1; shift 2 ;;
      --account)     need_value "$@"; ACCOUNT="$2"; ACCOUNT_SET=1; shift 2 ;;
      --token-file)  need_value "$@"; TOKEN_FILE="$2"; shift 2 ;;
      --services)    need_value "$@"; SERVICES="$2"; shift 2 ;;
      --proxy-port)  need_value "$@"; PROXY_PORT="$2"; shift 2 ;;
      --origin)      need_value "$@"; ORIGIN="$2"; shift 2 ;;
      --hostname)    need_value "$@"; HOSTNAME_OVERRIDE="$2"; shift 2 ;;
      --tunnel-name) need_value "$@"; TUNNEL_NAME="$2"; TUNNEL_NAME_SET=1; shift 2 ;;
      --state-dir)   need_value "$@"; STATE_DIR="$2"; shift 2 ;;
      --apply)       APPLY=1; shift ;;
      --reuse)       REUSE=1; shift ;;
      --update-dns)  UPDATE_DNS=1; shift ;;
      --allow-deep-hostname) ALLOW_DEEP=1; shift ;;
      --yes)         YES=1; shift ;;
      -h|--help)     usage; exit 0 ;;
      *) die "未知参数: $1" ;;
    esac
  done
}

urlenc() { jq -rn --arg s "$1" '$s|@uri'; }

preflight() {
  command -v curl >/dev/null 2>&1 || die "缺少 curl"
  command -v jq   >/dev/null 2>&1 || die "缺少 jq"
}

load_credentials() {
  [ -n "$ACCOUNT" ] || die "缺少账户 ID：设置 CF_ACCOUNT_ID 或传 --account"
  if [ -n "$TOKEN_FILE" ]; then
    [ -r "$TOKEN_FILE" ] || die "读不到 token 文件: $TOKEN_FILE"
    API_TOKEN="$(tr -d '[:space:]' < "$TOKEN_FILE")"
  fi
  [ -n "$API_TOKEN" ] || die "缺少 API token：设置 CF_API_TOKEN / CLOUDFLARE_API_TOKEN / --token-file"
  AUTH_CONF="$(mktemp "${TMPDIR:-/tmp}/cf-auth.XXXXXX")"
  printf 'header = "Authorization: Bearer %s"\n' "$API_TOKEN" > "$AUTH_CONF"
  chmod 600 "$AUTH_CONF"
  trap 'rm -f "${AUTH_CONF:-}"' EXIT
}

api() {
  local method="$1" path="$2" data="${3:-}"
  local args=(-sS --connect-timeout 10 --max-time 30 -X "$method" "$API_BASE$path" --config "$AUTH_CONF" -H "Content-Type: application/json")
  [ -n "$data" ] && args+=(--data "$data")
  local resp
  resp="$(curl "${args[@]}")" || die "网络错误: $method $path"
  if ! jq -e '.success == true' >/dev/null 2>&1 <<<"$resp"; then
    local err
    err="$(jq -r '[.errors[]? | "\(.code): \(.message)"] | join("; ")' <<<"$resp" 2>/dev/null || true)"
    die "API 失败 $method $path: ${err:-$resp}"
  fi
  printf '%s' "$resp"
}

validate_slot() {
  [ -n "$SLOT" ] || die "缺少 --slot"
  [[ "$SLOT" =~ ^[a-z0-9]([a-z0-9-]{0,30}[a-z0-9])?$ ]] \
    || die "slot 只能用小写字母/数字/连字符，首尾不能是连字符: $SLOT"
  [[ "$BASE" == *.* && "$BASE" != */* && "$BASE" != *://* ]] \
    || die "--base 应是域名（如 sbx.example.com）: $BASE"
  case "$MODE" in ssh|direct|proxy) ;; *) die "--mode 只能是 ssh / direct / proxy" ;; esac
  case "$MODE" in
    direct)
      [ -n "$SERVICES" ] || die "direct 模式需要 --services name:port[,name:port]"
      local item name port seen=" "
      IFS=',' read -ra _items <<< "$SERVICES"
      for item in "${_items[@]}"; do
        [ -n "$item" ] || continue
        [[ "$item" == *:* ]] || die "服务项应为 name:port: $item"
        name="${item%%:*}"
        port="${item##*:}"
        [[ "$name" =~ ^[a-z0-9]([a-z0-9-]{0,30}[a-z0-9])?$ ]] || die "非法服务名: $name"
        [[ "$port" =~ ^[0-9]+$ ]] && [ "$port" -ge 1 ] && [ "$port" -le 65535 ] || die "非法端口: $port"
        [[ "$seen" != *" $name "* ]] || die "服务名重复: $name"
        seen+="$name "
      done
      ;;
    proxy)
      [[ "$PROXY_PORT" =~ ^[0-9]+$ ]] && [ "$PROXY_PORT" -ge 1 ] && [ "$PROXY_PORT" -le 65535 ] \
        || die "非法 --proxy-port: $PROXY_PORT"
      ;;
    ssh)
      [[ "$ORIGIN" == *:* ]] || die "--origin 应为 host:port"
      ;;
  esac
  if [ -n "$HOSTNAME_OVERRIDE" ]; then
    if [ "$MODE" = "direct" ]; then
      die "--hostname 只用于 ssh/proxy 模式；direct 用 --services"
    fi
    [[ "$HOSTNAME_OVERRIDE" == *.* && "$HOSTNAME_OVERRIDE" != */* ]] || die "非法 --hostname"
  fi
}

derive_zone() {
  if [ -z "$ZONE" ]; then
    if [[ "$BASE" == *.*.* ]]; then
      ZONE="${BASE#*.}"
    else
      ZONE="$BASE"
    fi
  fi
}

resolve_zone_id() {
  if [ -n "$ZONE_ID" ]; then
    return 0
  fi
  local enc resp
  enc="$(urlenc "$ZONE")"
  resp="$(api GET "/zones?name=$enc")"
  ZONE_ID="$(jq -r '.result[0].id // empty' <<<"$resp")"
  [ -n "$ZONE_ID" ] || die "找不到 zone ${ZONE}（token 需要 Zone:Read，或传 --base/--zone/--zone-id）"
}

find_tunnel() {
  local enc resp
  enc="$(urlenc "$TUNNEL_NAME")"
  resp="$(api GET "/accounts/$ACCOUNT/cfd_tunnel?name=$enc&is_deleted=false&per_page=100")"
  jq -r --arg n "$TUNNEL_NAME" '[.result[]? | select(.name == $n) | .id] | first // empty' <<<"$resp"
}

build_config() {
  case "$MODE" in
    ssh)
      local h="$HOSTNAME_OVERRIDE"
      [ -n "$h" ] || h="$SLOT.$BASE"
      jq -n --arg h "$h" --arg svc "ssh://$ORIGIN" \
        '{config:{ingress:[{hostname:$h,service:$svc},{service:"http_status:404"}]}}'
      ;;
    proxy)
      local h="$HOSTNAME_OVERRIDE"
      [ -n "$h" ] || h="*.$SLOT.$BASE"
      jq -n --arg h "$h" --arg svc "http://localhost:$PROXY_PORT" \
        '{config:{ingress:[{hostname:$h,service:$svc},{service:"http_status:404"}]}}'
      ;;
    direct)
      # 单层：<slot>-<svc>.<base>，确保 Free 的 *.base 通配证书能覆盖
      jq -n --arg slot "$SLOT" --arg base "$BASE" --arg services "$SERVICES" '
        ($services | split(",") | map(select(length > 0) | split(":"))) as $items
        | {config:{ingress:
            (($items | map({
                hostname: ($slot + "-" + .[0] + "." + $base),
                service: ("http://localhost:" + .[1])
              })) + [{service:"http_status:404"}])
          }}'
      ;;
  esac
}

config_hostnames() {
  jq -r '.config.ingress[] | select(has("hostname")) | .hostname'
}

# 证书覆盖检查：Free 的 Universal SSL 只签 *.zone（一层）。
# 二层主机名（如 a.b.example.com）在 edge 上会 TLS handshake failure。
check_cert_depth() {
  local config="$1" h name prefix depth wildcard
  [ "$ALLOW_DEEP" = "1" ] && return 0
  while IFS= read -r h; do
    [ -n "$h" ] || continue
    name="$h"
    wildcard=0
    case "$name" in
      \*.*) wildcard=1; name="${name#\*.}" ;;
    esac
    case "$name" in
      *".$ZONE") ;;
      *) continue ;;
    esac
    prefix="${name%.$ZONE}"
    [ -n "$prefix" ] || continue
    local IFS='.' parts
    read -ra parts <<< "$prefix"
    depth=${#parts[@]}
    [ "$wildcard" = "1" ] && depth=$((depth + 1))
    if [ "$depth" -gt 1 ]; then
      die "hostname ${h} 在 zone ${ZONE} 下有 ${depth} 层，Universal SSL 只覆盖一层；改用单层（<slot>.${ZONE} 或 <slot>-<svc>.${ZONE}），或先为 *.<slot>.${ZONE} 签 Advanced Certificate 再加 --allow-deep-hostname"
    fi
  done < <(config_hostnames <<<"$config")
}

ensure_dns() {
  local fqdn="$1" enc resp rec_id target other
  target="$TUNNEL_ID.cfargotunnel.com"
  enc="$(urlenc "$fqdn")"
  resp="$(api GET "/zones/$ZONE_ID/dns_records?type=CNAME&name=$enc&per_page=100")"
  rec_id="$(jq -r --arg t "$target" '[.result[]? | select(.content == $t) | .id] | first // empty' <<<"$resp")"
  if [ -n "$rec_id" ]; then
    log "DNS 已存在: $fqdn -> $target"
    return 0
  fi
  other="$(jq -r '.result[0].id // empty' <<<"$resp")"
  if [ -n "$other" ]; then
    if [ "$UPDATE_DNS" = "1" ]; then
      api PUT "/zones/$ZONE_ID/dns_records/$other" \
        "$(jq -n --arg n "$fqdn" --arg c "$target" \
          '{type:"CNAME",name:$n,content:$c,proxied:true,ttl:1}')" >/dev/null
      log "DNS 已更新: $fqdn -> $target"
      return 0
    fi
    die "DNS 记录 $fqdn 已存在但未指向本 tunnel；确认后用 --update-dns 覆盖"
  fi
  api POST "/zones/$ZONE_ID/dns_records" \
    "$(jq -n --arg n "$fqdn" --arg c "$target" \
      '{type:"CNAME",name:$n,content:$c,proxied:true,ttl:1}')" >/dev/null
  log "DNS 已创建: $fqdn -> $target"
}

slot_file() { printf '%s/slots/%s.json' "$STATE_DIR" "$SLOT"; }
token_path() { printf '%s/tokens/%s.token' "$STATE_DIR" "$SLOT"; }

slot_tunnel_id() {
  local f
  f="$(slot_file)"
  [ -f "$f" ] || return 0
  jq -r '.tunnel_id // empty' "$f" 2>/dev/null || true
}

apply_slot_record() {
  local f v
  f="$(slot_file)"
  [ -f "$f" ] || return 0
  if [ "$ACCOUNT_SET" = "0" ]; then
    v="$(jq -r '.account // empty' "$f" 2>/dev/null || true)"
    if [ -n "$v" ]; then ACCOUNT="$v"; fi
  fi
  if [ "$BASE_SET" = "0" ]; then
    v="$(jq -r '.base // empty' "$f" 2>/dev/null || true)"
    if [ -n "$v" ]; then BASE="$v"; fi
  fi
  if [ "$ZONE_SET" = "0" ] && [ "$BASE_SET" = "0" ]; then
    v="$(jq -r '.zone // empty' "$f" 2>/dev/null || true)"
    if [ -n "$v" ]; then ZONE="$v"; fi
  fi
  if [ "$ZONE_ID_SET" = "0" ] && [ "$BASE_SET" = "0" ]; then
    v="$(jq -r '.zone_id // empty' "$f" 2>/dev/null || true)"
    if [ -n "$v" ]; then ZONE_ID="$v"; fi
  fi
  if [ "$TUNNEL_NAME_SET" = "0" ]; then
    v="$(jq -r '.tunnel_name // empty' "$f" 2>/dev/null || true)"
    if [ -n "$v" ]; then TUNNEL_NAME="$v"; fi
  fi
}

write_records() {
  local token="$1" config="$2" hostnames_json token_file
  token_file="$(token_path)"
  mkdir -p "$STATE_DIR/slots" "$STATE_DIR/tokens"
  printf '%s' "$token" > "$token_file"
  chmod 600 "$token_file"
  hostnames_json="$(config_hostnames <<<"$config" | jq -R . | jq -s .)"
  jq -n \
    --arg slot "$SLOT" \
    --arg tunnel_id "$TUNNEL_ID" \
    --arg tunnel_name "$TUNNEL_NAME" \
    --arg mode "$MODE" \
    --arg base "$BASE" \
    --arg zone "$ZONE" \
    --arg zone_id "$ZONE_ID" \
    --arg account "$ACCOUNT" \
    --arg token_file "$token_file" \
    --arg created_at "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" \
    --argjson hostnames "$hostnames_json" \
    '{slot:$slot,tunnel_id:$tunnel_id,tunnel_name:$tunnel_name,mode:$mode,
      base:$base,zone:$zone,zone_id:$zone_id,account:$account,
      hostnames:$hostnames,token_file:$token_file,created_at:$created_at}' \
    > "$(slot_file)"
  chmod 600 "$(slot_file)"
}

cmd_check() {
  preflight
  load_credentials
  local resp
  resp="$(api GET "/accounts/$ACCOUNT/cfd_tunnel?per_page=1")"
  log "tunnel 权限: OK"
  derive_zone
  resolve_zone_id
  log "zone: $ZONE ($ZONE_ID)"
  resp="$(api GET "/zones/$ZONE_ID/dns_records?per_page=1")"
  log "DNS 权限: OK"
  log "账户: $ACCOUNT"
  log "凭证检查通过；可以 create。"
}

cmd_create() {
  preflight
  validate_slot
  derive_zone
  TUNNEL_NAME="${TUNNEL_NAME:-$SLOT}"
  [ -n "$TUNNEL_NAME" ] || die "tunnel 名不能为空"
  local config hostnames existing token
  config="$(build_config)"
  hostnames="$(config_hostnames <<<"$config")"
  [ -n "$hostnames" ] || die "没有生成任何 hostname"
  check_cert_depth "$config"

  if [ "$APPLY" = "0" ]; then
    log "DRY-RUN（加 --apply 才执行）"
    log "tunnel: ${TUNNEL_NAME}（config_src=cloudflare）"
    log "zone: $ZONE"
    log "ingress:"
    jq -r '.config.ingress[] | "  \(.hostname // "(catch-all)") -> \(.service)"' <<<"$config" >&2
    log "DNS CNAME:"
    while IFS= read -r h; do
      [ -n "$h" ] && log "  $h -> <tunnel-id>.cfargotunnel.com (proxied)"
    done <<< "$hostnames"
    log "token 将写入: $(token_path)（0600）"
    log "清单将写入: $(slot_file)"
    return 0
  fi

  load_credentials
  resolve_zone_id

  existing="$(find_tunnel)"
  if [ -n "$existing" ]; then
    if [ "$REUSE" = "1" ]; then
      TUNNEL_ID="$existing"
      log "复用已有 tunnel: $TUNNEL_NAME ($TUNNEL_ID)"
    else
      die "tunnel ${TUNNEL_NAME} 已存在（${existing}）；换一个 --slot，或加 --reuse 复用它"
    fi
  else
    local resp
    resp="$(api POST "/accounts/$ACCOUNT/cfd_tunnel" \
      "$(jq -n --arg n "$TUNNEL_NAME" '{name:$n,config_src:"cloudflare"}')")"
    TUNNEL_ID="$(jq -r '.result.id // empty' <<<"$resp")"
    [ -n "$TUNNEL_ID" ] || die "创建 tunnel 后没有拿到 id"
    log "已创建 tunnel: $TUNNEL_NAME ($TUNNEL_ID)"
  fi

  api PUT "/accounts/$ACCOUNT/cfd_tunnel/$TUNNEL_ID/configurations" "$config" >/dev/null
  log "ingress 已写入（$(config_hostnames <<<"$config" | wc -l | tr -d ' ') 条 hostname + catch-all）"

  while IFS= read -r h; do
    [ -n "$h" ] && ensure_dns "$h"
  done <<< "$hostnames"

  token="$(api GET "/accounts/$ACCOUNT/cfd_tunnel/$TUNNEL_ID/token" | jq -r '.result')"
  [ -n "$token" ] && [ "$token" != "null" ] || die "没有取到 tunnel token"
  write_records "$token" "$config"
  unset token

  log "完成。"
  log "token 文件: $(token_path)（0600，勿贴进聊天/日志）"
  log "清单文件: $(slot_file)"
  log "hostname:"
  while IFS= read -r h; do [ -n "$h" ] && log "  $h"; done <<< "$hostnames"
  log "下一步：把 token 文件经安全通道放到目标机 ~/.cloudflared/token（0600），再按技能部署。"
}

cmd_token() {
  preflight
  [ -n "$SLOT" ] || die "缺少 --slot"
  local tid token
  apply_slot_record
  derive_zone
  load_credentials
  tid="$(slot_tunnel_id)"
  if [ -z "$tid" ]; then
    TUNNEL_NAME="${TUNNEL_NAME:-$SLOT}"
    tid="$(find_tunnel)"
    [ -n "$tid" ] || die "本地无记录，且账户里找不到 tunnel $TUNNEL_NAME"
  fi
  token="$(api GET "/accounts/$ACCOUNT/cfd_tunnel/$tid/token" | jq -r '.result')"
  [ -n "$token" ] && [ "$token" != "null" ] || die "没有取到 tunnel token"
  mkdir -p "$STATE_DIR/tokens"
  printf '%s' "$token" > "$(token_path)"
  chmod 600 "$(token_path)"
  unset token
  log "token 已写入 $(token_path)（0600）"
}

cmd_list() {
  local f found=0
  mkdir -p "$STATE_DIR/slots"
  for f in "$STATE_DIR"/slots/*.json; do
    [ -e "$f" ] || continue
    found=1
    jq -r '[.slot,.tunnel_id,.mode,(.hostnames|join(",")),(.token_file)] | @tsv' "$f"
  done
  [ "$found" = "1" ] || log "还没有任何槽位记录（$STATE_DIR/slots）"
}

cmd_delete() {
  preflight
  [ -n "$SLOT" ] || die "缺少 --slot"
  local tid config hostnames
  apply_slot_record
  derive_zone
  tid="$(slot_tunnel_id)"
  TUNNEL_NAME="${TUNNEL_NAME:-$SLOT}"

  if [ -z "$tid" ]; then
    load_credentials
    tid="$(find_tunnel)"
    [ -n "$tid" ] || die "找不到槽位 $SLOT 的 tunnel 记录"
  fi

  if [ "$YES" = "0" ]; then
    log "DRY-RUN：将删除 tunnel $TUNNEL_NAME ($tid) 及其指向它的 DNS 记录、本地 token/清单"
    log "确认后重跑并加 --yes"
    return 0
  fi

  load_credentials
  resolve_zone_id

  # DNS 清理：优先用本地清单的 hostnames；没有清单则从远端 ingress 读
  hostnames=""
  if [ -f "$(slot_file)" ]; then
    hostnames="$(jq -r '.hostnames[]?' "$(slot_file)")"
  fi
  if [ -z "$hostnames" ]; then
    config="$(api GET "/accounts/$ACCOUNT/cfd_tunnel/$tid/configurations")"
    hostnames="$(jq -r '.result.config.ingress[]? | select(has("hostname")) | .hostname' <<<"$config")"
  fi

  local h enc resp rec_id target
  target="$tid.cfargotunnel.com"
  while IFS= read -r h; do
    [ -n "$h" ] || continue
    enc="$(urlenc "$h")"
    resp="$(api GET "/zones/$ZONE_ID/dns_records?type=CNAME&name=$enc&per_page=100")"
    while IFS= read -r rec_id; do
      [ -n "$rec_id" ] || continue
      api DELETE "/zones/$ZONE_ID/dns_records/$rec_id" >/dev/null
      log "已删除 DNS: $h"
    done < <(jq -r --arg t "$target" '.result[]? | select(.content == $t) | .id' <<<"$resp")
  done <<< "$hostnames"

  api DELETE "/accounts/$ACCOUNT/cfd_tunnel/$tid" >/dev/null
  log "已删除 tunnel: $TUNNEL_NAME ($tid)"

  rm -f "$(slot_file)" "$(token_path)"
  log "已清理本地记录。"
}

case "$CMD" in
  check)  parse_common "$@"; cmd_check ;;
  create) parse_common "$@"; cmd_create ;;
  token)  parse_common "$@"; cmd_token ;;
  list)   parse_common "$@"; cmd_list ;;
  delete) parse_common "$@"; cmd_delete ;;
esac
