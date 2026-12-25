#!/bin/bash
set -e
#====== 彩色输出函数 (必须放前面) ======
green() { echo -e "\033[32m$1\033[0m"; }
red()   { echo -e "\033[31m$1\033[0m"; }
yellow() { echo -e "\033[33m$1\033[0m"; } 

if [ "$(id -u)" -ne 0 ]; then
  red "❌ 请使用 root 权限运行本脚本"
  exit 1
fi

LINK_HISTORY_FILE="/root/xray_link_history.txt"
REALITY_CLIENT_CONFIG_FILE="/root/xray_reality_client.yaml"
REALITY_CERT_MAX=8192
REALITY_LAST_RESORT_DOMAIN="www.microsoft.com"
XRAY_COMPAT_VERSION="v26.6.27"
SS_RUST_FALLBACK_VERSION="v1.24.0"
SS2022_METHOD="2022-blake3-aes-128-gcm"
SNELL_VERSION="v5.0.1"
SNELL_DOWNLOAD_BASE="https://dl.nssurge.com/snell"

prompt_read() {
  local prompt="$1"
  local var_name="$2"

  if [ -t 0 ]; then
    read -e -r -p "$prompt" "${var_name?}"
  else
    read -r -p "$prompt" "${var_name?}"
  fi
}

url_encode() {
  jq -nr --arg v "$1" '$v|@uri'
}

base64_urlsafe() {
  printf '%s' "$1" | base64 | tr -d '\n' | tr '+/' '-_' | sed 's/=*$//'
}

get_public_ip() {
  local ip

  ip=$(curl -fsSL --max-time 8 https://ipv4.ip.sb 2>/dev/null || true)
  if [ -z "$ip" ]; then
    ip=$(curl -fsSL --max-time 8 https://ifconfig.me 2>/dev/null || true)
  fi
  printf '%s\n' "$ip"
}

#====== 安装依赖 ======
detect_os() {
  local release_file="${1:-/etc/os-release}"
  local ID="" ID_LIKE="" family

  if [ ! -f "$release_file" ]; then
    uname -s
    return
  fi
  # shellcheck source=/dev/null
  . "$release_file"
  case "$ID" in
    ubuntu|debian|alpine|centos|rhel|rocky|almalinux|ol)
      printf '%s\n' "$ID"
      return
      ;;
    redhat|redhatenterpriseserver|redhatenterprise)
      printf 'rhel\n'
      return
      ;;
    oracle|oraclelinux)
      printf 'ol\n'
      return
      ;;
    alma)
      printf 'almalinux\n'
      return
      ;;
  esac
  for family in $ID_LIKE; do
    case "$family" in
      rhel|centos)
        printf 'rhel\n'
        return
        ;;
      debian|ubuntu)
        printf 'debian\n'
        return
        ;;
    esac
  done
  printf '%s\n' "${ID:-unknown}"
}
OS=$(detect_os /etc/os-release)
install_dependencies() {
  local package_manager
  local -a rpm_packages=(ca-certificates wget unzip xz jq vim-common openssl tar python3 iputils)

  green "检测到系统: $OS，安装依赖..."
  case "$OS" in
    ubuntu|debian)
      apt-get update
      DEBIAN_FRONTEND=noninteractive apt-get install -y curl wget unzip xz-utils jq xxd openssl tar python3 iputils-ping >/dev/null 2>&1
      ;;
    centos|rhel|rocky|almalinux|ol)
      if command -v dnf >/dev/null 2>&1; then
        package_manager="dnf"
      elif command -v yum >/dev/null 2>&1; then
        package_manager="yum"
      else
        red "❌ 未找到 dnf 或 yum，无法安装依赖"
        return 1
      fi
      # Older CentOS releases provide jq through EPEL.
      if [ "$OS" = "centos" ]; then
        "$package_manager" install -y epel-release >/dev/null 2>&1 || true
      fi
      # EL9 minimal images may already provide curl through curl-minimal.
      if ! command -v curl >/dev/null 2>&1; then
        rpm_packages+=(curl)
      fi
      if ! "$package_manager" install -y "${rpm_packages[@]}"; then
        red "❌ 依赖安装失败，请检查 BaseOS/AppStream 软件源；RHEL 还需有效的软件源授权"
        return 1
      fi
      ;;
    alpine)
      apk update
      apk add --no-cache curl wget unzip xz jq vim bash openssl tar openrc python3 iputils
      ;;
    *)
      red "不支持的系统: $OS"
      exit 1
      ;;
  esac
}
# 安装前置
install_dependencies

install_chrony_package() {
  local package_manager

  if command -v chronyc >/dev/null 2>&1; then
    if [ "$OS" = "alpine" ] && [ ! -x /etc/init.d/chronyd ]; then
      green "正在补装 Chrony OpenRC 服务..."
      if ! apk add --no-cache chrony-openrc >/dev/null 2>&1; then
        red "❌ 未找到 Alpine Chrony OpenRC 服务脚本"
        return 1
      fi
    fi
    return 0
  fi

  green "正在安装 Chrony..."
  case "$OS" in
    ubuntu|debian)
      if ! apt-get update >/dev/null 2>&1; then
        red "❌ apt 软件源更新失败，无法安装 Chrony"
        return 1
      fi
      if ! DEBIAN_FRONTEND=noninteractive apt-get install -y chrony >/dev/null 2>&1; then
        red "❌ Chrony 安装失败"
        return 1
      fi
      ;;
    centos|rhel|rocky|almalinux|ol)
      if command -v dnf >/dev/null 2>&1; then
        package_manager="dnf"
      elif command -v yum >/dev/null 2>&1; then
        package_manager="yum"
      else
        red "❌ 未找到 dnf 或 yum，无法安装 Chrony"
        return 1
      fi
      if ! "$package_manager" install -y chrony >/dev/null 2>&1; then
        red "❌ Chrony 安装失败"
        return 1
      fi
      ;;
    alpine)
      if ! apk add --no-cache chrony >/dev/null 2>&1; then
        red "❌ Chrony 安装失败"
        return 1
      fi
      if [ ! -x /etc/init.d/chronyd ]; then
        apk add --no-cache chrony-openrc >/dev/null 2>&1 || true
      fi
      if [ ! -x /etc/init.d/chronyd ]; then
        red "❌ Chrony 已安装，但未找到 Alpine OpenRC 服务脚本"
        return 1
      fi
      ;;
    *)
      red "❌ 当前系统不支持自动安装 Chrony: $OS"
      return 1
      ;;
  esac

  if ! command -v chronyc >/dev/null 2>&1; then
    red "❌ Chrony 安装完成后仍未找到 chronyc"
    return 1
  fi
  green "✅ Chrony 安装完成"
}

start_chrony_service() {
  local service_name alternate_service

  if [ "$OS" = "alpine" ]; then
    if ! command -v rc-service >/dev/null 2>&1; then
      red "❌ 未找到 OpenRC，无法启动 Chrony"
      return 1
    fi
    rc-update add chronyd default >/dev/null 2>&1 || true
    if ! rc-service chronyd status >/dev/null 2>&1; then
      if ! rc-service chronyd start >/dev/null 2>&1; then
        red "❌ chronyd 服务启动失败"
        return 1
      fi
    fi
    return 0
  fi

  if ! command -v systemctl >/dev/null 2>&1; then
    red "❌ 未找到 systemd，无法启动 Chrony"
    return 1
  fi

  case "$OS" in
    ubuntu|debian)
      service_name="chrony"
      alternate_service="chronyd"
      ;;
    *)
      service_name="chronyd"
      alternate_service="chrony"
      ;;
  esac

  if systemctl enable --now "$service_name" >/dev/null 2>&1; then
    return 0
  fi
  if systemctl enable --now "$alternate_service" >/dev/null 2>&1; then
    return 0
  fi

  red "❌ Chrony 服务启动失败"
  return 1
}

sync_time_with_chrony() {
  local tracking

  green "正在使用 Chrony 同步系统时间..."
  if ! install_chrony_package; then
    return 1
  fi
  if ! start_chrony_service; then
    return 1
  fi

  chronyc -a online >/dev/null 2>&1 || true
  chronyc -a makestep 0.1 1 >/dev/null 2>&1 || true
  chronyc -a burst 4/4 >/dev/null 2>&1 || true

  if ! chronyc waitsync 15 1.0 0.0 1 >/dev/null 2>&1; then
    chronyc -a makestep >/dev/null 2>&1 || true
    if ! chronyc waitsync 3 1.0 0.0 1 >/dev/null 2>&1; then
      yellow "⚠️ Chrony 服务已启用，但暂未确认时间同步完成"
      return 1
    fi
  fi

  chronyc -a makestep >/dev/null 2>&1 || true
  tracking=$(chronyc tracking 2>/dev/null | awk -F': ' '
    /Stratum|System time|Last offset|Leap status/ {
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", $1)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", $2)
      printf "%s: %s; ", $1, $2
    }
  ')
  green "✅ Chrony 时间同步完成，服务已设为开机启动"
  [ -n "$tracking" ] && echo "$tracking"
  green "当前系统时间: $(date '+%Y-%m-%d %H:%M:%S %Z')"
}

sync_time_before_node_creation() {
  if ! sync_time_with_chrony; then
    yellow "⚠️ 将继续创建节点。部分 LXC 容器没有调整系统时钟的权限，请确认宿主机时间准确。"
  fi
}

