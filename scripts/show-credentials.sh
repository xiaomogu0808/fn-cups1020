#!/usr/bin/env bash
# 查看部署后的登录凭据：sudo bash scripts/show-credentials.sh
set -uo pipefail
INSTALL_DIR="${INSTALL_DIR:-/opt/cups-web}"
WEB_PORT="${WEB_PORT:-1180}"
HOST_IP="${HOST_IP:-$(hostname -I 2>/dev/null | awk '{print $1}')}"

printf '=== 1. 网页打印页（家人使用，免登录）===\n'
printf '  http://%s:%s\n\n' "$HOST_IP" "$WEB_PORT"

printf '=== 2. 网页管理后台（cups-web）===\n'
printf '  http://%s:%s  （点右上角登录）\n' "$HOST_IP" "$WEB_PORT"
printf '  管理员账号：admin\n'
printf '  管理员密码：admin（容器默认值；首次登录后请在「用户管理」修改）\n'
if command -v docker >/dev/null 2>&1; then
  docker exec cups python3 -c '
import sqlite3
c = sqlite3.connect("/data/cups-web.db")
print("  当前后台用户：", [r[0] for r in c.execute("SELECT username FROM users")])
' 2>/dev/null || true
fi
printf '\n'

printf '=== 3. CUPS 管理页（631 队列/驱动管理）===\n'
printf '  http://%s:631\n' "$HOST_IP"
if [ -r "$INSTALL_DIR/.env" ]; then
  admin="$(grep -E '^CUPSADMIN=' "$INSTALL_DIR/.env" | cut -d= -f2-)"
  pass="$(grep -E '^CUPSPASSWORD=' "$INSTALL_DIR/.env" | cut -d= -f2-)"
  printf '  账号：%s\n' "${admin:-print}"
  printf '  密码：%s\n' "${pass:-<未找到 CUPSPASSWORD>}"
  printf '  文件：%s/.env（权限 600）\n' "$INSTALL_DIR"
else
  printf '  未找到 %s/.env，请确认部署目录（可用 INSTALL_DIR=... 指定）\n' "$INSTALL_DIR"
fi
printf '\n提示：请勿将 %s / 631 端口映射到公网。\n' "$WEB_PORT"
