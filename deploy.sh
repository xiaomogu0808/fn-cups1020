#!/usr/bin/env bash
# HP LaserJet 1020 / 1020 Plus 在飞牛 fnOS 上的一键部署脚本
# 项目：https://github.com/xiaomogu0808/fn-cups1020
# 用法：git clone https://github.com/xiaomogu0808/fn-cups1020.git && cd fn-cups1020 && sudo bash deploy.sh [--host-ip YOUR_NAS_IP] [--yes]
set -euo pipefail

# ----------------------------- 默认参数 -----------------------------
INSTALL_DIR="/opt/cups-web"
WEB_PORT="1180"
IMAGE="hanxi/cups-web:latest"
PRINTER_NAME="HP LaserJet 1020 Plus"
QUEUE_AIRPRINT="HP_LaserJet_1020"   # iPhone AirPrint / Android Mopria
QUEUE_WEB="HP1020Plus"              # 网页打印 / Windows IPP
HOST_IP=""
USB_SERIAL=""
CUPS_ADMIN="admin"                  # CUPS 631 管理页账号
CUPS_PASS="admin"                   # CUPS 631 管理页密码（可用 --cups-password 修改）
DOCKER_FIX=1
GUEST_MODE=1
ASSUME_YES=0
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# ----------------------------- 参数解析 -----------------------------
usage() {
  cat <<'EOF'
用法: sudo bash deploy.sh [选项]

选项:
  --host-ip IP          N1 的局域网 IP（默认自动探测）
  --install-dir DIR     部署目录（默认 /opt/cups-web）
  --web-port PORT       网页打印端口（默认 1180）
  --image IMAGE         cups-web 镜像（默认 hanxi/cups-web:latest）
  --printer-name NAME   打印机显示名称（默认 "HP LaserJet 1020 Plus"）
  --queue-airprint NAME AirPrint/Android 队列（默认 HP_LaserJet_1020）
  --queue-web NAME      网页/Windows 队列（默认 HP1020Plus）
  --usb-serial SERIAL   强制指定 USB 序列号（默认自动发现）
  --cups-admin NAME     CUPS 631 管理页账号（默认 admin）
  --cups-password PASS  CUPS 631 管理页密码（默认 admin）
  --skip-docker-fix     跳过 Docker data-root 与 systemd override 修复
  --no-guest            不开启 cups-web 免登录访客模式
  -y, --yes             非交互模式（对所有提示采用默认值）
  -h, --help            显示帮助
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --host-ip)         HOST_IP="${2:-}"; shift 2 ;;
    --install-dir)     INSTALL_DIR="${2:-}"; shift 2 ;;
    --web-port)        WEB_PORT="${2:-}"; shift 2 ;;
    --image)           IMAGE="${2:-}"; shift 2 ;;
    --printer-name)    PRINTER_NAME="${2:-}"; shift 2 ;;
    --queue-airprint)  QUEUE_AIRPRINT="${2:-}"; shift 2 ;;
    --queue-web)       QUEUE_WEB="${2:-}"; shift 2 ;;
    --usb-serial)      USB_SERIAL="${2:-}"; shift 2 ;;
    --cups-admin)      CUPS_ADMIN="${2:-}"; shift 2 ;;
    --cups-password)   CUPS_PASS="${2:-}"; shift 2 ;;
    --skip-docker-fix) DOCKER_FIX=0; shift ;;
    --no-guest)        GUEST_MODE=0; shift ;;
    -y|--yes)          ASSUME_YES=1; shift ;;
    -h|--help)         usage; exit 0 ;;
    *) printf '未知参数: %s\n' "$1" >&2; usage; exit 1 ;;
  esac
done

# ----------------------------- 基础检查 -----------------------------
if [ "$(id -u)" -ne 0 ]; then
  exec sudo bash "$SCRIPT_DIR/deploy.sh" "$@"
fi

log()  { printf '\033[32m[deploy]\033[0m %s\n' "$*"; }
warn() { printf '\033[33m[warn]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[31m[error]\033[0m %s\n' "$*" >&2; exit 1; }

TS="$(date +%Y%m%d%H%M%S)"
backup_file() {
  local f="$1"
  [ -e "$f" ] || return 0
  local b="${f}.bak-${TS}"
  cp -a "$f" "$b"
  log "已备份 $f -> $b"
}