#====== 检测xray是否安装 =====
check_and_install_xray() {
  local -a install_args=()
  local installer=xrayinstall.sh requested="${1:-}" installed release_file

  if command -v xray >/dev/null 2>&1; then
    if [ -n "$requested" ]; then
      if [ "$(command -v xray)" != /usr/local/bin/xray ]; then
        red "❌ 版本切换仅支持本脚本安装的 /usr/local/bin/xray"
        return 1
      fi
      update_xray_core "$requested"
      return
    fi
    if ! xray version >/dev/null 2>&1; then
      red "❌ 已安装的 Xray 无法运行（可能是架构不匹配），请重新安装匹配 $(uname -m) 的内核"
      return 1
    fi
    green "✅ Xray 已安装，跳过安装"
  else
    green "❗检测到 Xray 未安装，正在安装..."
    [ "$OS" != alpine ] || installer=xrayinstall-alpine.sh
    if [ "$requested" = latest ]; then
      release_file=$(mktemp) || return 1
      if ! requested=$(get_update_release XTLS/Xray-core "$release_file"); then
        rm -f "$release_file"
        return 1
      fi
      rm -f "$release_file"
    fi
    if [ -n "$requested" ]; then
      install_args=(--version "$requested")
    fi
    bash <(curl -fsSL "https://raw.githubusercontent.com/Gavin-LHX/fast-vless/main/$installer") "${install_args[@]}" || return 1
    XRAY_BIN=$(command -v xray || echo "/usr/local/bin/xray")
    if [ ! -x "$XRAY_BIN" ] || ! "$XRAY_BIN" version >/dev/null 2>&1; then
      red "❌ Xray 安装失败，请检查"
      return 1
    fi
    if [ "${#install_args[@]}" -gt 0 ]; then
      installed=$("$XRAY_BIN" version | awk 'NR==1 {print $2}')
      if [ "$installed" != "${requested#v}" ]; then
        red "❌ Xray 安装版本与选择不符"
        return 1
      fi
    fi
    green "✅ Xray 安装完成"
  fi
}

select_reality_xray() {
  local selection
  echo "1) 最新版本（官方稳定版）"
  echo "2) $XRAY_COMPAT_VERSION（兼容版，无 X25519MLKEM768 限制）"
  while prompt_read "请选择 Xray 版本（默认 1）: " selection; do
    case "${selection:-1}" in
      1) XRAY_REALITY_VERSION=latest; return 0 ;;
      2) XRAY_REALITY_VERSION="$XRAY_COMPAT_VERSION"; return 0 ;;
      *) red "❌ 请输入 1 或 2" ;;
    esac
  done
  return 1
}
#====== 流媒体解锁检测 ======
check_streaming_unlock() {
  bash <(curl -L ip.check.place) -y
  read -rp "按任意键返回菜单..."
}

#====== IP 纯净度检测 ======
check_ip_clean() {
  bash <(curl -L ip.check.place) -y
  read -rp "按任意键返回菜单..."
}

save_link_history() {
  local protocol="$1"
  local remark="$2"
  local link="$3"

  {
    echo "===== $(date '+%Y-%m-%d %H:%M:%S') | $protocol | $remark ====="
    echo "$link"
    echo
  } >> "$LINK_HISTORY_FILE"
}

save_vless_reality_client_config() {
  local output_file="$1" use_mlkem="${2:-true}" candidate

  candidate=$(mktemp "${output_file}.XXXXXX") || return 1
  # JSON is also valid YAML; jq preserves quoting and scalar types for importers.
  if ! jq -n --arg name "$REMARK" --arg server "$IP" --argjson port "$PORT" \
    --arg uuid "$UUID" --arg sni "$SNI" --arg public_key "$PUB_KEY" --arg short_id "$SHORT_ID" \
    --argjson use_mlkem "$use_mlkem" '
    {proxies: [{
      name: $name, type: "vless", server: $server, port: $port, uuid: $uuid,
      network: "tcp", tls: true, flow: "xtls-rprx-vision", servername: $sni,
      "client-fingerprint": "chrome",
      "reality-opts": ({
        "public-key": $public_key, "short-id": $short_id
      } + (if $use_mlkem then {"support-x25519mlkem768": true} else {} end))
    }]}' > "$candidate"; then
    rm -f "$candidate"
    return 1
  fi
  chmod 0600 "$candidate" || { rm -f "$candidate"; return 1; }
  mv -f "$candidate" "$output_file"
}

show_link_history() {
  clear
  green "======= 历史节点链接 ======="
  if [ -s "$LINK_HISTORY_FILE" ]; then
    cat "$LINK_HISTORY_FILE"
  else
    yellow "暂无历史节点配置。安装 VLESS、Trojan、SS2022 或 Snell 节点后会自动保存。"
  fi
  read -rp "按任意键返回菜单..."
}

