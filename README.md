# Altare AFK

跨平台后台挂机工具，用于 `console.altare.gg/billing/rewards/afk`。不需要打开浏览器：程序每 30 秒发送一次心跳，会话过期时自动重新开始，并支持多账号、多浏览器凭证导入。

**第一次使用请看 [GUIDE.md](GUIDE.md)**，里面有每一步的详细操作和截图说明。

## 功能

- **多账号**：每个账号独立心跳、状态、积分统计
- **一键导入**：扫描 Firefox / Chrome / Edge / Brave / Chromium / Opera / Vivaldi / Safari 的已登录会话（含新版 Safari 的 WebsiteData 存储路径）；也可粘贴任意包含 Token / Tenant ID 的文本自动解析
- **自动反查 Tenant**：只有 Token 时调用 `GET /api/tenants` 自动补全
- **账号资料**：显示昵称、邮箱、Discord ID、头像（来自 `GET /api/user/me`）；抓到的资料会存到本地 `profiles-cache.json`，接口暂时失败时用缓存兜底显示
- **macOS 菜单栏应用**：点图标弹出主面板，带朝上箭头，点外部收起
- **统一主题**：浅色 / 深色 / 跟随系统，面板与设置共用一套配色
- **凭证自动同步**：每 30 分钟从浏览器重读 Token 并就地替换（设置里可关闭或手动「立即同步」）
- **服务器监控**：列出每个账号下的 Altare 服务器，实时显示运行中 / 已停止，附节点、地址和已停止时长；悬停可一键启动或重启，也可开启「掉线自动重启」
- **拖拽排序，悬停可删除**：账号顺序可拖动调整并持久化，鼠标悬停时出现删除按钮
- **设置面板内嵌**：外观、开机自启、运行开关、凭证同步、服务器监控、数据目录
- **每日奖励可选自动领取**

版本记录见 [CHANGELOG.md](CHANGELOG.md)。

## 目录

```
core/extract_accounts.py      多浏览器 / 文本凭证提取器
macos/Sources/*.swift         macOS 原生 App（SwiftUI）
macos/Resources/              App 图标、菜单栏图标
macos/build.sh                构建 Universal + Intel .app
windows/altare_gui.pyw        Windows 跨平台 tkinter GUI
windows/build_windows.bat     PyInstaller 打包
.github/workflows/build.yml   GitHub Actions 多平台构建
```

## 下载安装（不想自己编译）

### 方式一：Releases（推荐）

打开 [Releases](../../releases) 页面，下载最新版本的附件：

- `Altare-AFK-Universal.zip` — Apple 芯片 + Intel 通用版
- `Altare-AFK-Intel.zip` — Intel 专用版
- `Altare AFK.exe` — Windows 版

macOS 解压后把 App 拖进「应用程序」即可。首次打开如果提示“无法验证开发者”，右键 App → 打开，或在系统设置 → 隐私与安全性里点“仍要打开”。

### 方式二：Actions 构建产物

1. 打开 [Actions](../../actions/workflows/build.yml) 页面
2. 点最新一次成功的 `Build Altare AFK` 运行记录
3. 在页面底部 **Artifacts** 里下载 `macOS` 或 `Windows`

> Artifacts 需要登录 GitHub 才能下载，且保留 90 天；长期分发建议用 Releases。

> 第一次使用请看 [GUIDE.md](GUIDE.md)，其中有从浏览器获取凭证的详细步骤。

## 构建

### macOS（需要 Xcode 命令行工具）

```bash
./macos/build.sh
# 产物在 dist/Altare AFK (Universal).app 和 dist/Altare AFK (Intel).app
```

### Windows

```bat
windows\build_windows.bat
rem 产物在 windows\dist\Altare AFK.exe
```

GitHub Actions 会在 push 到 main 时自动构建两个平台的安装包并上传 Artifacts。

## 工作原理

- 鉴权：`Authorization: Bearer <token>`，token 即浏览器 localStorage 中的 `manhattan_token`（或 cookie `altare_session`）
- 心跳：`POST /api/tenants/{tenant}/rewards/afk/heartbeat`，每 30 秒
- 续期：`POST .../afk/start`，body `{}`（站点 `cap.enabled=false`，无需验证码）
- 状态：`GET /api/tenants/{tenant}/rewards`
- 资料：`GET /api/user/me`
- Tenant 反查：`GET /api/tenants`
- 响应码：`409` 已有会话视为正常；`400/404` 会话过期自动重启；`401/403` 凭证失效；`5xx/429` 指数退避
- 必须带浏览器 UA，否则 Cloudflare 1010 拦截

## macOS 权限说明

“扫描浏览器”需要读取 Firefox / Chrome / Edge 等浏览器在 `~/Library/Application Support` 里的配置。macOS TCC 会默认拒绝 App 访问其他应用的数据目录，表现为“未发现账号”。

解决办法：打开 **系统设置 → 隐私与安全性 → 完全磁盘访问**，把 `Altare AFK.app` 加进去并打开开关，然后重启 App。App 的错误提示里也有“权限设置”按钮可直接跳转。

如果不想授权，可以直接用“粘贴导入”：在浏览器开发者工具里复制 `manhattan_token` / `altare_selected_tenant_id`，整段贴进 App 即可。

## 数据位置

- macOS：`~/Library/Application Support/AltareAFK/`
- Windows：`%APPDATA%/AltareAFK/`

里面是 `accounts.json`（Token 等配置）和 `app.log`（macOS）。

## 许可证

MIT