[ -d "$SCRIPT_DIR/templates" ] || die "缺少 templates 目录，请使用完整的仓库目录运行，而不是单独下载 deploy.sh"
command -v docker >/dev/null 2>&1 || die "未检测到 Docker。请先安装 Docker（飞牛应用中心或 apt 安装 docker-ce）后重试"

if docker compose version >/dev/null 2>&1; then
  COMPOSE=(docker compose)
elif command -v docker-compose >/dev/null 2>&1; then
  COMPOSE=(docker-compose)
else
  die "未检测到 Docker Compose 插件"
fi

if [ -z "$HOST_IP" ]; then
  HOST_IP="$(hostname -I 2>/dev/null | awk '{print $1}')"
  [ -n "$HOST_IP" ] || HOST_IP="$(ip -4 route get 1.1.1.1 2>/dev/null | awk 'for(i=1;i<=NF;i++) if($i=="src") print $(i+1)')"
fi
[ -n "$HOST_IP" ] || die "无法自动探测本机 IP，请用 --host-ip 指定"
if ! printf '%s' "$HOST_IP" | grep -qE '^([0-9]{1,3}\.){3}[0-9]{1,3}$'; then
  die "--host-ip 必须是真实 IPv4 地址（当前为「$HOST_IP」），请勿保留占位符文字"
fi
[ "$QUEUE_AIRPRINT" != "$QUEUE_WEB" ] || die "两个队列名必须不同"
if ! printf '%s' "$PRINTER_NAME" | LC_ALL=C grep -qE '^[[:print:]]+$'; then
  die "--printer-name 仅支持 ASCII 可打印字符（PPD 使用 ISOLatin1 编码，中文会导致 IPP 型号乱码及 iOS 发现异常），例如：HP LaserJet 1020 Plus Test"
fi

log "目标主机 IP: $HOST_IP | 部署目录: $INSTALL_DIR | 网页端口: $WEB_PORT"
if [ "$ASSUME_YES" -ne 1 ]; then
  printf '确认开始部署？[Y/n] '
  read -r ans || true
  case "${ans:-Y}" in [nN]*) log '已取消'; exit 0 ;; esac
fi

# ----------------------------- 1. 修复 Docker（fnOS 专用） -----------------------------
if [ "$DOCKER_FIX" -eq 1 ]; then
  log '步骤 1/7: 修复 Docker data-root 与开机重置问题'
  CURRENT_ROOT="$(docker info --format '{{.DockerRootDir}}' 2>/dev/null || true)"
  if [ -n "$CURRENT_ROOT" ] && [ "$CURRENT_ROOT" != "/var/lib/docker" ] && [ "$ASSUME_YES" -ne 1 ]; then
    warn "当前 Docker 数据目录为 $CURRENT_ROOT，改为 /var/lib/docker 后原有镜像/容器将不再显示"
    printf '是否继续？[y/N] '
    read -r ans || true
    case "${ans:-N}" in [yY]*) ;; *) log '跳过 Docker 修复'; DOCKER_FIX=0 ;; esac
  fi
  if [ "$DOCKER_FIX" -eq 1 ]; then
    backup_file /etc/docker/daemon.json
    mkdir -p /etc/docker
    cp -f "$SCRIPT_DIR/templates/daemon.json" /etc/docker/daemon.json
    if [ -d /usr/trim ] || [ -f /usr/trim/bin/wait_resolv_nameserver.sh ]; then
      mkdir -p /etc/systemd/system/docker.service.d
      backup_file /etc/systemd/system/docker.service.d/override.conf
      cp -f "$SCRIPT_DIR/templates/override.conf" /etc/systemd/system/docker.service.d/override.conf
      systemctl daemon-reload
    fi
    systemctl restart docker
    # 飞牛重启 docker.service 需要 5-15 秒，重启命令返回时守护进程往往尚未就绪
    DOCKER_READY=0
    NEW_ROOT=""
    for _ in $(seq 1 90); do
      if NEW_ROOT="$(docker info --format '{{.DockerRootDir}}' 2>/dev/null)"; then
        DOCKER_READY=1
        break
      fi
      sleep 1
    done
    [ "$DOCKER_READY" -eq 1 ] || die "重启 Docker 后守护进程未在 90 秒内就绪，请检查 journalctl -u docker.service"
    [ "$NEW_ROOT" = "/var/lib/docker" ] || die "Docker data-root 未生效：当前 $NEW_ROOT"
    log "Docker data-root 已确认：$NEW_ROOT"
  fi