normalize_reality_domain() {
  local raw="$1"
  local domain

  domain=$(printf '%s' "$raw" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')
  domain=$(printf '%s' "$domain" | tr '[:upper:]' '[:lower:]')
  domain=${domain#http://}
  domain=${domain#https://}
  domain=${domain%%/*}
  domain=${domain%%\?*}
  domain=${domain%%#*}
  domain=${domain##*@}
  domain=${domain%%:*}
  domain=${domain%.}
  printf '%s\n' "$domain"
}

detect_server_country() {
  local info country

  info=$(curl -fsSL --max-time 8 https://ipinfo.io/json 2>/dev/null || true)
  country=$(printf '%s\n' "$info" | jq -r '.country // empty' 2>/dev/null || true)
  printf '%s\n' "$country" | tr '[:lower:]' '[:upper:]'
}

get_reality_candidates() {
  local country="$1"

  case "$country" in
    CN|HK|MO|TW)
      cat <<EOF
autopatchhk.yuanshen.com
autopatchasia.honkaiimpact3.com
autopatchos.zenlesszonezero.com
EOF
      ;;
    JP)
      cat <<EOF
autopatchos.starrails.com
autopatchjp.honkaiimpact3.com
autopatchos.zenlesszonezero.com
launcher-webstatic.hoyoverse.com
download-porter.hoyoverse.com
autopatchhk.yuanshen.com
EOF
      ;;
    KR)
      cat <<EOF
autopatchos.starrails.com
autopatchkr.honkaiimpact3.com
autopatchos.zenlesszonezero.com
launcher-webstatic.hoyoverse.com
download-porter.hoyoverse.com
autopatchhk.yuanshen.com
EOF
      ;;
    SG|MY|TH|VN|PH|ID)
      cat <<EOF
autopatchasia.honkaiimpact3.com
autopatchos.zenlesszonezero.com
sg-public-api.hoyoverse.com
sg-public-data-api.hoyoverse.com
sg-hk4e-api.hoyoverse.com
sg-public-api.hoyolab.com
launcher-webstatic.hoyoverse.com
download-porter.hoyoverse.com
sdk-os-static.hoyoverse.com
EOF
      ;;
    US|CA|GB|IE|FR|DE|NL|BE|LU|CH|AT|ES|PT|IT|SE|NO|DK|FI|PL|CZ|HU|RO|BG|GR|AU|NZ)
      cat <<EOF
launcher-webstatic.hoyoverse.com
download-porter.hoyoverse.com
autopatchos.starrails.com
autopatchos.zenlesszonezero.com
autopatchglb.honkaiimpact3.com
EOF
      ;;
  esac
}

get_global_reality_candidates() {
  cat <<EOF
launcher-webstatic.hoyoverse.com
download-porter.hoyoverse.com
autopatchos.zenlesszonezero.com
autopatchglb.honkaiimpact3.com
EOF
}

probe_reality_domain() {
  local xray_bin="$1"
  local domain="$2"
  local output sni_ok max_len

  domain=$(normalize_reality_domain "$domain")
  if [ -z "$domain" ]; then
    yellow "跳过空域名"
    return 1
  fi

  yellow "探测 Reality 域名: $domain"
  local -a args=()
  if [ -n "${3:-}" ]; then args=(-ip "$3"); fi
  if ! output=$(timeout 12 "$xray_bin" tls ping "${args[@]}" "$domain" 2>&1); then
    yellow "跳过 $domain，Xray 探测命令执行失败: $output"
    return 1
  fi
  sni_ok=$(printf '%s\n' "$output" | awk 'BEGIN { in_sni=0 } /Pinging with SNI/ { in_sni=1 } in_sni && /Handshake succeeded/ { print "1"; exit }')
  max_len=$(printf '%s\n' "$output" | awk '
    BEGIN { in_sni=0; max=0 }
    /Pinging with SNI/ { in_sni=1; next }
    in_sni && /Certificate chain.*total length:/ {
      for (i=1; i<=NF; i++) {
        if ($i ~ /^[0-9]+$/) {
          if ($i > max) max=$i
          break
        }
      }
    }
    END { if (max > 0) print max }
  ')

  if [ "$sni_ok" = "1" ] && [ -n "$max_len" ] && [ "$max_len" -lt "$REALITY_CERT_MAX" ]; then
    green "✅ $domain 可用，证书链长度: $max_len"
    return 0
  fi

  if [ -n "$max_len" ]; then
    yellow "跳过 $domain，证书链长度 $max_len 不满足 < $REALITY_CERT_MAX"
  else
    yellow "跳过 $domain，SNI 握手失败或无法读取证书链长度"
  fi
  return 1
}

rank_reality_domains() {
  LC_ALL=C timeout 45 python3 - "$@" <<'PY'
import os
import re
import socket
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from statistics import median


def icmp(ip):
    try:
        result = subprocess.run(["ping", "-n", "-c", "3", "-i", "0.3", "-W", "1", ip],
                                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=5)
        return [float(t) for t in re.findall(rb"time[=<]([0-9.]+)", result.stdout)]
    except (OSError, subprocess.TimeoutExpired):
        return []


def samples(family, addr, udp=False):
    times = []
    for _ in range(3):
        try:
            with socket.socket(family, socket.SOCK_DGRAM if udp else socket.SOCK_STREAM) as sock:
                sock.settimeout(1.5)
                start = time.monotonic()
                sock.connect(addr)
                if udp:
                    # QUIC reserved version: require a Version Negotiation reply with swapped IDs.
                    dst, src = os.urandom(8), os.urandom(8)
                    packet = b"\xc0\x0a\x0a\x0a\x0a\x08" + dst + b"\x08" + src
                    start = time.monotonic()
                    sock.send(packet.ljust(1200, b"\0"))
                    reply = sock.recv(2048)
                    if (len(reply) < 27 or (len(reply)-23) % 4 or not reply[0] & 128
                            or reply[1:23] != bytes(4) + b"\x08" + src + b"\x08" + dst):
                        continue
                times.append((time.monotonic() - start) * 1000)
        except OSError:
            continue
    return times


def measure(domain):
    try:
        addresses = socket.getaddrinfo(domain, 443, type=socket.SOCK_STREAM)
    except OSError:
        return None
    tried = set()
    for family, _, _, _, addr in addresses:
        if family in tried:
            continue
        tried.add(family)
        ip = addr[0]
        with ThreadPoolExecutor(2) as pool:
            ping = pool.submit(icmp, ip)
            quic = pool.submit(samples, family, addr, True)
            tcp = samples(family, addr)
        groups = [tcp, ping.result(), quic.result()]
        values = [median(g) if len(g) >= 2 else None for g in groups]
        labels = ["{:.2f}ms".format(v) if v is not None else "-" for v in values]
        print("{} [{}] TCP / ICMP / UDP: {}".format(domain, ip, " / ".join(labels)), file=sys.stderr)
        if values[0] is not None:
            valid = [(w, v) for w, v in zip((8, 1, 1), values) if v is not None]
            score = sum(w*v for w, v in valid) / sum(w for w, v in valid)
            return score, domain, ip
    return None


with ThreadPoolExecutor(6) as pool:
    results = filter(None, pool.map(measure, sys.argv[1:]))
    for score, domain, ip in sorted(results, key=lambda row: row[0]):
        print(domain, ip, "{:.2f}".format(score))
PY
}

select_reality_domain() {
  local xray_bin="$1"
  local country="$2"
  local domain ip score ranked
  local -a domains
  mapfile -t domains < <({ get_reality_candidates "$country"; get_global_reality_candidates; } | awk 'NF && !seen[$0]++')
  yellow "并发测量 CDN 延迟，每项 3 次，显示中位数（- 表示有效样本不足）"
  if ! ranked=$(rank_reality_domains "${domains[@]}"); then
    red "延迟探测失败或超时，请检查 Python 3 和网络连接。"
    return 1
  fi
  while read -r domain ip score; do
    [ -n "$domain" ] || continue
    if probe_reality_domain "$xray_bin" "$domain" "$ip"; then
      SNI="$domain"
      green "综合延迟评分: ${score} ms ($ip)"
      return 0
    fi
  done <<< "$ranked"

  yellow "CDN 候选均不可用，开始测试微软最后兜底域名。"
  probe_reality_domain "$xray_bin" "$REALITY_LAST_RESORT_DOMAIN" || return 1
  SNI="$REALITY_LAST_RESORT_DOMAIN"
}

choose_reality_domain() {
  local xray_bin="$1"
  local manual normalized country

  while true; do
    prompt_read "Reality 域名/SNI（回车自动按地区选择，手动输入则先探测）: " manual
    normalized=$(normalize_reality_domain "$manual")
    if [ -n "$normalized" ]; then
      if [ "$normalized" != "$manual" ]; then
        yellow "已识别域名: $normalized"
      fi

      if probe_reality_domain "$xray_bin" "$normalized"; then
        SNI="$normalized"
        REALITY_COUNTRY="MANUAL"
        green "已使用手动指定的 Reality 域名: $SNI"
        return 0
      fi
      red "该域名未通过 Xray 探测，请重新输入，或直接回车自动选择。"
      continue
    fi

    country=$(detect_server_country)
    country=${country:-UNKNOWN}
    REALITY_COUNTRY="$country"
    green "检测到服务器地区: $country"

    if select_reality_domain "$xray_bin" "$country"; then
      green "Reality 已选择: $SNI (地区: $REALITY_COUNTRY)"
      return 0
    fi

    red "自动候选域名均未通过探测，请手动输入可用域名，或按 Ctrl+C 退出。"
  done
}

get_latest_shadowsocks_rust_version() {
  local version

  version=$(curl -fsSL --max-time 10 https://api.github.com/repos/shadowsocks/shadowsocks-rust/releases/latest 2>/dev/null | jq -r '.tag_name // empty' 2>/dev/null || true)
  version=${version:-$SS_RUST_FALLBACK_VERSION}
  printf '%s\n' "$version"
}

get_shadowsocks_rust_target() {
  local flavor="$1"
  local arch
  local float_suffix

  arch=$(uname -m)
  case "$arch" in
    x86_64|amd64)
      printf 'x86_64-unknown-linux-%s\n' "$flavor"
      ;;
    aarch64|arm64)
      printf 'aarch64-unknown-linux-%s\n' "$flavor"
      ;;
    armv7l|armv7)
      if [ "$flavor" = "musl" ]; then
        printf 'armv7-unknown-linux-musleabihf\n'
      else
        printf 'armv7-unknown-linux-gnueabihf\n'
      fi
      ;;
    armv6l|arm)
      if grep -qw vfp /proc/cpuinfo 2>/dev/null; then
        float_suffix="eabihf"
      else
        float_suffix="eabi"
      fi
      if [ "$flavor" = "musl" ]; then
        printf 'arm-unknown-linux-musl%s\n' "$float_suffix"
      else
        printf 'arm-unknown-linux-gnu%s\n' "$float_suffix"
      fi
      ;;
    i386|i686)
      printf 'i686-unknown-linux-musl\n'
      ;;
    mips)
      [ "$flavor" = "musl" ] && return 1
      printf 'mips-unknown-linux-gnu\n'
      ;;
    mipsel)
      [ "$flavor" = "musl" ] && return 1
      printf 'mipsel-unknown-linux-gnu\n'
      ;;
    mips64el)
      [ "$flavor" = "musl" ] && return 1
      printf 'mips64el-unknown-linux-gnuabi64\n'
      ;;
    riscv64)
      printf 'riscv64gc-unknown-linux-%s\n' "$flavor"
      ;;
    loongarch64)
      printf 'loongarch64-unknown-linux-%s\n' "$flavor"
      ;;
    *)
      return 1
      ;;
  esac
}

check_and_install_shadowsocks_rust() {
  local flavor version target url tmp_dir ssserver_path sslocal_path

  if command -v ssserver >/dev/null 2>&1; then
    green "✅ shadowsocks-rust 已安装，跳过下载"
    return 0
  fi

  if [ "$OS" = "alpine" ]; then
    flavor="musl"
  else
    flavor="gnu"
  fi

  if ! target=$(get_shadowsocks_rust_target "$flavor"); then
    red "❌ 当前架构不支持 shadowsocks-rust 自动安装: $(uname -m) / $flavor"
    exit 1
  fi

  version=$(get_latest_shadowsocks_rust_version)
  url="https://github.com/shadowsocks/shadowsocks-rust/releases/download/$version/shadowsocks-$version.$target.tar.xz"
  tmp_dir=$(mktemp -d)

  green "正在下载 shadowsocks-rust $version ($target)..."
  if ! wget -q -O "$tmp_dir/shadowsocks.tar.xz" "$url"; then
    if [ "$version" != "$SS_RUST_FALLBACK_VERSION" ]; then
      yellow "latest 下载失败，回退到 $SS_RUST_FALLBACK_VERSION"
      version="$SS_RUST_FALLBACK_VERSION"
      url="https://github.com/shadowsocks/shadowsocks-rust/releases/download/$version/shadowsocks-$version.$target.tar.xz"
      wget -q -O "$tmp_dir/shadowsocks.tar.xz" "$url" || {
        rm -rf "$tmp_dir"
        red "❌ shadowsocks-rust 下载失败: $url"
        exit 1
      }
    else
      rm -rf "$tmp_dir"
      red "❌ shadowsocks-rust 下载失败: $url"
      exit 1
    fi
  fi

  tar -xJf "$tmp_dir/shadowsocks.tar.xz" -C "$tmp_dir"
  ssserver_path=$(find "$tmp_dir" -type f -name ssserver | head -n 1)
  sslocal_path=$(find "$tmp_dir" -type f -name sslocal | head -n 1)
  if [ -z "$ssserver_path" ] || [ -z "$sslocal_path" ]; then
    rm -rf "$tmp_dir"
    red "❌ shadowsocks-rust 压缩包中未找到 ssserver/sslocal"
    exit 1
  fi

  mv "$ssserver_path" /usr/local/bin/ssserver
  mv "$sslocal_path" /usr/local/bin/sslocal
  chmod +x /usr/local/bin/ssserver /usr/local/bin/sslocal
  rm -rf "$tmp_dir"
  green "✅ shadowsocks-rust 安装完成"
}

install_ss2022() {
  local port remark password encoded_userinfo encoded_remark ip link

  sync_time_before_node_creation
  check_and_install_shadowsocks_rust
  prompt_read "SS2022 监听端口（默认 8388）: " port
  port=${port:-8388}
  prompt_read "节点备注（默认 SS2022）: " remark
  remark=${remark:-SS2022}
  password=$(openssl rand -base64 16)

  mkdir -p /etc/shadowsocks
  cat > /etc/shadowsocks/config.json <<EOF
{
  "server": "::",
  "server_port": $port,
  "password": "$password",
  "method": "$SS2022_METHOD",
  "mode": "tcp_and_udp",
  "fast_open": true,
  "timeout": 300
}
EOF

  if [ "$OS" = "alpine" ]; then
    cat > /etc/init.d/shadowsocks <<'EOF'
#!/sbin/openrc-run

name="shadowsocks"
description="Shadowsocks-Rust Server"
command="/usr/local/bin/ssserver"
command_args="-c /etc/shadowsocks/config.json"
command_background="yes"
pidfile="/run/${name}.pid"

depend() {
    need net
}

start_pre() {
    ulimit -Sn 51200 2>/dev/null || true
}
EOF
    chmod +x /etc/init.d/shadowsocks
    rc-update add shadowsocks default
    rc-service shadowsocks restart || rc-service shadowsocks start
  else
    cat > /etc/systemd/system/shadowsocks.service <<'EOF'
[Unit]
Description=Shadowsocks-Rust Server
After=network.target

[Service]
Type=simple
ExecStart=/usr/local/bin/ssserver -c /etc/shadowsocks/config.json
Restart=always
RestartSec=3
LimitNOFILE=51200

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload
    systemctl enable shadowsocks
    systemctl restart shadowsocks
  fi

  ip=$(get_public_ip)
  encoded_userinfo=$(base64_urlsafe "$SS2022_METHOD:$password")
  encoded_remark=$(url_encode "$remark")
  link="ss://$encoded_userinfo@$ip:$port#$encoded_remark"
  save_link_history "SS2022" "$remark" "$link"
  green "✅ SS2022 节点链接如下："
  echo "$link"
  read -rp "按任意键返回菜单..."
}

uninstall_ss2022() {
  if [ "$OS" = "alpine" ]; then
    rc-service shadowsocks stop >/dev/null 2>&1 || true
    rc-update del shadowsocks default >/dev/null 2>&1 || true
    rm -f /etc/init.d/shadowsocks
  else
    systemctl stop shadowsocks >/dev/null 2>&1 || true
    systemctl disable shadowsocks >/dev/null 2>&1 || true
    rm -f /etc/systemd/system/shadowsocks.service
    systemctl daemon-reload >/dev/null 2>&1 || true
  fi

  rm -rf /etc/shadowsocks
  rm -f /usr/local/bin/ssserver /usr/local/bin/sslocal
  green "✅ SS2022 已卸载"
  read -rp "按任意键返回菜单..."
}

get_snell_arch() {
  case "$(uname -m)" in
    x86_64|amd64)
      printf 'amd64\n'
      ;;
    i386|i486|i586|i686)
      printf 'i386\n'
      ;;
    aarch64|arm64)
      printf 'aarch64\n'
      ;;
    armv7l|armv7)
      printf 'armv7l\n'
      ;;
    *)
      return 1
      ;;
  esac
}

get_snell_sha256() {
  case "$1" in
    amd64)
      printf '9bea1c2b9e35b73b31634856c04d18c393072b9e5dcde6a32781d8b8f908c539\n'
      ;;
    i386)
      printf '6a3e30928315427d6f747f26408d0f74eb88f460344d0e1fcb3f7c32c708a09d\n'
      ;;
    aarch64)
      printf '2f178bf5ac468ce1a130454efa40a0603fbbe4e47ecc4880a989f4abc7f824cf\n'
      ;;
    armv7l)
      printf '14489f3e857569c8835dd3598b7ea6bca5371d4290ac7cf0f6c8dfb3381c1fb2\n'
      ;;
    *)
      return 1
      ;;
  esac
}

check_and_install_snell_server() {
  local arch url tmp_dir version_output expected_sha actual_sha installed_version

  if [ "$OS" = "alpine" ]; then
    green "正在检查 Snell 的 Alpine glibc 兼容运行库..."
    if ! apk add --no-cache gcompat libstdc++ libgcc libcap-utils >/dev/null 2>&1; then
      red "❌ Alpine gcompat 安装失败，无法运行官方 Snell 内核"
      return 1
    fi
  fi

  if [ -x /usr/local/bin/snell-server ]; then
    version_output=$(/usr/local/bin/snell-server -v 2>&1 || true)
    installed_version=$(printf '%s\n' "$version_output" | sed -nE 's/.*snell-server (v[0-9]+\.[0-9]+\.[0-9]+).*/\1/p' | head -n 1)
    if [[ "$installed_version" =~ ^v5\.[0-9]+\.[0-9]+$ ]] && \
      ! update_version_needed "$installed_version" "$SNELL_VERSION"; then
      if [ "$OS" = "alpine" ]; then
        if setcap cap_net_bind_service=+ep /usr/local/bin/snell-server 2>/dev/null && \
          getcap /usr/local/bin/snell-server 2>/dev/null | grep -q 'cap_net_bind_service'; then
          SNELL_ALPINE_LOW_PORT_SUPPORTED=1
        else
          SNELL_ALPINE_LOW_PORT_SUPPORTED=0
        fi
      fi
      green "✅ 官方 Snell Server $installed_version 已安装，跳过下载"
      return 0
    fi
  fi

  if ! arch=$(get_snell_arch); then
    red "❌ 官方 Snell Server 不支持当前架构: $(uname -m)"
    return 1
  fi

  url="$SNELL_DOWNLOAD_BASE/snell-server-$SNELL_VERSION-linux-$arch.zip"
  tmp_dir=$(mktemp -d)
  green "正在下载官方 Snell Server $SNELL_VERSION ($arch)..."

  if ! curl -fL --retry 3 --connect-timeout 10 -o "$tmp_dir/snell-server.zip" "$url"; then
    rm -rf "$tmp_dir"
    red "❌ Snell Server 下载失败: $url"
    return 1
  fi
  expected_sha=$(get_snell_sha256 "$arch")
  actual_sha=$(sha256sum "$tmp_dir/snell-server.zip" | awk '{print $1}')
  if [ "$actual_sha" != "$expected_sha" ]; then
    rm -rf "$tmp_dir"
    red "❌ Snell Server SHA-256 校验失败"
    return 1
  fi
  if ! unzip -q "$tmp_dir/snell-server.zip" -d "$tmp_dir"; then
    rm -rf "$tmp_dir"
    red "❌ Snell Server 解压失败"
    return 1
  fi
  if [ ! -f "$tmp_dir/snell-server" ]; then
    rm -rf "$tmp_dir"
    red "❌ 官方压缩包中未找到 snell-server"
    return 1
  fi

  if [ "$OS" = "alpine" ]; then
    if ! apk add --no-cache --virtual .snell-install-deps upx >/dev/null 2>&1; then
      rm -rf "$tmp_dir"
      red "❌ Alpine UPX 安装失败，无法转换官方 Snell 内核"
      return 1
    fi
    if ! upx -d "$tmp_dir/snell-server" >/dev/null 2>&1; then
      apk del .snell-install-deps >/dev/null 2>&1 || true
      rm -rf "$tmp_dir"
      red "❌ 官方 Snell 内核的 UPX 解包失败"
      return 1
    fi
    apk del .snell-install-deps >/dev/null 2>&1 || true
  fi

  chmod +x "$tmp_dir/snell-server"
  version_output=$("$tmp_dir/snell-server" -v 2>&1 || true)
  if ! printf '%s\n' "$version_output" | grep -q "snell-server $SNELL_VERSION"; then
    rm -rf "$tmp_dir"
    red "❌ 下载的 Snell Server 版本校验失败"
    return 1
  fi

  install -m 0755 "$tmp_dir/snell-server" /usr/local/bin/snell-server
  if [ "$OS" = "alpine" ]; then
    if setcap cap_net_bind_service=+ep /usr/local/bin/snell-server 2>/dev/null && \
      getcap /usr/local/bin/snell-server 2>/dev/null | grep -q 'cap_net_bind_service'; then
      SNELL_ALPINE_LOW_PORT_SUPPORTED=1
    else
      SNELL_ALPINE_LOW_PORT_SUPPORTED=0
      yellow "⚠️ 当前 Alpine 文件系统不支持低端口 capability，请使用 1024-65535 端口"
    fi
  fi
  rm -rf "$tmp_dir"
  green "✅ 官方 Snell Server $SNELL_VERSION 安装完成"
}

ensure_snell_user() {
  local user_created=0

  mkdir -p /etc/snell
  if [ "$OS" = "alpine" ]; then
    if ! grep -q '^snell:' /etc/group 2>/dev/null; then
      addgroup -S snell >/dev/null
    fi
    if ! id snell >/dev/null 2>&1; then
      adduser -S -D -H -s /sbin/nologin -G snell snell >/dev/null
      user_created=1
    fi
  else
    if ! grep -q '^snell:' /etc/group 2>/dev/null; then
      groupadd --system snell
    fi
    if ! id snell >/dev/null 2>&1; then
      useradd --system --gid snell --no-create-home --shell /usr/sbin/nologin snell
      user_created=1
    fi
  fi

  if [ "$user_created" -eq 1 ]; then
    touch /etc/snell/.managed-user
  fi
}

write_snell_service() {
  if [ "$OS" = "alpine" ]; then
    cat > /etc/init.d/snell <<'EOF'
#!/sbin/openrc-run

name="Snell v5 Server"
description="Official Snell v5 Proxy Server"
command="/usr/local/bin/snell-server"
command_args="-c /etc/snell/snell-server.conf"
command_user="snell:snell"
command_background="yes"
pidfile="/run/${RC_SVCNAME}.pid"

depend() {
    need net
    after firewall
}

start_pre() {
    ulimit -Sn 65535 2>/dev/null || true
}
EOF
    chmod +x /etc/init.d/snell
  else
    cat > /etc/systemd/system/snell.service <<'EOF'
[Unit]
Description=Official Snell v5 Proxy Server
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=snell
Group=snell
ExecStart=/usr/local/bin/snell-server -c /etc/snell/snell-server.conf
Restart=on-failure
RestartSec=3
LimitNOFILE=65535
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
NoNewPrivileges=true

[Install]
WantedBy=multi-user.target
EOF
  fi
}

start_snell_service() {
  if [ "$OS" = "alpine" ]; then
    rc-update add snell default >/dev/null 2>&1 || true
    if rc-service snell status >/dev/null 2>&1; then
      rc-service snell restart
    else
      rc-service snell start
    fi
    sleep 1
    if ! rc-service snell status >/dev/null 2>&1; then
      red "❌ Snell OpenRC 服务启动失败"
      return 1
    fi
  else
    systemctl daemon-reload
    systemctl enable snell >/dev/null
    systemctl restart snell
    if ! systemctl is-active --quiet snell; then
      systemctl status snell --no-pager || true
      red "❌ Snell systemd 服务启动失败"
      return 1
    fi
  fi
}

open_snell_firewall_port() {
  local port="$1"
  local proto
  local state_file="/etc/snell/.managed-firewall"
  local ufw_added=0 firewalld_added=0

  if [ -f "$state_file" ]; then
    close_snell_firewall_ports
  fi

  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q '^Status: active'; then
    for proto in tcp udp; do
      if ! ufw show added 2>/dev/null | grep -Eq "^ufw allow ${port}/${proto}([[:space:]]|$)"; then
        if ufw allow "$port/$proto" >/dev/null; then
          printf 'ufw|%s|%s\n' "$port" "$proto" >> "$state_file"
          ufw_added=1
        else
          yellow "⚠️ UFW 放行 $port/$proto 失败，请手动检查防火墙"
        fi
      fi
    done
  fi
  if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
    for proto in tcp udp; do
      if ! firewall-cmd --permanent --query-port="$port/$proto" >/dev/null 2>&1; then
        if firewall-cmd --permanent --add-port="$port/$proto" >/dev/null; then
          printf 'firewalld|%s|%s\n' "$port" "$proto" >> "$state_file"
          firewalld_added=1
        else
          yellow "⚠️ firewalld 放行 $port/$proto 失败，请手动检查防火墙"
        fi
      fi
    done
    if [ "$firewalld_added" -eq 1 ]; then
      firewall-cmd --reload >/dev/null
    fi
  fi

  if [ -s "$state_file" ]; then
    chmod 0600 "$state_file"
  else
    rm -f "$state_file"
  fi
  [ "$ufw_added" -eq 1 ] && green "✅ UFW 已放行 Snell 所需端口"
  [ "$firewalld_added" -eq 1 ] && green "✅ firewalld 已放行 Snell 所需端口"
  return 0
}

close_snell_firewall_ports() {
  local firewall port proto
  local state_file="/etc/snell/.managed-firewall"
  local reload_firewalld=0

  [ -f "$state_file" ] || return 0
  while IFS='|' read -r firewall port proto; do
    if ! is_valid_port "$port" || { [ "$proto" != "tcp" ] && [ "$proto" != "udp" ]; }; then
      continue
    fi
    case "$firewall" in
      ufw)
        if command -v ufw >/dev/null 2>&1; then
          ufw --force delete allow "$port/$proto" >/dev/null 2>&1 || true
        fi
        ;;
      firewalld)
        if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
          firewall-cmd --permanent --remove-port="$port/$proto" >/dev/null 2>&1 || true
          reload_firewalld=1
        fi
        ;;
    esac
  done < "$state_file"
  if [ "$reload_firewalld" -eq 1 ]; then
    firewall-cmd --reload >/dev/null 2>&1 || true
  fi
  rm -f "$state_file"
}

is_valid_port() {
  [[ "$1" =~ ^[0-9]{1,5}$ ]] && [ "$1" -ge 1 ] && [ "$1" -le 65535 ]
}

read_xray_port() {
  while true; do
    prompt_read "监听端口（默认 443）: " PORT || return 1
    PORT=${PORT:-443}
    if is_valid_port "$PORT"; then
      PORT=$((10#$PORT))
      return 0
    fi
    red "❌ 端口必须是 1-65535 之间的整数，请重新输入"
  done
}

prepare_xray_config() {
  local candidate
  mkdir -p /usr/local/etc/xray
  # BusyBox mktemp requires the XXXXXX placeholder at the end of the template.
  candidate=$(mktemp /usr/local/etc/xray/.candidate.XXXXXX) || return 1
  XRAY_CONFIG_CANDIDATE="$candidate.json"
  mv "$candidate" "$XRAY_CONFIG_CANDIDATE"
}

restart_xray_checked() {
  if [ "$OS" = "alpine" ]; then
    rc-service xray restart || return 1
    sleep 1
    rc-service xray status >/dev/null 2>&1 || return 1
    rc-update add xray default || return 1
  else
    systemctl daemon-reload || return 1
    systemctl restart xray || return 1
    sleep 1
    systemctl is-active --quiet xray || return 1
    systemctl enable xray || return 1
  fi
}

activate_xray_config() {
  local config=/usr/local/etc/xray/config.json backup=""

  if ! "$XRAY_BIN" run -test -config "$XRAY_CONFIG_CANDIDATE"; then
    rm -f "$XRAY_CONFIG_CANDIDATE"
    red "❌ Xray 配置验证失败，原配置和服务保持不变"
    return 1
  fi
  if [ -f "$config" ]; then
    backup=$(mktemp /usr/local/etc/xray/.backup.XXXXXX) || return 1
    if ! cp -p "$config" "$backup"; then
      rm -f "$backup" "$XRAY_CONFIG_CANDIDATE"
      return 1
    fi
  fi
  # The official systemd unit runs as nobody and must be able to read the config.
  chmod 0644 "$XRAY_CONFIG_CANDIDATE" || return 1
  mv -f "$XRAY_CONFIG_CANDIDATE" "$config" || return 1
  if ! restart_xray_checked; then
    if [ -n "$backup" ]; then
      mv -f "$backup" "$config" || return 1
      restart_xray_checked || true
    else
      rm -f "$config"
    fi
    red "❌ Xray 启动失败，已撤回新配置；请检查服务日志和端口占用"
    return 1
  fi
  [ -z "$backup" ] || rm -f "$backup"
  return 0
}

install_snell_v5() {
  local port remark psk ip surge_name surge_config yaml_name yaml_server yaml_psk yaml_config history_config

  SNELL_ALPINE_LOW_PORT_SUPPORTED=1
  sync_time_before_node_creation
  check_and_install_snell_server || return 1

  while true; do
    prompt_read "Snell 监听端口（默认 6160，TCP/UDP 同端口）: " port
    port=${port:-6160}
    if is_valid_port "$port" && { [ "$OS" != "alpine" ] || [ "$port" -ge 1024 ] || [ "$SNELL_ALPINE_LOW_PORT_SUPPORTED" -eq 1 ]; }; then
      break
    fi
    if is_valid_port "$port" && [ "$OS" = "alpine" ] && [ "$port" -lt 1024 ]; then
      red "❌ 当前 Alpine 文件系统无法授予低端口权限，请选择 1024-65535"
    else
      red "❌ 端口必须是 1-65535 之间的整数"
    fi
  done
  prompt_read "节点备注（默认 Snell-v5）: " remark
  remark=${remark:-Snell-v5}
  psk=$(openssl rand -hex 24)

  ensure_snell_user
  cat > /etc/snell/snell-server.conf <<EOF
[snell-server]
listen = 0.0.0.0:$port
psk = $psk
EOF
  chown root:snell /etc/snell/snell-server.conf
  chmod 0640 /etc/snell/snell-server.conf

  write_snell_service
  start_snell_service || return 1
  open_snell_firewall_port "$port"

  ip=$(get_public_ip)
  if [ -z "$ip" ]; then
    red "❌ 无法获取服务器公网 IPv4，请检查网络"
    return 1
  fi

  surge_name=$(printf '%s' "$remark" | tr ',=' '__')
  surge_config="$surge_name = snell, $ip, $port, psk=$psk, version=5, reuse=false"
  yaml_name=$(jq -Rn --arg v "$remark" '$v')
  yaml_server=$(jq -Rn --arg v "$ip" '$v')
  yaml_psk=$(jq -Rn --arg v "$psk" '$v')
  yaml_config=$(cat <<EOF
- name: $yaml_name
  type: snell
  server: $yaml_server
  port: $port
  psk: $yaml_psk
  version: 5
  udp: true
  reuse: false
EOF
)
  history_config=$(cat <<EOF
Surge:
$surge_config

YAML:
$yaml_config
EOF
)
  save_link_history "Snell v5" "$remark" "$history_config"

  green "✅ Snell v5 节点部署完成"
  green "协议参数: version=5, udp=true, reuse=false, TLS/obfs=关闭"
  echo
  yellow "Surge 配置（v5 UDP 自动启用）:"
  echo "$surge_config"
  echo
  yellow "YAML 配置:"
  echo "$yaml_config"
  read -rp "按任意键返回菜单..."
}

uninstall_snell_v5() {
  local remove_managed_user=0

  [ -f /etc/snell/.managed-user ] && remove_managed_user=1
  if [ "$OS" = "alpine" ]; then
    rc-service snell stop >/dev/null 2>&1 || true
    rc-update del snell default >/dev/null 2>&1 || true
    rm -f /etc/init.d/snell
  else
    systemctl stop snell >/dev/null 2>&1 || true
    systemctl disable snell >/dev/null 2>&1 || true
    rm -f /etc/systemd/system/snell.service
    systemctl daemon-reload >/dev/null 2>&1 || true
  fi

  close_snell_firewall_ports
  rm -rf /etc/snell
  rm -f /usr/local/bin/snell-server
  if [ "$remove_managed_user" -eq 1 ]; then
    if [ "$OS" = "alpine" ]; then
      deluser snell >/dev/null 2>&1 || true
      delgroup snell >/dev/null 2>&1 || true
    else
      userdel snell >/dev/null 2>&1 || true
      groupdel snell >/dev/null 2>&1 || true
    fi
  fi
  green "✅ Snell v5 已卸载"
  read -rp "按任意键返回菜单..."
}

generate_vless_enc_pair() {
  local xray_bin="$1"
  local output section

  output=$("$xray_bin" vlessenc 2>&1 || true)
  section=$(printf '%s\n' "$output" | awk '
    /Authentication: ML-KEM-768/ { flag=1; next }
    /^Authentication:/ && flag { flag=0 }
    flag { print }
  ')
  VLESS_DECRYPTION=$(printf '%s\n' "$section" | awk -F'"' '/"decryption":/ { print $4; exit }')
  VLESS_ENCRYPTION=$(printf '%s\n' "$section" | awk -F'"' '/"encryption":/ { print $4; exit }')

  if [ -z "$VLESS_DECRYPTION" ] || [ -z "$VLESS_ENCRYPTION" ]; then
    red "❌ 无法解析 xray vlessenc 的 ML-KEM-768 输出"
    echo "$output"
    exit 1
  fi
}

install_trojan_reality() {
  sync_time_before_node_creation
  check_and_install_xray
  XRAY_BIN=$(command -v xray || echo "/usr/local/bin/xray")
  read_xray_port
  read -rp "节点备注（如：trojanNode）: " REMARK
  choose_reality_domain "$XRAY_BIN"

  PASSWORD=$(openssl rand -hex 8)
  KEYS=$($XRAY_BIN x25519)
  PRIV_KEY=$(printf '%s\n' "$KEYS" | awk -F': ' '/Private(Key| key)/ {print $2; exit}')
  PUB_KEY=$(printf '%s\n' "$KEYS" | awk -F': ' '/PublicKey|Public key|Password \(PublicKey\)/ {print $2; exit}')
  if [ -z "$PRIV_KEY" ] || [ -z "$PUB_KEY" ]; then
    red "Failed to parse x25519 keypair. Please check Xray output."
    echo "$KEYS"
    exit 1
  fi
  SHORT_ID=$(head -c 4 /dev/urandom | xxd -p)

  mkdir -p /usr/local/etc/xray
  prepare_xray_config
  cat > "$XRAY_CONFIG_CANDIDATE" <<EOF
{
  "log": { "loglevel": "warning" },
  "inbounds": [{
    "port": $PORT,
    "protocol": "trojan",
    "settings": {
      "clients": [{ "password": "$PASSWORD", "email": $(jq -Rn --arg v "$REMARK" '$v')}]
    },
    "streamSettings": {
      "network": "tcp",
      "security": "reality",
      "realitySettings": {
        "show": false,
        "dest": "$SNI:443",
        "xver": 0,
        "serverNames": ["$SNI"],
        "privateKey": "$PRIV_KEY",
        "shortIds": ["$SHORT_ID"]
      }
    }
  }],
  "outbounds": [{ "protocol": "freedom" }]
}
EOF

  activate_xray_config || return 1
  IP=$(curl -s ipv4.ip.sb || curl -s ifconfig.me)
  LINK="trojan://$PASSWORD@$IP:$PORT?security=reality&sni=$SNI&pbk=$PUB_KEY&sid=$SHORT_ID&type=tcp&headerType=none#$(url_encode "$REMARK")"
  save_link_history "Trojan Reality" "$REMARK" "$LINK"
  green "✅ Trojan Reality 节点链接如下："
  echo "$LINK"
  read -rp "按任意键返回菜单..."
}

install_vless_enc_vision_flow() {
  sync_time_before_node_creation
  check_and_install_xray
  XRAY_BIN=$(command -v xray || echo "/usr/local/bin/xray")
  read_xray_port
  read -rp "节点备注: " REMARK
  generate_vless_enc_pair "$XRAY_BIN"

  UUID=$(cat /proc/sys/kernel/random/uuid)

  mkdir -p /usr/local/etc/xray
  prepare_xray_config
  cat > "$XRAY_CONFIG_CANDIDATE" <<EOF
{
  "log": { "loglevel": "warning" },
  "inbounds": [{
    "port": $PORT,
    "protocol": "vless",
    "settings": {
      "clients": [{ "id": "$UUID", "email": $(jq -Rn --arg v "$REMARK" '$v') , "flow": "xtls-rprx-vision"}],
      "decryption": "$VLESS_DECRYPTION"
    },
    "streamSettings": {
      "network": "tcp",
      "security": "none"
    }
  }],
  "outbounds": [{ "protocol": "freedom" }]
}
EOF

  activate_xray_config || return 1

  IP=$(get_public_ip)
  ENCRYPTION_PARAM=$(url_encode "$VLESS_ENCRYPTION")
  REMARK_PARAM=$(url_encode "$REMARK")
  LINK="vless://$UUID@$IP:$PORT?type=tcp&security=none&encryption=$ENCRYPTION_PARAM&flow=xtls-rprx-vision#$REMARK_PARAM"
  save_link_history "VLESS enc Vision flow" "$REMARK" "$LINK"
  green "✅ VLESS + enc + Vision flow 节点链接如下："
  echo "$LINK"
  read -rp "按任意键返回菜单..."
}

update_service_active() {
  if [ "$OS" = alpine ]; then
    rc-service "$1" status >/dev/null 2>&1
  else
    systemctl is-active --quiet "$1"
  fi
}

update_service_action() {
  if [ "$OS" = alpine ]; then
    rc-service "$1" "$2"
  else
    systemctl "$2" "$1"
  fi
}

backup_program_config() {
  local name="$1" path destination
  shift
  destination="$UPDATE_BACKUP_DIR/$name"
  mkdir -p "$destination" || return 1
  chmod 0700 "$destination" || return 1
  for path in "$@"; do
    if [ -e "$path" ]; then
      cp -a "$path" "$destination/" || return 1
    fi
  done
}

get_update_release() {
  local repository="$1" output="$2" release_url version
  if curl -fsSL --retry 2 --connect-timeout 10 --max-time 30 \
    "https://api.github.com/repos/$repository/releases/latest" -o "$output"; then
    version=$(jq -er 'select(.draft == false and .prerelease == false) |
      .tag_name | select(type == "string" and test("^v[0-9]+(\\.[0-9]+){1,3}$"))' "$output") || return 1
  else
    yellow "GitHub API 暂不可用，改用官方 latest 页面获取稳定版本" >&2
    release_url=$(curl -fsSL --retry 2 --connect-timeout 10 --max-time 30 \
      -o /dev/null -w '%{url_effective}' "https://github.com/$repository/releases/latest") || return 1
    version=${release_url##*/}
    [[ "$version" =~ ^v[0-9]+(\.[0-9]+){1,3}$ ]] || return 1
    [ "$release_url" = "https://github.com/$repository/releases/tag/$version" ] || return 1
    jq -n --arg tag "$version" '{tag_name:$tag,assets:[],fallback:true}' > "$output" || return 1
  fi
  printf '%s\n' "$version"
}

update_version_needed() {
  local current="${1#v}" latest="${2#v}"
  if [[ ! "$current" =~ ^[0-9]+(\.[0-9]+){1,3}$ ]]; then
    return 0
  fi
  [ "$current" != "$latest" ] && [ "$(printf '%s\n' "$current" "$latest" | sort -V | tail -n 1)" = "$latest" ]
}

download_update_asset() {
  local repository="$1" release="$2" asset="$3" output="$4" version="$5"
  local url digest actual
  url=$(jq -r --arg name "$asset" '.assets[] | select(.name == $name) | .browser_download_url' "$release") || return 1
  if [ -z "$url" ] && [ "$(jq -r '.fallback // false' "$release")" = true ]; then
    url="https://github.com/$repository/releases/download/$version/$asset"
  fi
  if [ "$url" != "https://github.com/$repository/releases/download/$version/$asset" ]; then
    red "❌ 更新文件下载地址不符合官方发布路径"
    return 1
  fi
  curl -fL --retry 2 --connect-timeout 10 --max-time 180 -o "$output" "$url" || return 1
  digest=$(jq -r --arg name "$asset" '.assets[] | select(.name == $name) | .digest // empty' "$release") || return 1
  if [[ "$digest" == sha256:* ]]; then
    digest=${digest#sha256:}
  elif [ "$repository" = XTLS/Xray-core ]; then
    curl -fsSL --retry 2 --connect-timeout 10 --max-time 30 "$url.dgst" -o "$output.dgst" || return 1
    digest=$(awk -F '= ' '/256=/ {gsub(/\r/, "", $2); print $2; exit}' "$output.dgst")
  else
    curl -fsSL --retry 2 --connect-timeout 10 --max-time 30 "$url.sha256" -o "$output.sha256" || return 1
    digest=$(awk 'NR==1 {print $1}' "$output.sha256")
  fi
  [[ "$digest" =~ ^[a-fA-F0-9]{64}$ ]] || return 1
  actual=$(sha256sum "$output" | awk '{print $1}') || return 1
  if [ "${actual,,}" != "${digest,,}" ]; then
    red "❌ 更新文件 SHA-256 校验失败"
    return 1
  fi
}

get_xray_update_arch() {
  case "$(uname -m)" in
    x86_64|amd64) echo 64 ;;
    i386|i486|i586|i686|x86) echo 32 ;;
    aarch64|arm64|armv8) echo arm64-v8a ;;
    armv5tel) echo arm32-v5 ;;
    armv6l) echo arm32-v6 ;;
    armv7|armv7l) echo arm32-v7a ;;
    mips) echo mips32 ;;
    mipsle|mipsel) echo mips32le ;;
    mips64le|mips64el) echo mips64le ;;
    mips64|ppc64|ppc64le|riscv64|s390x) uname -m ;;
    loongarch64) echo loong64 ;;
    *) return 1 ;;
  esac
}

