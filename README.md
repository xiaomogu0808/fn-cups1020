# fnOS + HP LaserJet 1020 / 1020 Plus 三端无线打印一键部署

在飞牛 NAS（fnOS，本篇实测为 N1 / Debian arm64）上，用单个 Docker 容器同时提供：

| 终端 | 方式 | 入口 |
|---|---|---|
| 家人手机 / 电脑（零操作） | 网页上传打印，免登录 | `http://YOUR_NAS_IP:1180` |
| iPhone / iPad | 原生 AirPrint 直连 | 系统「分享 → 打印」 |
| Android | Mopria / 默认打印服务直连 | 系统打印面板 |
| Windows / macOS 电脑 | IPP 网络打印机 | `http://YOUR_NAS_IP:631/printers/HP1020Plus` |

全部配置均来自一套在飞牛 N1 上实测通过的环境；部署脚本幂等、自动备份原有配置，默认使用统一的 CUPS 管理凭据 `admin` / `admin`（可用 `--cups-admin` / `--cups-password` 覆盖），仓库本身不包含任何真实账号或密码。

---

## 1. 工作原理与关键约束

HP LaserJet 1020 / 1020 Plus 属于 **host-based（GDI）打印机**：机身没有内置 PostScript/PDF 解释器，必须由主机在打印前把页面转换成 ZjStream 数据，并在打印机上电/重启后向设备下发固件 `sihp1020.dl`。这解释了本方案中的几个必要组件：

```
                      ┌──────────────────────────────────────────────┐
  iPhone AirPrint ────┤ 宿主机 avahi-daemon（AirPrint / _ipp._tcp）  │
  Android Mopria ─────┤  → rp=printers/HP_LaserJet_1020              │
  Windows IPP ────────┤  → http://YOUR_NAS_IP:631/printers/HP1020Plus       │
  手机浏览器 ──────────┤  → http://YOUR_NAS_IP:1180  (cups-web)              │
                      └───────────────────┬──────────────────────────┘
                                          │ host 网络 631 / 1180
                      ┌───────────────────▼──────────────────────────┐
                      │ Docker 容器 cups (hanxi/cups-web)             │
                      │  ├─ CUPS + foo2zjs 驱动 + A4 PPD              │
                      │  ├─ pdftops-renderer-default=gs (Ghostscript) │
                      │  ├─ hp-firmware-monitor（15s 轮询固件）       │
                      │  └─ cups-web（上传/预览/访客/7 天清理）       │
                      └───────────────────┬──────────────────────────┘
                                          │ usb://HP/LaserJet%201020
                                          │ /dev/bus/usb + c 189:* rmw
                      ┌───────────────────▼──────────────────────────┐
                      │ HP LaserJet 1020 Plus (USB 直连 N1)           │
                      └──────────────────────────────────────────────┘
```

核心设计决策：

1. **两条 CUPS 队列指向同一个 USB 设备**：`HP_LaserJet_1020` 供 iPhone/Android 使用，AirPrint 广播的 `rp` 指向它；`HP1020Plus` 供网页上传与 Windows IPP 使用。两条队列的 `printer-info`、`printer-make-and-model`、PPD `*NickName` 统一为显示名称，避免 iOS 打印详情出现空名称或很长的驱动串。**注意：同一 USB 设备不能并发打印，请避免同时下发任务。**
2. **禁止回环设备 URI**：不要使用 `dnssd://` 指向本机广播作为队列设备，否则会形成本机到本机的回环并堵塞打印；必须是 `usb://HP/LaserJet%201020?serial=...`。
3. **固件自动化**：容器内 `/usr/local/bin/hp-firmware-monitor` 每 15 秒检查并重传 `sihp1020.dl`；宿主机 udev 规则在 USB 插入时调用其 `--once` 模式，实现打印机断电重启后自动恢复。
4. **fnOS 系统更新兼容**：飞牛的 `dockermgr --prepare-docker-config` 会在每次启动时把 Docker `data-root` 重置为 `/vol1/docker`；该 btrfs 路径上 SQLite 写入存在 `Operation not permitted` 问题。通过 systemd drop-in 清空该 `ExecStartPre`，并将 `data-root` 固定到 `/var/lib/docker`。

