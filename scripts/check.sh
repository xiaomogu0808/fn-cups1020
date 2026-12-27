#!/usr/bin/env bash
# 部署后自检：sudo bash scripts/check.sh
set -uo pipefail
INSTALL_DIR="${INSTALL_DIR:-/opt/cups-web}"
WEB_PORT="${WEB_PORT:-1180}"

printf '=== 1. Docker 与容器 ===\n'
docker info --format 'Docker Root Dir: {{.DockerRootDir}}' 2>&1 || true
docker ps --filter name=cups --format '{{.Names}}  {{.Status}}' 2>&1 || true

printf '\n=== 2. USB 打印机 ===\n'
docker exec cups lpinfo -v 2>/dev/null | grep -i 'HP/LaserJet' || echo '未检测到 HP LaserJet 1020 USB 设备'
docker exec cups ls -l /lib/firmware/hp/sihp1020.dl 2>/dev/null || echo '固件 sihp1020.dl 缺失'

printf '\n=== 3. CUPS 队列 ===\n'
docker exec cups lpstat -p -d 2>&1 || true
docker exec cups lpstat -l -p 2>/dev/null | grep -E 'Description:|Location:' || true
docker exec cups lpstat -v 2>/dev/null | grep 'device for' || true

printf '\n=== 4. AirPrint / mDNS 广播 ===\n'
systemctl is-active avahi-daemon.service 2>/dev/null || true
if command -v avahi-browse >/dev/null 2>&1; then
  avahi-browse -r -t _airprint._sub._ipp._tcp 2>/dev/null | grep -E '^=|^   (hostname|address|port|txt)' || echo '未发现 AirPrint 广播'
else
  echo 'avahi-browse 不可用，改用 avahi 服务日志确认：'
  journalctl -u avahi-daemon.service -n 40 --no-pager 2>/dev/null | grep 'successfully established' || echo '未发现 AirPrint 广播'
fi

printf '\n=== 5. 网页打印服务 ===\n'
curl -fsS "http://127.0.0.1:${WEB_PORT}/api/public-settings" 2>&1 || echo '网页服务未响应'

printf '\n=== 6. 宿主机规则与资源 ===\n'
cat /etc/udev/rules.d/99-hp-fw.rules 2>/dev/null || echo '缺少 udev 规则'
df -h / | tail -n 1
free -h | head -n 3