restore_core_binaries() {
  local backup="$1" binary
  shift
  for binary in "$@"; do
    mv -f "$backup/$binary" "/usr/local/bin/$binary" || return 1
  done
}

apply_core_update() (
  local service="$1" staged="$2" backup binary temporary active=0 failed=0
  local old_capability=""
  shift 2
  backup=$(mktemp -d) || return 1
  trap 'rm -rf "$backup"' EXIT
  for binary in "$@"; do
    cp -p "/usr/local/bin/$binary" "$backup/$binary" || return 1
  done
  if [ "$service" = snell ] && [ "$OS" = alpine ]; then
    old_capability=$(getcap /usr/local/bin/snell-server 2>/dev/null | awk '{print $2}' || true)
  fi
  if update_service_active "$service"; then
    active=1
    update_service_action "$service" stop || return 1
  fi
  for binary in "$@"; do
    temporary=$(mktemp "/usr/local/bin/$binary.update.XXXXXX") || { failed=1; break; }
    if ! install -m 0755 "$staged/$binary" "$temporary" || \
      ! mv -f "$temporary" "/usr/local/bin/$binary"; then
      rm -f "$temporary"
      failed=1
      break
    fi
  done
  if [ "$failed" -eq 0 ] && [ -n "$old_capability" ]; then
    setcap "$old_capability" /usr/local/bin/snell-server || failed=1
  fi
  if [ "$failed" -eq 0 ] && [ "$active" -eq 1 ]; then
    if ! update_service_action "$service" start; then
      failed=1
    else
      sleep 2
      update_service_active "$service" || failed=1
    fi
  fi
  if [ "$failed" -eq 1 ]; then
    if [ "$active" -eq 1 ]; then
      update_service_action "$service" stop >/dev/null 2>&1 || true
    fi
    restore_core_binaries "$backup" "$@" || {
      trap - EXIT
      red "❌ 旧核心恢复失败，保留备份于 $backup，请检查磁盘权限"
      return 1
    }
    if [ -n "$old_capability" ]; then
      setcap "$old_capability" /usr/local/bin/snell-server || return 1
    fi
    if [ "$active" -eq 1 ]; then
      if ! update_service_action "$service" start || ! update_service_active "$service"; then
        red "❌ 已恢复旧核心，但服务未能恢复，请检查日志"
        return 1
      fi
    fi
    red "❌ $service 更新未成功，已恢复旧核心"
    return 1
  fi
)