---

## 2. 环境要求

- 飞牛 fnOS（Debian 12/13，arm64 或 x86_64），已安装 Docker 与 Compose 插件
- HP LaserJet 1020 / 1020 Plus，USB 线直连 N1，打印机已开机
- 设备 USB VID/PID：`03f0:2b17`（`lsusb` 可确认）
- 局域网内 iPhone / Android / 电脑与 N1 互通，同网段且开启 mDNS/组播
- N1 本体 eMMC 建议保留 ≥ 2 GiB 空闲（镜像约 795 MB，展开后 `/var/lib/docker` 约 1.6 GiB）

本方案不依赖外网下载固件以外的资源，固件通过 `printer-driver-foo2zjs` 自带的 `getweb 1020`（源 `quirinux.org`）在容器首次部署时获取并缓存。

---

## 3. 一键部署（推荐）

在 N1 上执行（SSH 登录，或使用飞牛终端）：

```bash
git clone https://github.com/xiaomogu0808/fn-cups1020.git
cd fn-cups1020
sudo bash deploy.sh
```

若您 Fork 了本仓库，请把上面地址中的 `xiaomogu0808` 换成自己的 GitHub 用户名。文档中的尖括号（如 `YOUR_NAS_IP`）均表示需要替换的占位符，直接复制命令时请勿保留尖括号。

**参数校验**：脚本会检查 `--host-ip` 必须为合法 IPv4，且 `--printer-name` 仅允许 ASCII 可打印字符。后者是因为模板 PPD 使用 `ISOLatin1` 编码，中文名称会导致 IPP `printer-make-and-model` 乱码并可能影响 iOS 发现；如需区分主备两台设备，请使用纯英文名称，例如 `HP LaserJet 1020 Plus Test`。

脚本会依次完成 7 步，并在执行前备份所有将被修改的现有配置：

1. 修复 Docker `data-root` 与 systemd override（可用 `--skip-docker-fix` 跳过）
2. 创建 `/opt/cups-web` 目录，写入 CUPS 管理凭据到 `.env`（权限 600；默认 `CUPSADMIN=admin`、`CUPSPASSWORD=admin`，可用参数覆盖；凭据变化时自动重建容器生效）
3. `docker compose up -d` 启动 `cups` 容器
4. 容器内安装 `printer-driver-foo2zjs`、下载 `sihp1020.dl`、自动发现 USB 序列号、加载统一名称的 PPD、建立两条队列
5. 开启 cups-web 免登录访客模式、设置 7 天记录保留
6. 写入宿主机 avahi AirPrint 服务与 udev 固件规则，重启 avahi
7. 自检并输出三端连接地址

可选参数：

```bash
sudo bash deploy.sh --host-ip YOUR_NAS_IP --web-port 1180 --yes
sudo bash deploy.sh --printer-name "HP LaserJet 1020 Plus" --usb-serial YOUR_SERIAL
sudo bash deploy.sh --skip-docker-fix        # 已自行处理 Docker 时
sudo bash deploy.sh --no-guest               # 需要用户登录网页时
```

部署后自检：

```bash
sudo bash scripts/check.sh
```

### 3.1 账号与密码说明（三个入口，两套账号）

| 入口 | 地址 | 账号 / 密码 | 说明 |
|---|---|---|---|
| 网页打印页（家人使用） | `http://YOUR_NAS_IP:1180` | **无需登录** | 已开启访客模式，打开即可上传打印 |
| 网页管理后台（cups-web） | `http://YOUR_NAS_IP:1180` 右上角登录 | `admin` / `admin` | 容器首次初始化的默认管理员。**首次登录后请立即在「用户管理」修改密码**；`guest` 账号由访客模式自动管理 |
| CUPS 管理页（队列/驱动/打印机） | `http://YOUR_NAS_IP:631` | `admin` / `admin` | 默认与网页后台一致。可用 `--cups-admin` / `--cups-password` 或修改 `/opt/cups-web/.env` 后重跑脚本调整；⚠ 弱密码仅适合家庭内网 |

