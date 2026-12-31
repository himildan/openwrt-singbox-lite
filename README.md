# SingBox-Lite

一款需求简单，可自定义恐龙抗狼学习工具。

为 OpenWrt 路由器定制的极简 LuCI 插件，围绕 [sing-box](https://github.com/SagerNet/sing-box) 内核：只代理规则命中的站点（如 YouTube/Google），其余流量直连，不做大而全的代理面板。

## 功能

- **三种模式**：停用 / 自动模式（仅规则命中走代理）/ 全局（全部走代理）
- **节点选择**：URLTest 自动选低延迟，可勾选自定义节点组成测速池，也可手动固定节点
- **订阅管理**：多条订阅、白名单正则过滤、手动节点（分享链接一行一条）、统一自动更新开关与自定义天数间隔
  - 支持 sing-box JSON、Clash/mihomo YAML、base64、纯分享链接订阅（vless/vmess/ss/trojan/hy2/tuic/snell），自动识别格式；直连拉取失败自动经代理重试
- **自定义规则**：geosite / geoip / 域名后缀，出口可选代理或直连
- **自定义 DNS 规则**：每条规则独立 DNS 服务器（UDP/DoT/DoH/QUIC），可经代理或直连；内网域名自动走 dnsmasq
- **资源管理**：界面内更新 sing-box 内核与 geoip/geosite 规则集，内核/geo 目录可自定义，数据可一键备份/恢复，支持代理/镜像更新地址；已是最新版本会明确提示
- **日志**：后端 + 内核日志查看、清除、禁用开关
- **分片 / TLS 跳过证书验证**：可选，默认关闭
- **IPv6 支持开关与优先选择**（默认/优先 IPv4/优先 IPv6）

## 设计取向

- 内核/geo 默认放本机目录（`/etc/singbox-lite`、`/etc/singbox-lite/geo`），装好后可在「资源管理」按需改到 U 盘等路径；内核约 75MB，小闪存设备建议改到 U 盘。运行期文件（配置、缓存、日志）放 tmpfs，不频繁写存储
- 透明代理用 nftables tproxy（TCP+UDP），只拦截 LAN，WAN 入口（SSH 等）不受影响
- 分阶段启动 + fail-open：先起内核、探活通过后才开始拦截；探活失败自动停服务，LAN 保持直连，不会断网
- 后端为 ucode + shell，短暂运行不常驻；界面轮询低频、页面隐藏暂停

## 安装

需要 OpenWrt 25.12（apk 包管理）及依赖 `luci-base ucode curl kmod-nft-tproxy kmod-nft-socket ca-bundle`（安装时自动拉取）。

```sh
apk add --allow-untrusted luci-app_singbox-lite_<版本>.apk
```

安装后在 LuCI「服务 → SingBox Lite」中：

1. 「资源管理」点「更新 sing-box 内核」和「更新 geoip/geosite」
2. 「节点设置 → 订阅」添加订阅地址，点「更新订阅」
3. 「运行设置」选择自动模式，保存应用

默认规则：geosite `youtube google` 走代理、DNS 走 `8.8.8.8` 经代理，其余直连，可按需修改。

## 构建

使用对应固件版本的官方 OpenWrt SDK：

```sh
# 将 pkg/ 放入 SDK 的 package/luci-app-singbox-lite/
cp -r pkg <sdk>/package/luci-app-singbox-lite
cd <sdk>
echo 'CONFIG_PACKAGE_luci-app-singbox-lite=m' >> .config
make package/luci-app-singbox-lite/compile
# 产物在 bin/packages/<arch>/base/luci-app-singbox-lite-<版本>-r1.apk
```

包为架构无关（`PKGARCH:=all`，纯 JS/ucode/shell），内核在界面内按 arm64 musl 版下载；其他架构需自行调整内核下载地址。

### 内核二进制对应哪个官方包（以 RAX3000M 为例）

sing-box 内核来自官方 [SagerNet/sing-box](https://github.com/SagerNet/sing-box) Releases。选包看两个条件：CPU 架构 + libc 类型。

以 CMCC RAX3000M（mediatek/filogic，aarch64）+ 官方 OpenWrt 25.12 为例：架构是 arm64，OpenWrt 用 musl libc，所以对应官方包是：

```
sing-box-<版本>-linux-arm64-musl.tar.gz
# 如当前 1.14.11：sing-box-1.14.11-linux-arm64-musl.tar.gz
```

注意不要选不带 `-musl` 的 `linux-arm64` 包，那是 glibc 版，在 OpenWrt 上跑不起来。界面「资源管理 → 更新 sing-box 内核」自动下载的正是这个 musl 包，解压出其中的 `sing-box` 二进制放到内核目录（默认本机 `/etc/singbox-lite/`，可在「资源管理」修改）。手动放置时也一样：下载对应包、解压、把 `sing-box` 放到内核目录即可。

## 规则与 DNS 怎么填

「运行设置 → 规则」决定流量走代理还是直连，「运行设置 → DNS」决定命中的域名用哪个 DNS 服务器解析，两者独立对应、互不影响。每条规则选一种匹配类型：

- **geosite**：域名分类集合。只填分类名称（来自 [MetaCubeX/meta-rules-dat](https://github.com/MetaCubeX/meta-rules-dat) 规则库），不带前缀和文件后缀，多个用空格分隔。例：`youtube google`、`telegram`、`netflix`、`cn`（国内域名）
- **geoip**：IP 段分类集合，填法相同。例：`cn`（国内 IP）、`telegram`
- **域名后缀**：只填域名，如 `example.com`，匹配它本身和全部子域名（`www.example.com` 等）。填 `*.example.com` 或带路径的写法会自动规范化为 `example.com`；按 URL 路径匹配做不到（透明代理在域名/IP 层分流，看不到 HTTPS 路径）

新填的 geosite/geoip 名称，需要先到「资源管理」点「更新 geoip/geosite」下载对应的规则集文件，规则才会生效。

例：想让 YouTube/Google 走代理、其余直连（默认配置）——规则页一条 geosite `youtube google` 出口选代理；DNS 页一条 geosite `youtube google`，DNS 服务器填 `8.8.8.8`、经由选代理，这样这些域名也经代理解析。

## 目录结构

```
pkg/        OpenWrt 包源码（Makefile、LuCI 界面、后端 ucode、init 脚本）
tests/      离线解析/去重测试（假数据）
```

## 许可

GPL-3.0

- 数据备份/恢复：「资源管理」页「备份数据」一键下载 `singbox-lite_backup_日期-时间.json`（全部设置+节点），「恢复数据」上传该文件即可覆盖恢复并自动重启服务，删光数据后也能完整还原。备份含订阅地址与节点凭据，请妥善保管、不要外传。
  - 回滚：每次恢复覆盖前，后端会先把当前数据另存为 `/etc/singbox-lite/backup-before-restore.json`，只保留最近一次）。恢复错了时，用 WinSCP 等工具把该文件下载下来，再用「恢复数据」上传它，即可回到恢复前的状态。