prepare_update_backup() {
  local backup_dir
  mkdir -p /root/fast-vless-backups || return 1
  backup_dir=$(mktemp -d /root/fast-vless-backups/update.XXXXXX) || return 1
  chmod 0700 "$backup_dir" || return 1
  printf '%s\n' "$backup_dir"
}

update_xray_core() (
  local requested="${1:-}" work arch current asset version
  local backup_dir="${UPDATE_BACKUP_DIR:-}"
  if [ ! -x /usr/local/bin/xray ]; then
    yellow "跳过 Xray：尚未安装"
    return 2
  fi
  current=$(/usr/local/bin/xray version | awk 'NR==1 {print $2}') || return 1
  if [ -z "$requested" ] && [ "v$current" = "$XRAY_COMPAT_VERSION" ]; then
    green "Xray $XRAY_COMPAT_VERSION 兼容版已保留，跳过批量升级"
    return 0
  fi
  work=$(mktemp -d) || return 1
  trap 'rm -rf "$work"' EXIT
  arch=$(get_xray_update_arch) || return 1
  case "$requested" in
    ''|latest) version=$(get_update_release XTLS/Xray-core "$work/release.json") || return 1 ;;
    "$XRAY_COMPAT_VERSION")
      version="$XRAY_COMPAT_VERSION"
      jq -n '{assets:[],fallback:true}' > "$work/release.json" || return 1
      ;;
    *) return 1 ;;
  esac
  if [ "v$current" = "$version" ] || \
    { [ -z "$requested" ] && ! update_version_needed "$current" "$version"; }; then
    green "Xray $current 无需切换（目标版本 $version）"
    return 0
  fi
  green "正在切换 Xray: $current → $version"
  asset="Xray-linux-$arch.zip"
  download_update_asset XTLS/Xray-core "$work/release.json" "$asset" "$work/archive.zip" "$version" || return 1
  unzip -q "$work/archive.zip" -d "$work/staged" || return 1
  chmod +x "$work/staged/xray" || return 1
  [ "$("$work/staged/xray" version | awk 'NR==1 {print $2}')" = "${version#v}" ] || return 1
  if [ -f /usr/local/etc/xray/config.json ]; then
    if ! XRAY_LOCATION_ASSET=/usr/local/share/xray "$work/staged/xray" run -test -config /usr/local/etc/xray/config.json; then
      red "❌ 目标版本未通过现有配置检查，原核心和配置保持不变"
      return 1
    fi
  fi
  if [ -z "$backup_dir" ]; then
    backup_dir=$(prepare_update_backup) || return 1
  fi
  UPDATE_BACKUP_DIR="$backup_dir" backup_program_config xray /usr/local/etc/xray || return 1
  apply_core_update xray "$work/staged" xray || return 1
  green "✅ Xray 已切换为 $version；配置备份: $backup_dir/xray"
)