- 查看当前凭据或修改后确认：

  ```bash
  sudo bash scripts/show-credentials.sh
  # 或
  sudo grep -E 'CUPSADMIN|CUPSPASSWORD' /opt/cups-web/.env
  ```

- 网页后台的 `admin` 与 CUPS 631 的 `admin` 目前用户名和默认密码相同，但属于两套独立体系：前者存于 cups-web 的 SQLite（`users` 表），后者是容器内的系统账号 `admin`（`lpadmin` 组，由 `.env` 在容器首次启动时创建）。修改其中一套不会影响另一套。
- 两者均只应在家庭内网使用，请勿把 1180 / 631 暴露到公网。

---

## 4. 手动分步教程（理解每一步的作用）

如不希望运行一键脚本，可按下列顺序手工操作。以下命令**必须以 root 执行**：请先运行 `sudo -i` 切换到 root（提示符变为 `root@fnnas:~#`），或在每条命令前加 `sudo`。若用普通用户直接运行 `systemctl daemon-reload`，会触发 polkit 认证并要求 root 密码，导致认证失败。

### 4.1 固定 Docker 数据目录

```bash
mkdir -p /etc/systemd/system/docker.service.d
cat > /etc/docker/daemon.json <<'JSON'
{
  "data-root": "/var/lib/docker",
  "live-restore": true,
  "log-driver": "json-file",
  "log-opts": { "max-file": "5", "max-size": "100m" },
  "proxies": {},
  "registry-mirrors": [
    "https://docker.fnnas.com",
    "https://registry.hub.docker.com"
  ]
}
JSON
cat > /etc/systemd/system/docker.service.d/override.conf <<'INI'
[Service]
ExecStartPre=
ExecStartPre=-/usr/trim/bin/wait_resolv_nameserver.sh
INI
systemctl daemon-reload && systemctl restart docker
docker info --format '{{.DockerRootDir}}'   # 应为 /var/lib/docker
```

### 4.2 部署 cups-web 容器

```bash
mkdir -p /opt/cups-web/{etc/ppd,data,uploads,drivers,scans}
cd /opt/cups-web
cat > .env <<'ENV'
CUPSADMIN=admin
CUPSPASSWORD=admin
ENV
chmod 600 .env
# 复制 templates/docker-compose.yml 与 templates/cupsd.conf 到当前目录
docker compose up -d
```

`cupsd.conf` 中已包含关键保留与轮转策略：

```ini
MaxLogSize 1048576
PreserveJobHistory 604800
PreserveJobFiles 86400
Listen 0.0.0.0:631
Browsing Yes
BrowseLocalProtocols dnssd
ServerAlias *
DefaultEncryption Never
```

### 4.3 安装驱动、固件并建立队列

```bash
docker exec -it cups bash
apt-get update
apt-get install -y --no-install-recommends printer-driver-foo2zjs
getweb 1020                      # 生成 /lib/firmware/hp/sihp1020.dl
lpinfo -v | grep -i 'HP/LaserJet' # 确认 usb://HP/LaserJet%201020?serial=xxxx
```

将 PPD 模板复制到 `/etc/cups/ppd/HP_LaserJet_1020.ppd` 和 `/etc/cups/ppd/HP1020Plus.ppd`，并确保显示名称一致：

```ppd
*ModelName:     "HP LaserJet 1020 Plus"
*ShortNickName: "HP LaserJet 1020 Plus"
*NickName:      "HP LaserJet 1020 Plus"
```

建立队列（将 `<SERIAL>` 替换为实际序列号，或直接运行 `scripts/setup-queues.sh`）：

```bash
for Q in HP_LaserJet_1020 HP1020Plus; do
  lpadmin -p "$Q" -E \
    -v "usb://HP/LaserJet%201020?serial=YOUR_SERIAL" \
    -P "/etc/cups/ppd/${Q}.ppd" \
    -D "HP LaserJet 1020 Plus" -L "Home" \
    -o printer-is-shared=true -o media=A4 -o sides=one-sided \
    -o pdftops-renderer-default=gs
  cupsaccept "$Q" && cupsenable "$Q"
done
lpadmin -d HP1020Plus
```