fi

# ----------------------------- 2. 准备目录与凭据 -----------------------------
log '步骤 2/7: 准备部署目录与 CUPS 管理凭据'
mkdir -p "$INSTALL_DIR/etc/ppd" "$INSTALL_DIR/data" "$INSTALL_DIR/uploads" "$INSTALL_DIR/drivers" "$INSTALL_DIR/scans"
[ -n "$CUPS_ADMIN" ] && [ -n "$CUPS_PASS" ] || die "CUPS 账号与密码不能为空"
ENV_CHANGED=0
if [ ! -f "$INSTALL_DIR/.env" ]; then
  cat > "$INSTALL_DIR/.env" <<EOF
CUPSADMIN=${CUPS_ADMIN}
CUPSPASSWORD=${CUPS_PASS}
EOF
  chmod 600 "$INSTALL_DIR/.env"
  ENV_CHANGED=1
else
  OLD_ENV="$(cat "$INSTALL_DIR/.env")"
  {
    grep -vE '^(CUPSADMIN|CUPSPASSWORD)=' "$INSTALL_DIR/.env" 2>/dev/null || true
    printf 'CUPSADMIN=%s\nCUPSPASSWORD=%s\n' "$CUPS_ADMIN" "$CUPS_PASS"
  } > "$INSTALL_DIR/.env.new"
  mv -f "$INSTALL_DIR/.env.new" "$INSTALL_DIR/.env"
  chmod 600 "$INSTALL_DIR/.env"
  if [ "$OLD_ENV" != "$(cat "$INSTALL_DIR/.env")" ]; then ENV_CHANGED=1; fi
fi
log "CUPS 管理账号：${CUPS_ADMIN}    密码：${CUPS_PASS}"
if [ "$CUPS_PASS" = "admin" ]; then
  warn 'CUPS 管理页使用弱密码 admin/admin，仅适用于家庭内网，请勿暴露 631 端口到公网'
fi

backup_file "$INSTALL_DIR/docker-compose.yml"
sed -e "s#__IMAGE__#${IMAGE}#g" -e "s#__WEB_PORT__#${WEB_PORT}#g" \
  "$SCRIPT_DIR/templates/docker-compose.yml" > "$INSTALL_DIR/docker-compose.yml"

CUPSD_CHANGED=0
if [ ! -f "$INSTALL_DIR/etc/cupsd.conf" ] || ! cmp -s "$SCRIPT_DIR/templates/cupsd.conf" "$INSTALL_DIR/etc/cupsd.conf"; then
  backup_file "$INSTALL_DIR/etc/cupsd.conf"
  cp -f "$SCRIPT_DIR/templates/cupsd.conf" "$INSTALL_DIR/etc/cupsd.conf"
  CUPSD_CHANGED=1
fi
cp -f "$SCRIPT_DIR/templates/HP_LaserJet_1020.ppd" "$INSTALL_DIR/etc/ppd/HP_LaserJet_1020.ppd"

# ----------------------------- 3. 启动容器 -----------------------------
log '步骤 3/7: 启动 cups-web 容器'
if [ "$ENV_CHANGED" -eq 1 ]; then
  # .env 中的 CUPS 管理凭据变化时需重建容器，环境变量才会重新注入
  (cd "$INSTALL_DIR" && "${COMPOSE[@]}" up -d --force-recreate)
else
  (cd "$INSTALL_DIR" && "${COMPOSE[@]}" up -d)
fi

# cups-files.conf 不在挂载目录中，需在容器内确保 root 属于 CUPS @SYSTEM 组，
# 否则容器内的 lpadmin / lpinfo 会报 Forbidden
docker exec -u root cups bash -c '
  f=/etc/cups/cups-files.conf
  [ -f "$f" ] || : > "$f"
  cp -n "$f" "${f}.bak-deploy" 2>/dev/null || true
  if grep -q "^[[:space:]]*SystemGroup" "$f"; then
    sed -i "s/^[[:space:]]*SystemGroup.*/SystemGroup root lpadmin/" "$f"
  else
    echo "SystemGroup root lpadmin" >> "$f"
  fi