update_shadowsocks_rust() (
  local work flavor=gnu target current asset binary version
  if [ ! -x /usr/local/bin/ssserver ]; then
    yellow "跳过 shadowsocks-rust：尚未安装"
    return 2
  fi
  work=$(mktemp -d) || return 1
  trap 'rm -rf "$work"' EXIT
  [ "$OS" != alpine ] || flavor=musl
  target=$(get_shadowsocks_rust_target "$flavor") || return 1
  current=$(/usr/local/bin/ssserver --version | awk 'NR==1 {print $NF}') || return 1
  version=$(get_update_release shadowsocks/shadowsocks-rust "$work/release.json") || return 1
  if ! update_version_needed "$current" "$version"; then
    green "shadowsocks-rust $current 无需更新（官方稳定版 $version）"
    return 0
  fi
  green "正在更新 shadowsocks-rust: $current → $version ($target)"
  asset="shadowsocks-$version.$target.tar.xz"
  download_update_asset shadowsocks/shadowsocks-rust "$work/release.json" "$asset" "$work/archive.tar.xz" "$version" || return 1
  mkdir -p "$work/staged" || return 1
  tar -xJf "$work/archive.tar.xz" -C "$work/staged" || return 1
  for binary in ssserver sslocal; do
    chmod +x "$work/staged/$binary" || return 1
    [ "$("$work/staged/$binary" --version | awk 'NR==1 {print $NF}')" = "${version#v}" ] || return 1
  done
  backup_program_config shadowsocks /etc/shadowsocks || return 1
  apply_core_update shadowsocks "$work/staged" ssserver sslocal || return 1
  green "✅ shadowsocks-rust 已更新为 $version"
)