`pdftops-renderer-default=gs` 用于避免 Poppler 灰度转换警告导致部分 PDF 输出异常，由 Ghostscript 统一渲染。

### 4.4 开启 cups-web 访客模式

访问 `http://YOUR_NAS_IP:1180`，使用 cups-web 管理员账号 `admin` / `admin` 登录，在「设置」中开启 **访客模式（免登录）**，保留历史与上传文件设为 7 天。也可在容器首次启动后直接写入数据库并重启一次：

```bash
docker exec cups python3 -c '
import sqlite3
c = sqlite3.connect("/data/cups-web.db")
for k, v in [("guest_mode","1"),("retention_days","7"),("save_history","1")]:
    c.execute("INSERT OR REPLACE INTO settings (key, value) VALUES (?, ?)", (k, v))
c.commit()'
docker restart cups
```

### 4.5 配置 AirPrint / Mopria 广播

在宿主机写入 `/etc/avahi/services/hp1020-airprint.service`（模板见 `templates/`）：

```xml
<service-group>
  <name replace-wildcards="yes">HP LaserJet 1020 Plus</name>
  <service>
    <type>_ipp._tcp</type>
    <subtype>_airprint._sub._ipp._tcp</subtype>
    <subtype>_universal._sub._ipp._tcp</subtype>
    <port>631</port>
    <txt-record>txtvers=1</txt-record>
    <txt-record>qtotal=1</txt-record>
    <txt-record>rp=printers/HP_LaserJet_1020</txt-record>
    <txt-record>ty=HP LaserJet 1020 Plus</txt-record>
    <txt-record>URF=none</txt-record>
    <txt-record>pdl=application/pdf</txt-record>
    <txt-record>adminurl=http://YOUR_NAS_IP:631/printers/HP_LaserJet_1020</txt-record>
  </service>
</service-group>
```

替换 `YOUR_NAS_IP` 为实际 IP，然后：

```bash
systemctl enable --now avahi-daemon
systemctl restart avahi-daemon
avahi-browse -r -t _airprint._sub._ipp._tcp   # 应看到唯一一条服务
```

`_airprint._sub._ipp._tcp` 供 iOS AirPrint 发现，`_universal._sub._ipp._tcp` 与 `pdl=application/pdf` 供 Android Mopria 识别。`URF=none` 表示该队列不走 AirPrint 的 URF 光栅格式，而是由 CUPS 侧统一转换。

### 4.6 配置打印机重启后自动上传固件

```bash
cat > /etc/udev/rules.d/99-hp-fw.rules <<'UDEV'
ACTION=="add", SUBSYSTEM=="usb", ATTR{idVendor}=="03f0", ATTR{idProduct}=="2b17", RUN+="/usr/bin/docker exec cups /usr/local/bin/hp-firmware-monitor --once"
UDEV
udevadm control --reload-rules
```

容器内后台监控每 15 秒检查固件状态，与 udev 的 `--once` 通过 `/run/hp-firmware-monitor.lock` 互斥，不会重复写设备。

---

## 5. 三端连接指南

### 5.1 手机网页版（推荐给家人）

直接打开 `http://YOUR_NAS_IP:1180`。访客模式下无需登录即可上传 PDF、Office、图片、OFD、TXT 并打印。身份证打印功能在浏览器本地通过 Web Worker + WASM 合并预览，首次使用需下载约 14 MB 组件，高分辨率照片首次合成会偏慢；二次使用有缓存，建议上传前适当压缩照片。

### 5.2 iPhone / iPad（AirPrint 直连）

在任意支持分享的应用中点「分享 → 打印 → 选择打印机」，选择 `HP LaserJet 1020 Plus`。无需安装 App，也不经过网页版。

若出现「名称为空 / 没有默认打印机 / 只显示型号」：

- 服务端需保证 `printer-info`、`printer-make-and-model`、PPD `*NickName`、avahi 服务名与 `ty` 一致（本脚本已全部统一）；
- iOS 的「名称」是首次发现时缓存的本地别名，服务端修改后不会自动刷新。在打印列表点该打印机右侧「ⓘ → 移除打印机」，重新发现并选择正确条目，打印一次即可恢复默认打印机。