'
log '重启容器以加载 CUPS 策略'
docker restart cups >/dev/null
for _ in $(seq 1 40); do
  if docker exec cups lpstat -r 2>/dev/null | grep -q 'scheduler is running'; then break; fi
  sleep 1
done
docker exec cups lpstat -r | grep -q 'scheduler is running' || die 'CUPS 调度器未能启动，请查看 docker logs cups'

# ----------------------------- 4. 驱动、固件与队列 -----------------------------
log '步骤 4/7: 安装驱动、准备固件并创建打印队列'
docker cp "$INSTALL_DIR/etc/ppd/HP_LaserJet_1020.ppd" cups:/tmp/hp1020.ppd
docker exec -i \
  -e PRINTER_NAME="$PRINTER_NAME" \
  -e QUEUE_AIRPRINT="$QUEUE_AIRPRINT" \
  -e QUEUE_WEB="$QUEUE_WEB" \
  -e USB_SERIAL="$USB_SERIAL" \
  cups bash -s < "$SCRIPT_DIR/scripts/setup-queues.sh"

# ----------------------------- 5. cups-web 免登录与保留策略 -----------------------------
write_guest_settings() {
  docker exec cups python3 -c '
import sqlite3
con = sqlite3.connect("/data/cups-web.db")
for k, v in [("guest_mode", "1"), ("retention_days", "7"), ("save_history", "1")]:
    con.execute("INSERT OR REPLACE INTO settings (key, value) VALUES (?, ?)", (k, v))
con.commit()
con.close()' >/dev/null 2>&1
}
web_ready() { curl -fsS "http://127.0.0.1:${WEB_PORT}/api/public-settings" >/dev/null 2>&1; }
guest_on() { curl -fsS "http://127.0.0.1:${WEB_PORT}/api/public-settings" 2>/dev/null | grep -q '"guestMode":true'; }

if [ "$GUEST_MODE" -eq 1 ]; then
  log '步骤 5/7: 开启 cups-web 访客模式与 7 天保留策略'
  # 全新容器会异步初始化数据库，过早写入会被启动流程的默认值覆盖
  for _ in $(seq 1 60); do web_ready && break; sleep 1; done
  write_guest_settings
  for _ in $(seq 1 10); do guest_on && break; sleep 1; done
  if ! guest_on; then
    warn '首次写入被应用启动初始化覆盖，重启容器后重新写入'
    docker restart cups >/dev/null
    for _ in $(seq 1 60); do web_ready && break; sleep 1; done
    write_guest_settings
    for _ in $(seq 1 15); do guest_on && break; sleep 1; done
  fi
  guest_on || warn '访客模式未在接口中确认，可在网页设置中手动开启'
fi

# ----------------------------- 6. AirPrint 广播与 udev 规则 -----------------------------
log '步骤 6/7: 配置 AirPrint/mDNS 广播与固件 udev 规则'
if ! command -v avahi-daemon >/dev/null 2>&1 || [ ! -f /etc/avahi/avahi-daemon.conf ]; then
  if command -v apt-get >/dev/null 2>&1; then
    apt-get update -qq
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq avahi-daemon avahi-utils
  fi
fi
# 部分精简系统只有二进制而缺少默认配置与运行账户，逐一补齐
if [ ! -f /etc/avahi/avahi-daemon.conf ]; then
  mkdir -p /etc/avahi/services
  docker cp cups:/etc/avahi/avahi-daemon.conf /etc/avahi/avahi-daemon.conf 2>/dev/null || true
fi
chmod 644 /etc/avahi/avahi-daemon.conf 2>/dev/null || true
if ! id -u avahi >/dev/null 2>&1; then
  groupadd -r avahi 2>/dev/null || true
  useradd -r -g avahi -d /run/avahi-daemon -s /usr/sbin/nologin -c "Avahi mDNS daemon" avahi 2>/dev/null || true
fi
install -d -o avahi -g avahi -m 755 /run/avahi-daemon 2>/dev/null || true
# 精简系统可能缺少 D-Bus 策略，导致 avahi 无法取得 org.freedesktop.Avahi 名称
if [ ! -f /etc/dbus-1/system.d/avahi-dbus.conf ]; then
  cat > /etc/dbus-1/system.d/avahi-dbus.conf <<'EOF'
<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-BUS Bus Configuration 1.0//EN"
 "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