update_snell_core() (
  local work current version arch expected actual
  if [ ! -x /usr/local/bin/snell-server ]; then
    yellow "跳过 Snell：尚未安装"
    return 2
  fi
  work=$(mktemp -d) || return 1
  trap 'rm -rf "$work"' EXIT
  current=$(/usr/local/bin/snell-server -v 2>&1 | sed -nE 's/.*snell-server (v[0-9]+\.[0-9]+\.[0-9]+).*/\1/p' | head -n 1) || return 1
  if [[ "$current" != v5.* ]]; then
    red "❌ Snell 当前为 $current；本脚本仅维护 v5 系列"
    return 1
  fi
  curl -fsSL --retry 2 --connect-timeout 10 --max-time 30 \
    https://kb.nssurge.com/surge-knowledge-base/release-notes/snell.md -o "$work/releases.md" || return 1
  version=$(sed -nE 's/^### (v5\.[0-9]+\.[0-9]+)[[:space:]]*$/\1/p' "$work/releases.md" | sort -V | tail -n 1)
  [[ "$version" =~ ^v5\.[0-9]+\.[0-9]+$ ]] || return 1
  if ! update_version_needed "$current" "$version"; then
    green "Snell $current 无需更新（v5 稳定版 $version）"
    return 0
  fi
  arch=$(get_snell_arch) || return 1
  green "正在更新 Snell: $current → $version"
  curl -fL --retry 2 --connect-timeout 10 --max-time 180 \
    "$SNELL_DOWNLOAD_BASE/snell-server-$version-linux-$arch.zip" -o "$work/archive.zip" || return 1
  if [ "$version" = "$SNELL_VERSION" ]; then
    expected=$(get_snell_sha256 "$arch") || return 1
    actual=$(sha256sum "$work/archive.zip" | awk '{print $1}') || return 1
    [ "$expected" = "$actual" ] || return 1
  fi
  unzip -q "$work/archive.zip" -d "$work/staged" || return 1
  if [ "$OS" = alpine ]; then
    apk add --no-cache gcompat libstdc++ libgcc libcap-utils || return 1
    apk add --no-cache --virtual .snell-update-deps upx || return 1
    if ! upx -d "$work/staged/snell-server"; then
      apk del .snell-update-deps >/dev/null 2>&1 || true
      return 1
    fi
    apk del .snell-update-deps >/dev/null 2>&1 || return 1
  fi
  chmod +x "$work/staged/snell-server" || return 1
  [ "$("$work/staged/snell-server" -v 2>&1 | sed -nE 's/.*snell-server (v[0-9]+\.[0-9]+\.[0-9]+).*/\1/p' | head -n 1)" = "$version" ] || return 1
  backup_program_config snell /etc/snell || return 1
  apply_core_update snell "$work/staged" snell-server || return 1
  green "✅ Snell 已更新为 $version"
)

update_chrony_package() {
  local service=chronyd active=0 status=0 manager
  if ! command -v chronyc >/dev/null 2>&1; then
    yellow "跳过 Chrony：尚未安装"
    return 2
  fi
  if [ "$OS" = debian ] || [ "$OS" = ubuntu ]; then
    service=chrony
  fi
  update_service_active "$service" && active=1
  backup_program_config chrony /etc/chrony /etc/chrony.conf /etc/chrony.d || return 1
  green "正在通过系统软件源更新 Chrony..."
  case "$OS" in
    debian|ubuntu)
      if ! apt-get update || ! DEBIAN_FRONTEND=noninteractive apt-get \
        -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold \
        install --only-upgrade -y chrony; then
        status=1
      fi
      ;;
    centos|rhel|rocky|almalinux|ol)
      if command -v dnf >/dev/null 2>&1; then manager=dnf; else manager=yum; fi
      "$manager" upgrade -y chrony || status=1
      ;;
    alpine)
      if ! apk update || ! apk upgrade chrony; then status=1; fi
      if apk info -e chrony-openrc >/dev/null 2>&1; then
        apk upgrade chrony-openrc || status=1
      fi
      ;;
    *) return 1 ;;
  esac
  if [ "$active" -eq 1 ]; then
    update_service_action "$service" restart || return 1
    sleep 2
    update_service_active "$service" || return 1
  elif update_service_active "$service"; then
    update_service_action "$service" stop || return 1
  fi
  [ "$status" -eq 0 ] || return 1
  chronyc --version || return 1
  green "✅ Chrony 软件包更新完成（版本由系统软件源决定）"
}