### 5.3 Android（Mopria 直连）

进入「设置 → 连接/蓝牙和设备 → 打印」，开启系统默认打印服务，或安装 **Mopria Print Service**。在同一 WiFi 下打开支持打印的应用，选择 `HP LaserJet 1020 Plus`。avahi 中的 `pdl=application/pdf` 是安卓识别的关键字段。

### 5.4 Windows 电脑（IPP）

「设置 → 蓝牙和其他设备 → 打印机和扫描仪 → 添加打印机」，选择「我需要的打印机不在列表中」→「使用 TCP/IP 地址或主机名添加打印机」→ 输入：

```
http://YOUR_NAS_IP:631/printers/HP1020Plus
```

驱动选择 **Microsoft IPP Class Driver**（不要选 HP LaserJet 1020 原生 GDI 驱动；原生驱动会向 CUPS 发送 GDI 数据并导致任务卡在「正在将数据发送到打印机」）。添加后打印测试页即可。

---

## 6. 排障手册（实测案例）

| 现象 | 根因 | 处理 |
|---|---|---|
| 系统更新后 CUPS 与容器全部消失 | 飞牛更新执行 `apt purge -y docker ...` 并重装，原容器随之消失 | 重新运行 `deploy.sh`；systemd override 可防止 `data-root` 被 `dockermgr` 重置，但系统大版本更新后仍需复核 `/etc/docker/daemon.json` 与 override |
| Docker 启动报 `/vol1/docker/volumes/metadata.db: operation not permitted` | `/vol1` btrfs 映射下 SQLite 写入受限；`dockermgr` 每次启动重置 `data-root` | 切换 `data-root` 至 `/var/lib/docker` 并添加 systemd override |
| CUPS 管理页 `631` 打不开 | 容器未运行或 `cupsd.conf` 未监听 `0.0.0.0:631` | 确认容器状态与 `Listen 0.0.0.0:631`、`ServerAlias *` |
| iPhone 任务提交后无反应、队列堵塞 | 队列设备 URI 为 `dnssd://` 指向本机广播，形成回环 | 改为真实 `usb://HP/LaserJet%201020?serial=...`，`cupsenable` / `cupsaccept` |
| 打印机断电重启后任务卡住 | host-based 固件丢失 | udev + `hp-firmware-monitor` 自动重传 `sihp1020.dl`；必要时 `cupsenable HP1020Plus` |
| udev 日志报旧脚本失败 | 旧部署规则指向已消失的 `/vol1/1000/Docker/cups/hp-fw-upload.sh` | 替换为容器内 `hp-firmware-monitor --once` |
| Windows 打印卡在「正在发送数据」 | HP 原生 GDI 驱动与 CUPS IPP 不兼容 | 改用 Microsoft IPP Class Driver |
| 拔掉 N1 的 U 盘后是否有影响 | Docker 与打印服务全部位于 eMMC，U 盘仅作扩展存储卷 | 无影响；如需扩容请参考下方硬件建议 |

常用诊断命令：

```bash
sudo bash scripts/check.sh
docker logs --tail 100 cups
docker exec cups tail -n 30 /var/log/cups/access_log
docker exec cups tail -n 30 /var/log/cups/error_log
tail -n 30 /var/log/cups/hp-firmware.log
```

---

## 7. 维护、备份与卸载

**自动清理**：CUPS 作业历史保留 7 天（`PreserveJobHistory 604800`）、作业文件保留 1 天（`PreserveJobFiles 86400`）、日志轮转 1 MB；cups-web 上传文件与打印记录保留 7 天；Docker 日志 `max-size 100m × 5`。

**定期备份**（建议在飞牛计划任务中每周执行）：

```bash
tar -czf "/vol2/backup/cups-web-$(date +%F).tar.gz" /opt/cups-web \
  /etc/avahi/services/hp1020-airprint.service \
  /etc/udev/rules.d/99-hp-fw.rules \
  /etc/docker/daemon.json \
  /etc/systemd/system/docker.service.d/override.conf
```