<busconfig>
  <policy user="root">
    <allow own="org.freedesktop.Avahi"/>
    <allow send_destination="org.freedesktop.Avahi"/>
    <allow receive_sender="org.freedesktop.Avahi"/>
  </policy>
  <policy user="avahi">
    <allow own="org.freedesktop.Avahi"/>
  </policy>
  <policy context="default">
    <allow send_destination="org.freedesktop.Avahi"/>
    <allow receive_sender="org.freedesktop.Avahi"/>
  </policy>
</busconfig>
EOF
  chmod 644 /etc/dbus-1/system.d/avahi-dbus.conf
  systemctl restart dbus >/dev/null 2>&1 || true
fi
backup_file /etc/avahi/services/hp1020-airprint.service
sed -e "s#__PRINTER_NAME__#${PRINTER_NAME}#g" \
    -e "s#__QUEUE_AIRPRINT__#${QUEUE_AIRPRINT}#g" \
    -e "s#__HOST_IP__#${HOST_IP}#g" \
    "$SCRIPT_DIR/templates/hp1020-airprint.service" > /etc/avahi/services/hp1020-airprint.service

backup_file /etc/udev/rules.d/99-hp-fw.rules
cp -f "$SCRIPT_DIR/templates/99-hp-fw.rules" /etc/udev/rules.d/99-hp-fw.rules
systemctl enable avahi-daemon >/dev/null 2>&1 || true
if ! systemctl restart avahi-daemon >/dev/null 2>&1; then
  warn '宿主机 avahi-daemon 启动失败，尝试停止容器内占用的 UDP 5353 服务'
  docker exec -u root cups bash -c 'pkill -f avahi-daemon || true' >/dev/null 2>&1 || true
  sleep 1
  if systemctl restart avahi-daemon >/dev/null 2>&1; then
    log 'avahi-daemon 已启动'
  else
    warn 'avahi-daemon 仍未启动，请检查 journalctl -u avahi-daemon.service'
  fi
fi
udevadm control --reload-rules

# ----------------------------- 7. 自检 -----------------------------
log '步骤 7/7: 自检'
echo '--- CUPS 队列 ---'
docker exec cups lpstat -p -d
echo '--- AirPrint 广播 ---'
if command -v avahi-browse >/dev/null 2>&1; then
  avahi-browse -r -t _airprint._sub._ipp._tcp 2>/dev/null | grep -E '^=|^   (hostname|address|port|txt)' || true
fi
echo '--- 网页服务 ---'
curl -fsS "http://127.0.0.1:${WEB_PORT}/api/public-settings" || true
echo

cat <<EOF
================== 部署完成 ==================
网页打印（家人免登录直接使用）：
  http://${HOST_IP}:${WEB_PORT}

iPhone / iPad（AirPrint 直连）：
  App 内「分享 -> 打印」-> 选择 "${PRINTER_NAME}"

Android（Mopria 直连）：
  系统设置中开启「默认打印服务」或安装 Mopria Print Service

Windows / 电脑（IPP 直连）：
  打印机地址：http://${HOST_IP}:631/printers/${QUEUE_WEB}
  驱动建议选择：Microsoft IPP Class Driver

================== 账号与密码 ==================
1) 网页打印页（家人使用，无需登录）：
   http://${HOST_IP}:${WEB_PORT}
   已开启访客模式，打开即可上传打印。

2) 网页管理后台（修改设置/用户/打印记录）：
   http://${HOST_IP}:${WEB_PORT}  点右上角登录
   默认管理员账号：admin
   默认管理员密码：admin
   ⚠ 首次登录后请立即在「用户管理」中修改密码。

3) CUPS 管理页（队列/驱动/打印机管理）：
   http://${HOST_IP}:631
   账号：${CUPS_ADMIN}
   密码：${CUPS_PASS}
   （如需修改：编辑 ${INSTALL_DIR}/.env 的 CUPSADMIN/CUPSPASSWORD 后重跑本脚本，
     或部署时使用 --cups-admin / --cups-password 参数）

随时重新查看：sudo bash scripts/show-credentials.sh

注意事项：
  1. 两条队列共用同一 USB 打印机，请勿并发打印。
  2. iPhone 若仍显示旧名称，在打印列表点「ⓘ -> 移除打印机」后重新发现。
  3. 系统更新后如 Docker data-root 被重置，重新执行本脚本即可恢复。
  4. 请勿将 1180 / 631 端口映射到公网。
==============================================
EOF