update_all_programs() {
  local updater result success=0 skipped=0 failed=0
  local UPDATE_BACKUP_DIR
  UPDATE_BACKUP_DIR=$(prepare_update_backup) || return 1
  for updater in update_xray_core update_shadowsocks_rust update_snell_core update_chrony_package; do
    if "$updater"; then
      success=$((success + 1))
    else
      result=$?
      if [ "$result" -eq 2 ]; then
        skipped=$((skipped + 1))
      else
        failed=$((failed + 1))
        red "❌ 本项更新失败，继续检查其他程序"
      fi
    fi
  done
  echo "更新结果：成功/无需更新 $success，未安装跳过 $skipped，失败 $failed"
  echo "本次更新前的配置备份: $UPDATE_BACKUP_DIR"
  [ "$failed" -eq 0 ]
}

#====== 主菜单 ======
if [ "${1:-}" = --xray-latest ]; then
  update_xray_core latest
  exit 0
fi

while true; do
  clear
  green "======= VLESS Reality 一键脚本V6.4正式版 by L.H.X ======="
  echo "1) 安装并配置 VLESS Reality Vision节点"  
  echo "2）生成Trojan Reality节点"
  echo "3) 生成 VLESS 中转链接"
  echo "4) 开启 BBR 加速"
  echo "5) 检查 IP 纯净度 & 流媒体解锁"
  echo "6) Ookla Speedtest 测试"
  echo "7) 卸载 Xray"
  echo "8) 查看历史节点链接"
  echo "9) 安装并配置 SS2022 节点"
  echo "10) 安装并配置 VLESS + enc + Vision flow 节点"
  echo "11) 卸载 SS2022"
  echo "12) 安装 Chrony 并同步系统时间"
  echo "13) 安装并配置 Snell v5 节点"
  echo "14) 卸载 Snell v5"
  echo "15) 一键更新 Xray / SS-rust / Snell / Chrony"
  echo "16) 回退 Xray 到 $XRAY_COMPAT_VERSION（保留现有节点）"
  echo "0) 退出"
  echo
  read -rp "请选择操作: " choice

  case "$choice" in
    1)
      select_reality_xray || break
      sync_time_before_node_creation
      if ! check_and_install_xray "$XRAY_REALITY_VERSION"; then
        read -rp "Xray 安装或切换失败，按回车返回菜单..."
        continue
      fi
      XRAY_BIN=$(command -v xray || echo "/usr/local/bin/xray")
      read_xray_port
      read -rp "节点备注: " REMARK
      choose_reality_domain "$XRAY_BIN"
      UUID=$(cat /proc/sys/kernel/random/uuid)
      KEYS=$($XRAY_BIN x25519)
      PRIV_KEY=$(printf '%s\n' "$KEYS" | awk -F': ' '/Private(Key| key)/ {print $2; exit}')
      PUB_KEY=$(printf '%s\n' "$KEYS" | awk -F': ' '/PublicKey|Public key|Password \(PublicKey\)/ {print $2; exit}')
      if [ -z "$PRIV_KEY" ] || [ -z "$PUB_KEY" ]; then
        red "Failed to parse x25519 keypair. Please check Xray output."
        echo "$KEYS"
        exit 1
      fi
      SHORT_ID=$(head -c 4 /dev/urandom | xxd -p)

      mkdir -p /usr/local/etc/xray
      prepare_xray_config
      cat > "$XRAY_CONFIG_CANDIDATE" <<EOF
{
  "log": { "loglevel": "warning" },
  "inbounds": [{
    "port": $PORT,
    "protocol": "vless",
    "settings": {
      "clients": [{ "id": "$UUID", "email": $(jq -Rn --arg v "$REMARK" '$v') , "flow": "xtls-rprx-vision"}],
      "decryption": "none"
    },
    "streamSettings": {
      "network": "tcp",
      "security": "reality",
      "realitySettings": {
        "show": false,
        "dest": "$SNI:443",
        "xver": 0,
        "serverNames": ["$SNI"],
        "privateKey": "$PRIV_KEY",
        "shortIds": ["$SHORT_ID"]
      }
    }
  }],
  "outbounds": [{ "protocol": "freedom" }]
}
EOF

      activate_xray_config || continue
      IP=$(curl -s ipv4.ip.sb || curl -s ifconfig.me)
      LINK="vless://$UUID@$IP:$PORT?type=tcp&encryption=none&security=reality&flow=xtls-rprx-vision&sni=$SNI&fp=chrome&pbk=$PUB_KEY&sid=$SHORT_ID#$(url_encode "$REMARK")"
      save_link_history "VLESS Reality Vision" "$REMARK" "$LINK"
      green "✅ 节点链接如下："
      echo "$LINK"
      reality_use_mlkem=true
      [ "$XRAY_REALITY_VERSION" != "$XRAY_COMPAT_VERSION" ] || reality_use_mlkem=false
      if save_vless_reality_client_config "$REALITY_CLIENT_CONFIG_FILE" "$reality_use_mlkem"; then
        green "✅ Mihomo / Koipy 客户端配置已保存: $REALITY_CLIENT_CONFIG_FILE"
        if [ "$reality_use_mlkem" = true ]; then
          yellow "Mihomo / Koipy 请导入此 YAML；普通 VLESS 链接无法携带 support-x25519mlkem768。"
        fi
        yellow "NAT 服务器请将链接地址及 YAML 的 server 改为服务商分配的公网入口地址。"
      else
        yellow "⚠️ 客户端 YAML 保存失败"
      fi
      read -rp "按任意键返回菜单..."
      ;;
    2)
      install_trojan_reality
      ;;
    3)
      read -rp "请输入原始 VLESS 链接: " old_link
      read -rp "请输入中转服务器地址（IP 或域名）: " new_server
      new_link=$(echo "$old_link" | sed -E "s#(@)[^:]+#\\1$new_server#")
      green "🎯 生成的新中转链接："
      echo "$new_link"
      read -rp "按任意键返回菜单..."
      ;;

    4)
	  cat > /etc/sysctl.conf << EOF
fs.file-max = 6815744
net.ipv4.tcp_no_metrics_save=1
net.ipv4.tcp_ecn=0
net.ipv4.tcp_frto=0
net.ipv4.tcp_mtu_probing=0
net.ipv4.tcp_rfc1337=0
net.ipv4.tcp_sack=1
net.ipv4.tcp_fack=1
net.ipv4.tcp_window_scaling=1
net.ipv4.tcp_adv_win_scale=1
net.ipv4.tcp_moderate_rcvbuf=1
net.core.rmem_max=33554432
net.core.wmem_max=33554432
net.ipv4.tcp_rmem=4096 87380 33554432
net.ipv4.tcp_wmem=4096 16384 33554432
net.ipv4.udp_rmem_min=8192
net.ipv4.udp_wmem_min=8192
net.ipv4.ip_forward=1
net.ipv4.conf.all.route_localnet=1
net.ipv4.conf.all.forwarding=1
net.ipv4.conf.default.forwarding=1
net.core.default_qdisc=fq
net.ipv4.tcp_congestion_control=bbr
net.ipv6.conf.all.forwarding=1
net.ipv6.conf.default.forwarding=1
EOF
	  sysctl -p && sysctl --system
      green "✅ BBR 加速已启用"
      read -rp "按任意键返回菜单..."
      ;;

    5)
      check_streaming_unlock
      ;;

    6)
      wget -q https://install.speedtest.net/app/cli/ookla-speedtest-1.2.0-linux-x86_64.tgz
      tar -zxf ookla-speedtest-1.2.0-linux-x86_64.tgz
      chmod +x speedtest
      ./speedtest --accept-license --accept-gdpr
      rm -f speedtest speedtest.5 speedtest.md ookla-speedtest-1.2.0-linux-x86_64.tgz
      read -rp "按任意键返回菜单..."
      ;;

    7)
      if [ "$OS" = "alpine" ]; then
	   	rc-service xray stop
        rc-update del xray
	  else
	  	systemctl stop xray
        systemctl disable xray
	  fi
      
      
      rm -rf /usr/local/etc/xray /usr/local/bin/xray
      green "✅ Xray 已卸载"
      read -rp "按任意键返回菜单..."
      ;;

    8)
      show_link_history
      ;;

    9)
      install_ss2022
      ;;

    10)
      install_vless_enc_vision_flow
      ;;

    11)
      uninstall_ss2022
      ;;

    12)
      if ! sync_time_with_chrony; then
        yellow "⚠️ 请检查网络、NTP 可达性，或容器是否具有调整系统时间的权限。"
      fi
      read -rp "按任意键返回菜单..."
      ;;

    13)
      install_snell_v5
      ;;

    14)
      uninstall_snell_v5
      ;;

    15)
      update_all_programs || true
      read -rp "按任意键返回菜单..."
      ;;

    16)
      if ! update_xray_core "$XRAY_COMPAT_VERSION"; then
        red "❌ Xray 未回退，请检查上方提示"
      fi
      read -rp "按回车返回菜单..."
      ;;

    0)
      exit 0
      ;;

    *)
      red "❌ 无效选项，请重试"
      sleep 1
      ;;
  esac
done