**卸载**：`sudo bash uninstall.sh` 会停止容器、将 `/opt/cups-web` 重命名为带时间戳的备份目录、移除 avahi 与 udev 配置并恢复可找到的最近配置备份；加 `--purge` 才会彻底删除备份，默认不删数据。

---

## 8. 安全与硬件建议

- **访客模式仅适用于可信家庭内网**。请勿将 `1180` 或 `631` 端口映射到公网；如需远程使用，应通过 VPN 或反向代理加认证。
- 脚本生成的 CUPS 管理密码保存在 `/opt/cups-web/.env`（600），不会写入仓库或日志。
- 飞牛 N1 仅配 7.3 GiB eMMC 与 **USB 2.0** 接口，当前可用空间约 3.0 GiB、可用内存约 942 MiB。 cups-web 单个服务占用约 1.6 GiB 磁盘，适合再部署 1–2 个轻量容器。
- 若计划扩展更多 Docker 应用，推荐接入 **带独立供电的 2.5 英寸 SATA SSD + USB 硬盘盒**：Docker 留在 eMMC 保证打印服务稳定，仅将大体积数据目录挂载到外接盘。插入新硬盘前注意飞牛存储管理会初始化（格式化）磁盘，务必先备份盘内数据。

---

## 9. 文件清单

| 文件 | 说明 |
|---|---|
| `deploy.sh` | 一键部署主脚本（幂等、自动备份、参数化） |
| `uninstall.sh` | 卸载脚本（默认保留数据备份） |
| `scripts/setup-queues.sh` | 容器内驱动、固件与双队列初始化 |
| `scripts/check.sh` | 部署后自检 |
| `scripts/show-credentials.sh` | 查看网页打印、cups-web 后台与 CUPS 631 的登录入口及账号密码 |
| `templates/docker-compose.yml` | cups-web 容器编排 |
| `templates/cupsd.conf` | CUPS 主配置（监听、共享、日志与作业保留） |
| `templates/HP_LaserJet_1020.ppd` | 统一显示名称的 A4 foo2zjs PPD |
| `templates/hp1020-airprint.service` | 宿主机 avahi AirPrint / Mopria 广播 |
| `templates/99-hp-fw.rules` | USB 插入自动加载固件的 udev 规则 |
| `templates/daemon.json` | fnOS 可用的 Docker data-root 与日志轮转配置 |
| `templates/override.conf` | 阻止 `dockermgr` 重置 Docker 配置的 systemd drop-in |

## 10. 附录：第二台 N1 实测复盘（一键部署失败原因与修复）

首版脚本在第一台 N1 上可用，但在第二台精简版飞牛 N1 上完整实测时暴露了 9 类问题。以下按发生顺序记录根因与固化修复，**所有修复均已合入当前 `deploy.sh`、`scripts/setup-queues.sh` 与 `templates/cupsd.conf`**。

