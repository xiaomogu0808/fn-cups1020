#!/usr/bin/env bash
# 在 cups 容器内执行：安装 foo2zjs 驱动、准备 sihp1020.dl 固件、创建两条 CUPS 队列。
# 用法（由 deploy.sh 调用）：
#   docker exec -i -e PRINTER_NAME="..." -e QUEUE_AIRPRINT="..." -e QUEUE_WEB="..." \
#     -e USB_SERIAL="..." cups bash -s < scripts/setup-queues.sh
set -euo pipefail

PRINTER_NAME="${PRINTER_NAME:-HP LaserJet 1020 Plus}"
QUEUE_AIRPRINT="${QUEUE_AIRPRINT:-HP_LaserJet_1020}"
QUEUE_WEB="${QUEUE_WEB:-HP1020Plus}"
USB_SERIAL="${USB_SERIAL:-}"
PPD_SRC="${PPD_SRC:-/tmp/hp1020.ppd}"
PPD_REF="/etc/cups/ppd/.hp1020-plus-template.ppd"

log() { printf '[setup-queues] %s\n' "$*"; }

# 确保容器 root 被 CUPS 识别为 @SYSTEM（否则 lpadmin/lpinfo 报 Forbidden）
CF=/etc/cups/cups-files.conf
if [ -f "$CF" ] && ! grep -qE '^[[:space:]]*SystemGroup[[:space:]]+.*root' "$CF"; then
  cp -n "$CF" "${CF}.bak-deploy" 2>/dev/null || true
  sed -i '/^[[:space:]]*SystemGroup/d' "$CF"
  echo 'SystemGroup root lpadmin' >> "$CF"
  log '已添加 SystemGroup root lpadmin，请重启 cupsd 后生效'
fi

# 1. 驱动与固件
if ! dpkg-query -W -f='${Status}' printer-driver-foo2zjs 2>/dev/null | grep -q 'install ok installed'; then
  log '安装 printer-driver-foo2zjs ...'
  DEBIAN_FRONTEND=noninteractive apt-get update -qq
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends printer-driver-foo2zjs
else
  log 'printer-driver-foo2zjs 已安装'
fi

FW=/lib/firmware/hp/sihp1020.dl
if [ ! -s "$FW" ]; then
  log '下载 HP LaserJet 1020 固件 sihp1020.dl ...'
  mkdir -p /lib/firmware/hp
  getweb 1020 || true
  if [ ! -s "$FW" ]; then
    log 'getweb 未生成固件，尝试从 quirinux.org 直接下载'
    curl -fsSL https://www.quirinux.org/printers/sihp1020.tar.gz -o /tmp/sihp1020.tar.gz
    tar -xzf /tmp/sihp1020.tar.gz -C /tmp
    find /tmp -name 'sihp1020.dl' -exec cp -f {} "$FW" \;
    rm -f /tmp/sihp1020.tar.gz
  fi
fi
[ -s "$FW" ] || { log '错误：无法获取 sihp1020.dl'; exit 1; }
log "固件就绪：$FW ($(stat -c %s "$FW") bytes)"

# 2. 发现 USB 设备 URI（lpinfo 受 CUPS 策略限制时回退读取 sysfs）
if [ -z "$USB_SERIAL" ]; then
  USB_URI=""
  USB_LINE="$(lpinfo -v 2>/dev/null | grep -i 'usb://HP/LaserJet%201020' | head -n1 || true)"
  if [ -n "$USB_LINE" ]; then
    USB_URI="$(printf '%s' "$USB_LINE" | awk '{print $2}')"
  else
    for d in /sys/bus/usb/devices/*; do
      [ -f "$d/idVendor" ] && [ "$(cat "$d/idVendor")" = "03f0" ] &&
      [ -f "$d/idProduct" ] && [ "$(cat "$d/idProduct")" = "2b17" ] || continue
      S="$(cat "$d/serial" 2>/dev/null || true)"
      if [ -n "$S" ]; then
        USB_URI="usb://HP/LaserJet%201020?serial=${S}"
      else
        USB_URI="usb://HP/LaserJet%201020"
      fi
      break
    done
  fi
  [ -n "$USB_URI" ] || {
    log '错误：未检测到 HP LaserJet 1020 USB 设备，请确认打印机已开机并连接 N1'
    lpinfo -v 2>&1 || true
    exit 1
  }
else
  USB_URI="usb://HP/LaserJet%201020?serial=${USB_SERIAL}"
fi
log "USB 设备 URI：$USB_URI"

# 3. 准备统一显示名称的 PPD 模板
[ -f "$PPD_SRC" ] || { log "错误：缺少 PPD 文件 $PPD_SRC"; exit 1; }
cp -f "$PPD_SRC" "$PPD_REF"
sed -i \
  -e "s#^\*ModelName:.*#*ModelName:     \"${PRINTER_NAME}\"#" \
  -e "s#^\*ShortNickName:.*#*ShortNickName: \"${PRINTER_NAME}\"#" \
  -e "s#^\*NickName:.*#*NickName:      \"${PRINTER_NAME}\"#" \
  "$PPD_REF"

# 4. 创建/更新两条队列（同一 USB 设备，避免并发打印）
for Q in "$QUEUE_AIRPRINT" "$QUEUE_WEB"; do
  if lpstat -p "$Q" >/dev/null 2>&1; then
    lpadmin -x "$Q"
  fi
  cp -f "$PPD_REF" "/etc/cups/ppd/${Q}.ppd"
  chown root:lp "/etc/cups/ppd/${Q}.ppd"
  chmod 640 "/etc/cups/ppd/${Q}.ppd"
  lpadmin -p "$Q" -E -v "$USB_URI" -P "/etc/cups/ppd/${Q}.ppd" \
    -D "$PRINTER_NAME" -L "Home" \
    -o printer-is-shared=true -o media=A4 -o sides=one-sided \
    -o pdftops-renderer-default=gs
  cupsaccept "$Q"
  cupsenable "$Q"
  log "队列就绪：$Q -> $USB_URI"
done

lpadmin -d "$QUEUE_WEB"

# 5. 尝试立即加载固件
if [ -x /usr/local/bin/hp-firmware-monitor ]; then
  /usr/local/bin/hp-firmware-monitor --once || log '固件监控 --once 未立即下发，后台监控将在 15 秒内重试'
fi

log 'CUPS 状态：'
lpstat -p -d
