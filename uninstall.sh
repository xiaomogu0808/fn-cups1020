#!/usr/bin/env bash
# 卸载 HP 1020 打印服务（默认保留数据备份，不直接删除）
# 用法：sudo bash uninstall.sh [--purge]
set -euo pipefail
INSTALL_DIR="${INSTALL_DIR:-/opt/cups-web}"
PURGE=0
[ "${1:-}" = "--purge" ] && PURGE=1

if [ "$(id -u)" -ne 0 ]; then
  exec sudo bash "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/uninstall.sh" "$@"
fi

TS="$(date +%Y%m%d%H%M%S)"
echo "将停止 cups 容器并移除 AirPrint/udev 配置；${INSTALL_DIR} 将重命名为 ${INSTALL_DIR}.bak-${TS}"
if [ "$PURGE" -eq 1 ]; then
  echo "已指定 --purge：所有备份目录与配置备份也将被删除，不可恢复！"
fi
printf '确认继续？[y/N] '
read -r ans || true
case "${ans:-N}" in [yY]*) ;; *) echo '已取消'; exit 0 ;; esac

if [ -f "$INSTALL_DIR/docker-compose.yml" ]; then
  (cd "$INSTALL_DIR" && (docker compose down || docker-compose down || true))
fi
[ -d "$INSTALL_DIR" ] && mv "$INSTALL_DIR" "${INSTALL_DIR}.bak-${TS}"
rm -f /etc/avahi/services/hp1020-airprint.service /etc/udev/rules.d/99-hp-fw.rules
systemctl restart avahi-daemon 2>/dev/null || true
udevadm control --reload-rules 2>/dev/null || true

for f in /etc/docker/daemon.json /etc/systemd/system/docker.service.d/override.conf; do
  last="$(ls -1t "${f}".bak-* 2>/dev/null | head -n1 || true)"
  if [ -n "$last" ]; then
    cp -a "$last" "$f"
    echo "已恢复 $f <- $last"
  fi
done
systemctl daemon-reload 2>/dev/null || true
systemctl restart docker 2>/dev/null || true

if [ "$PURGE" -eq 1 ]; then
  rm -rf "${INSTALL_DIR}.bak-${TS}"
  rm -f /etc/docker/daemon.json.bak-* /etc/systemd/system/docker.service.d/override.conf.bak-*
fi
echo '卸载完成。'