| # | 阶段 / 报错 | 根因 | 固化修复 |
|---|---|---|---|
| 1 | 复制 README 命令报 `your-account: No such file or directory` | 文档中 `<your-account>` 是占位符，Shell 将 `<` 解释为输入重定向 | README 改为真实仓库地址，其余占位符统一为 `YOUR_NAS_IP` |
| 2 | 手工执行 4.1 报 `daemon.json: Permission denied`、`polkit Authentication failed` | 以普通用户写 `/etc` 并直接调用 `systemctl`，触发 polkit 要求 root 密码；且 `sudo cat > file` 的重定向仍由普通用户 Shell 打开 | README 明确标注须 `sudo -i`；一键脚本内部自动提权 |
| 3 | `git clone` 报 `HTTP/2 stream 1 was not closed cleanly` | 国内网络访问 GitHub 的 HTTP/2 链路不稳定 | 文档提供 `git -c http.version=HTTP/1.1 clone --depth 1`、ZIP 下载与本地传输备选 |
| 4 | `lpinfo: Forbidden`，误报「未检测到 HP LaserJet 1020 USB 设备」 | `cupsd.conf` 将 `CUPS-Get-Devices` 归入 `@SYSTEM` 管理员权限块 | 模板中放开 `CUPS-Get-Devices`；`setup-queues.sh` 增加 sysfs USB 发现回退 |
| 5 | `lpadmin: Forbidden` | 精简系统 CUPS 的 `SystemGroup` 不含 `root`，容器内 root 不被识别为 `@SYSTEM` | `deploy.sh` 在容器内写入 `SystemGroup root lpadmin` 并重启容器加载 |
| 6 | 访客模式写入数据库后变为 `guest_mode=0`、`retention_days=0` | 步骤 5 写入后立即 `docker restart cups`，cups-web 启动时以默认值重置 `settings` 表 | 移除该重启；写库后直接轮询 `/api/public-settings` 确认 |
| 7 | `avahi-daemon.service` 启动失败：`Failed to open file '/etc/avahi/avahi-daemon.conf'` | 精简系统只有 avahi 二进制与 service，缺失主配置文件 | 自动从 `cups` 容器复制 `avahi-daemon.conf` 并设 644，必要时 apt 安装 `avahi-daemon avahi-utils` |
| 8 | `Failed to find user 'avahi'` | 缺失 `avahi` 系统用户/组及 `/run/avahi-daemon` | 自动 `groupadd -r avahi` / `useradd -r` 并创建运行目录 |
| 9 | `not allowed to own the service "org.freedesktop.Avahi"` | 缺失 `/etc/dbus-1/system.d/avahi-dbus.conf`，D-Bus 拒绝注册 Avahi 服务名 | 自动写入标准 D-Bus 策略并重启 `dbus` |
| 10 | 卸载后重装，`systemctl restart docker` 后报 `Cannot connect to the Docker daemon` | 飞牛 `docker.service` 重启需 5–15 秒，脚本在重启命令返回后立即执行 `docker info`，形成时序竞态 | 重启后轮询 `docker info` 最多 90 秒，确认守护进程就绪再继续 |
| 11 | 全新容器重装后 `guest_mode` 仍为 `0` | 容器刚启动时 cups-web 异步初始化数据库，过早写入 `settings` 表会被启动流程的默认值覆盖 | 先等待 `/api/public-settings` 就绪再写库；若仍失败则重启容器一次并重新写入，不再二次重启 |
| 12 | 部署日志出现 `grep: /etc/cups/cups-files.conf: No such file or directory` | 新版镜像默认不带 `cups-files.conf` | 写 `SystemGroup` 前先创建空文件，消除报错噪音 |

另外两项使用层面的实测发现：

- **中文打印机名称**：`--printer-name "HP LaserJet 1020 Plus (测试)"` 在 PPD（`ISOLatin1`）生成的 `printer-make-and-model` 中变成乱码 `æµè¯`，并影响 iOS 服务发现。脚本现强制校验名称仅含 ASCII 可打印字符，建议用 `HP LaserJet 1020 Plus Test` 区分主备机。
- **占位符原样传入**：用户执行 `--host-ip 第二台N1的IP` 导致 `adminurl` 写入字面文字。脚本现校验 `--host-ip` 必须为合法 IPv4，避免无效广播记录。

最终在第二台（第二台 N1 的 IP）的验证结果：容器与两条队列 idle、`guestMode: true`、`avahi-daemon` active 且注册 `HP LaserJet 1020 Plus Test`、电脑侧 mDNS 查询收到来自 第二台 N1 的 IP 的广播响应、3 个打印任务全部 `completed`。iPhone 端若仍显示旧条目，需在打印列表「ⓘ → 移除打印机」后重新发现（见 5.2 节）。

---

## 11. 致谢与许可

- [hanxi/cups-web](https://github.com/hanxi/cups-web)：网页上传打印服务与 `hp-firmware-monitor`
- [foo2zjs](http://foo2zjs.rkkda.com/) / Debian `printer-driver-foo2zjs`：HP 1020 ZjStream 驱动与 `getweb`
- PPD 来自 Foomatic / OpenPrinting（GPL），固件 `sihp1020.dl` 版权归 Hewlett-Packard，本仓库不包含固件二进制，部署时由 `getweb 1020` 获取

本仓库脚本与文档以 MIT 许可证发布，详见 [LICENSE](LICENSE)。
