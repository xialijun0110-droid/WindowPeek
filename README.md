# 星期五 · WindowPeek

星期五是一款 macOS 菜单栏工具。按 <kbd>⌥ Tab</kbd> 切换窗口，按 <kbd>⌥ ⇧ A</kbd> 截图、标注和打码。按住 <kbd>Shift</kbd> 拖动文件，还能压缩图片或合并 PDF。

开发时可以一键启动一组本地服务，在屏幕顶部查看 Codex 和 Claude Code 的任务进度。开会时可以录音转文字，结束后点选任意一句转写文本，回听对应的录音。

**[下载最新版](https://github.com/xialijun0110-droid/WindowPeek/releases/latest)** · macOS 14 及以上 · 支持 Apple 芯片和 Intel

[打开星期五](#打开星期五) · [设置导航](#设置导航) · [文件处理轮盘](#文件处理轮盘) · [本地开发服务中心](#本地开发服务中心) · [录音转文字](#录音转文字) · [AI 任务灵动岛](#ai-任务灵动岛) · [应用深度卸载](#应用深度卸载) · [工作区](#一键工作区) · [中转站](#文件中转站) · [端口管理](#端口管理) · [截图贴图](#截图贴图) · [窗口管理](#窗口管理) · [剪贴板](#剪贴板历史) · [菜单栏监控](#菜单栏监控)

<details>
<summary>安装、旧版升级与首次打开提示</summary>

<!-- release:start -->
**[下载星期五 2.6.1](https://github.com/xialijun0110-droid/WindowPeek/releases/download/v2.6.1/WindowPeek-2.6.1.dmg)** · macOS 14 及以上 · Apple 芯片和 Intel 通用版 · [版本说明与 SHA-256](https://github.com/xialijun0110-droid/WindowPeek/releases/tag/v2.6.1)

## 安装

1. 如果「应用程序」里已有 `WindowPeek.app`，请先保存贴图并退出旧版。确认没有同名应用后，将旧版重命名为 `星期五.app`，避免保留两份。
2. 打开 DMG，把 `星期五.app` 拖入「应用程序」。升级时选择「替换」，然后推出安装盘。
3. 在「应用程序」里双击 **星期五**。如果看到“Apple 无法验证”，按下方说明处理。
4. 在星期五设置中按需开启「屏幕录制」和「辅助功能」。若权限未生效，退出并重新打开应用。

从 1.1.3 或更早版本升级时，macOS 可能需要重新授权。若系统开关已打开但应用仍显示「去开启」，请先退出星期五，在「隐私与安全性」中移除相应权限下的旧记录，再添加「应用程序」里的新版并按需开启。

## 首次打开提示“Apple 无法验证”

星期五 2.6.1 使用固定的自签名证书，尚未获得 Apple Developer ID 签名和公证。以下两种方法任选其一，仅适用于从[本项目发布页](https://github.com/xialijun0110-droid/WindowPeek/releases/tag/v2.6.1)下载、确认可信的版本。**若提示应用已损坏、含恶意软件或将损害电脑，请停止安装。**

**通过系统设置打开（推荐）**

在提示框点「完成」，一小时内前往「系统设置 → 隐私与安全性」，向下滚动找到星期五，点「仍要打开」，再按提示确认。详见 [Apple 操作说明](https://support.apple.com/zh-cn/guide/mac-help/mh40616/mac)。

**通过终端处理（仅限 2.6.1）**

先确认应用已放在 `/Applications/星期五.app`。打开「终端」，复制下面一整行，粘贴并按回车。

```sh
(app="/Applications/星期五.app"; [ ! -L "$app" ] && /usr/bin/codesign --verify --deep --strict --all-architectures -R='(cdhash H"c571e9cb40d628ff98f64b1ac24568686f433001" or cdhash H"c8b5039e91d628ffacd0457ec1209c38eab22a76") and identifier "io.github.xialijun0110-droid.WindowPeek" and certificate leaf = H"f4907714befe29f3128c9e526d49f0c5d62bb5d3"' "$app" && /usr/bin/xattr -drs com.apple.quarantine "$app")
```

这行命令会检查应用是否完整，并核对 2.6.1 的代码签名哈希。只有校验通过，才会移除星期五应用包的下载隔离标记。Mac 的全局安全检查会保持开启，应用仍未经 Apple 公证。

执行成功后，回到「应用程序」双击星期五（星期五.app）。若校验失败，请停止操作并核对下载来源和版本。若提示权限不足，请使用上面的系统设置方法，无需加 `sudo`。
<!-- release:end -->

</details>

## 打开星期五

首次启动时，星期五会打开设置窗口。关闭窗口后，应用仍在菜单栏运行。单击屏幕右上方的 <picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/status-icon-dark.png"><img src="docs/screenshots/status-icon.png" width="20" height="18" alt="星期五圆形 F 图标"></picture> **F 图标**，可以直接选工具，也可以点菜单底部的「设置…」。

**找不到 F，或单击后没有弹出菜单？** 如果星期五已在运行，打开访达的「应用程序」，再次双击「星期五」即可调出设置窗口。也可以用聚焦搜索（Spotlight）找到「星期五」，按 <kbd>Return</kbd> 打开。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/status-menu-dark.png">
    <img src="docs/screenshots/status-menu.png" width="223" alt="星期五菜单，设置入口在检查更新上方">
  </picture>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/settings-ready-dark.png">
    <img src="docs/screenshots/settings-ready.png" width="599" alt="通用设置显示系统权限已就绪，下方可设置登录启动与自动检查更新">
  </picture>
</p>

<details>
<summary>首次授权、菜单快捷键与深浅色原图</summary>

在「设置 → 通用」按需开启权限。「屏幕录制」用于显示窗口缩略图和截图，「辅助功能」用于操作窗口和自动粘贴。两项都开启后，页面顶部会显示「系统权限已就绪」。

菜单里的快捷键会随你的设置变化。剪贴板历史默认关闭，启用前菜单中会显示「设置剪贴板历史…」。

| 页面 | 浅色 | 深色 |
| --- | --- | --- |
| 菜单栏 | [查看浅色](docs/screenshots/status-menu.png) | [查看深色](docs/screenshots/status-menu-dark.png) |
| 权限待开启 | [查看浅色](docs/screenshots/general.png) | [查看深色](docs/screenshots/general-dark.png) |
| 权限已就绪 | [查看浅色](docs/screenshots/settings-ready.png) | [查看深色](docs/screenshots/settings-ready-dark.png) |

</details>

> 截图使用示例数据。多数截图会跟随系统外观切换，也可以展开对应章节查看深浅色原图。

## 设置导航

在左侧选分类，在顶部切换工具。比如要改文件处理轮盘的触发键，先选「文件与剪贴板」，再点「文件处理轮盘」。只要设置窗口还开着，切回这个分类时就会回到上次查看的工具。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/settings-windows-dark.png">
    <img src="docs/screenshots/settings-windows.png" width="832" alt="桌面与窗口分类下，顶部可在窗口管理、工作区和排除应用之间切换">
  </picture>
</p>

| 左侧分类 | 顶部工具 |
| --- | --- |
| 桌面与窗口 | 窗口管理、工作区、排除应用 |
| 截图与录音 | 截图贴图、录音转文字 |
| 文件与剪贴板 | 剪贴板、文件中转站、文件处理轮盘 |
| 开发与 AI | 开发服务、AI 任务灵动岛 |
| 系统与应用 | 系统监控、风扇与温度、应用深度卸载 |

在设置窗口按 <kbd>⌘ F</kbd> 搜索。输入「端口」可找到系统监控，输入「Docker」可找到开发服务，输入「Codex」可找到 AI 任务灵动岛。用 <kbd>↑</kbd> <kbd>↓</kbd> 选择，按 <kbd>Return</kbd> 打开，按 <kbd>Esc</kbd> 退出搜索。

<details>
<summary>查看搜索、小窗口和各页深浅色截图</summary>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/settings-search-dark.png">
    <img src="docs/screenshots/settings-search.png" width="832" alt="搜索文件后，使用方向键选中文件处理轮盘">
  </picture>
</p>

点左上角的侧栏按钮可以收起或展开分类。缩小窗口时，侧栏和表单会逐渐收紧，轮盘的触发键改用下拉菜单。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/settings-compact-dark.png">
    <img src="docs/screenshots/settings-compact.png" width="682" alt="小窗口中的文件处理轮盘，保留两列可拖动的操作和显示与保存选项">
  </picture>
</p>

| 页面 | 浅色 | 深色 |
| --- | --- | --- |
| 窗口管理 | [查看浅色](docs/screenshots/settings-windows.png) | [查看深色](docs/screenshots/settings-windows-dark.png) |
| 搜索设置 | [查看浅色](docs/screenshots/settings-search.png) | [查看深色](docs/screenshots/settings-search-dark.png) |
| 小窗口 | [查看浅色](docs/screenshots/settings-compact.png) | [查看深色](docs/screenshots/settings-compact-dark.png) |
| 文件中转站 | [查看浅色](docs/screenshots/settings-transfer.png) | [查看深色](docs/screenshots/settings-transfer-dark.png) |
| 截图贴图 | [查看浅色](docs/screenshots/settings-capture.png) | [查看深色](docs/screenshots/settings-capture-dark.png) |
| 开发服务 | [查看浅色](docs/screenshots/settings-development.png) | [查看深色](docs/screenshots/settings-development-dark.png) |
| 系统监控 | [查看浅色](docs/screenshots/settings-monitor.png) | [查看深色](docs/screenshots/settings-monitor-dark.png) |
| 快捷键 | [查看浅色](docs/screenshots/shortcuts.png) | [查看深色](docs/screenshots/shortcuts-dark.png) |
| 排除应用 | [查看浅色](docs/screenshots/exclusions.png) | [查看深色](docs/screenshots/exclusions-dark.png) |

</details>

## 文件处理轮盘

在访达中按住 <kbd>⇧ Shift</kbd> 拖动文件，移到想用的操作上松开。拖回圆心或移出外圈即可取消。轮盘会根据文件类型切换操作，靠近屏幕边缘时会避开边界。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/file-wheel-dark.png">
    <img src="docs/screenshots/file-wheel.png" width="408" alt="拖动图片时，文件处理轮盘选中图片压缩">
  </picture>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/file-wheel-pdf-dark.png">
    <img src="docs/screenshots/file-wheel-pdf.png" width="408" alt="拖入两份 PDF，轮盘选中合并 PDF">
  </picture>
</p>

- **发一张小图**　选「图片压缩」，拖动质量滑块预览效果。松手后可查看预计大小，再选保存位置。默认保留原件。
- **合并几份 PDF**　同时拖入文件，选「合并 PDF」，核对顺序后再保存。也可以拆分文档、提取页面或转成图片。
- **整理文件**　文件夹可直接复制路径、压缩归档或加入中转站。拖入单个音视频文件，还可以进入「录音转文字」。

<details>
<summary>查看压缩预览、轮盘设置和深浅色原图</summary>

在「设置 → 文件与剪贴板 → 文件处理轮盘」中可更改触发键、轮盘大小和默认保存位置。按文件类型拖动右侧手柄，常用动作就能放在顺手的方向。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/file-compression-dark.png">
    <img src="docs/screenshots/file-compression.png" width="476" alt="对比图片压缩前后的大小，调整输出格式、质量和保存位置">
  </picture>
</p>

点「试用轮盘…」选择文件，用方向键切换操作，回车确认，<kbd>Esc</kbd> 取消。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/file-wheel-settings-dark.png">
    <img src="docs/screenshots/file-wheel-settings.png" width="832" alt="文件处理轮盘设置，可按文件类型拖动八个动作排序">
  </picture>
</p>

| 界面 | 浅色 | 深色 |
| --- | --- | --- |
| 图片轮盘 | [查看浅色](docs/screenshots/file-wheel.png) | [查看深色](docs/screenshots/file-wheel-dark.png) |
| PDF 轮盘 | [查看浅色](docs/screenshots/file-wheel-pdf.png) | [查看深色](docs/screenshots/file-wheel-pdf-dark.png) |
| 图片压缩 | [查看浅色](docs/screenshots/file-compression.png) | [查看深色](docs/screenshots/file-compression-dark.png) |
| 轮盘设置 | [查看浅色](docs/screenshots/file-wheel-settings.png) | [查看深色](docs/screenshots/file-wheel-settings-dark.png) |

</details>

## 本地开发服务中心

从菜单栏打开「本地开发服务中心」，或按 <kbd>⌥ ⇧ M</kbd> 切到「开发服务」。按名称、容器或端口搜索，点进服务就能复制连接地址、查看端口映射和最近一分钟的 CPU、内存变化。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/dev-services-dark.png">
    <img src="docs/screenshots/dev-services.png" width="438" alt="开发服务列表展示常用服务、服务组、端口及运行状态">
  </picture>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/dev-detail-dark.png">
    <img src="docs/screenshots/dev-detail.png" width="438" alt="Redis 详情显示本机地址、容器端口映射和最近一分钟的资源占用">
  </picture>
</p>

在「设置 → 开发与 AI → 开发服务」点「添加服务…」，填写名称和监听端口，选择工作目录和可执行文件。

点「管理服务组…」可把数据库、缓存和后端接口放进同一组，等上一项就绪后再启动下一项。已运行的服务会复用。停止服务组时，只停止由本组启动且没有其他组共用的服务。

星期五也会发现本机 Docker 容器。**外部进程只读。** 对可管理的服务执行启动、停止或重启前，星期五会请你确认。

<details>
<summary>查看开发服务设置、服务日志、服务组和深浅色原图</summary>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/settings-development-dark.png">
    <img src="docs/screenshots/settings-development.png" width="832" alt="开发与 AI 分类中的开发服务页，右侧可打开服务总览、添加服务和管理服务组">
  </picture>
</p>

日志支持搜索、按级别筛选和暂停。向上翻阅时会暂时停止跟随新行。默认隐藏常见的认证头、密码和令牌，复制或导出前仍请核对内容。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/dev-logs-dark.png">
    <img src="docs/screenshots/dev-logs.png" width="940" alt="按级别筛选 Redis 日志，警告单独高亮并启用敏感信息遮盖">
  </picture>
</p>

在「管理服务组」中拖动服务调整启动顺序，设置某一项启动失败时的处理方式。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/dev-groups-dark.png">
    <img src="docs/screenshots/dev-groups.png" width="872" alt="后端开发服务组按顺序列出数据库、缓存、对象存储和接口服务">
  </picture>
</p>

| 界面 | 浅色 | 深色 |
| --- | --- | --- |
| 服务列表 | [查看浅色](docs/screenshots/dev-services.png) | [查看深色](docs/screenshots/dev-services-dark.png) |
| 服务详情 | [查看浅色](docs/screenshots/dev-detail.png) | [查看深色](docs/screenshots/dev-detail-dark.png) |
| 服务日志 | [查看浅色](docs/screenshots/dev-logs.png) | [查看深色](docs/screenshots/dev-logs-dark.png) |
| 服务组 | [查看浅色](docs/screenshots/dev-groups.png) | [查看深色](docs/screenshots/dev-groups-dark.png) |

</details>

## 录音转文字

从菜单栏打开「录音转文字」，选择麦克风、系统声音，或拖入一个本机音视频文件。录制系统声音时可以同时录入麦克风。首次录制时，按所选来源授予麦克风或屏幕与系统音频录制权限。

**本地转写需要 macOS 26 或以上版本，以及设备和语言支持的 Apple 语音模型。** 首次使用可能需要下载语言资源。模型暂不可用时，仍可保存录音、回听，之后再转写。录音和文字保存在本机。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/voice-transcript-dark.png">
    <img src="docs/screenshots/voice-transcript.png" width="920" alt="按发言人和时间回看原文，点击波形或时间戳回听对应片段">
  </picture>
</p>

点击时间戳或波形跳到原声，按空格播放或暂停。可逐段校对文字、手动填写发言人，按颜色区分不同的人。「会议摘要」优先摘取已标记的原句，「待办事项」按关键词筛选。可将当前内容或完整转写导出为 TXT、Markdown 或 SRT 字幕。

<details>
<summary>查看录音入口、实时转写、灵动岛和深浅色原图</summary>

在新建页面选择录音设备、识别语言和本地模型。已有录音可按标题或转写内容查找。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/voice-home-dark.png">
    <img src="docs/screenshots/voice-home.png" width="920" alt="从麦克风、系统声音或音视频文件新建转写，选择本机模型和语言">
  </picture>
</p>

录音时点「标记」记下当前时间。即使这段没有识别出文字，仍可通过标记回听。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/voice-live-dark.png">
    <img src="docs/screenshots/voice-live.png" width="920" alt="产品需求评审录音中，波形、时间标记和实时文字同步显示">
  </picture>
</p>

点「收起到灵动岛」，把指针移到屏幕顶部即可暂停、标记或结束录音。开启 AI 任务监控后，还能在同一面板查看智能体进度。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/voice-island-dark.png">
    <img src="docs/screenshots/voice-island.png" width="386" alt="录音灵动岛提供暂停、标记和结束录音操作，下方同时显示 Codex 任务">
  </picture>
</p>

| 界面 | 浅色 | 深色 |
| --- | --- | --- |
| 新建录音 | [查看浅色](docs/screenshots/voice-home.png) | [查看深色](docs/screenshots/voice-home-dark.png) |
| 录音中 | [查看浅色](docs/screenshots/voice-live.png) | [查看深色](docs/screenshots/voice-live-dark.png) |
| 转写回放 | [查看浅色](docs/screenshots/voice-transcript.png) | [查看深色](docs/screenshots/voice-transcript-dark.png) |
| 录音灵动岛 | [查看浅色](docs/screenshots/voice-island.png) | [查看深色](docs/screenshots/voice-island-dark.png) |

</details>

## AI 任务灵动岛

在「设置 → 开发与 AI → AI 任务灵动岛」开启监控，选择 Codex、Claude Code 或两者。屏幕顶部会显示智能体图标和活跃任务数。两个智能体同时工作时，图标会并排显示。

把指针移到灵动岛上，展开后就能看到每个智能体正在处理的项目和当前进度。如果同一个智能体在同名项目中开了多个会话，智能体名称旁还会显示会话编号的后六位。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/ai-island-dark.png">
    <img src="docs/screenshots/ai-island.png" width="386" alt="Codex 在 WindowPeek 项目等待确认，Claude Code 正在为 Design System 编辑文件">
  </picture>
</p>

- 开启「悬停展开」后，指针停留时展开，移开后自动收起。收起途中移回指针，面板会从当前位置重新展开。点图钉固定面板，按 <kbd>Esc</kbd> 收起。
- 点带箭头的任务返回 Codex 会话。点 Claude Code 任务右侧的复制按钮，可把继续会话的命令粘贴到终端。
- 「等你确认」需要工具写入相应的事件。请回原会话检查并批准操作。任务结束后，顶部会短暂显示结果。
- 图标取自本机安装的客户端，读取不到时使用备用图标。
- 监控默认关闭。开启后只在本机读取所选工具的会话日志，显示项目目录名、阶段和时间。星期五不保存对话正文，也不会替你批准请求。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/ai-tasks-dark.png">
    <img src="docs/screenshots/ai-tasks.png" width="832" alt="设置页按图标、智能体名称和项目名列出最近 24 小时的 Codex 和 Claude Code 会话">
  </picture>
</p>

[浅色灵动岛](docs/screenshots/ai-island.png) · [深色灵动岛](docs/screenshots/ai-island-dark.png) · [浅色设置页](docs/screenshots/ai-tasks.png) · [深色设置页](docs/screenshots/ai-tasks-dark.png)

## 应用深度卸载

从菜单栏打开「应用深度卸载」，搜索应用或点「选择其他应用」。星期五会按应用标识查找当前用户目录中的缓存、日志、偏好设置等关联文件。点放大镜可在访达中核对文件。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/app-removal-dark.png">
    <img src="docs/screenshots/app-removal.png" width="832" alt="卸载前按类型核对文件和容量，示例中额外勾选了缓存，仍保留偏好设置和应用数据">
  </picture>
</p>

**默认只勾选应用本体。** 退出目标应用后，按需勾选关联文件，确认路径和容量，再移入废纸篓。检测到共用标识的其他版本时，关联文件会锁定。系统应用和星期五自身受保护，扫描范围不含共享容器和钥匙串。

移入后可以在结果页点「恢复原位」。选择「彻底删除」会再次要求确认，只处理本次移入的项目，删除后无法恢复。

[查看浅色界面](docs/screenshots/app-removal.png) · [查看深色界面](docs/screenshots/app-removal-dark.png)

## 一键工作区

把浏览器放在左边，终端和访达放在右边。按 <kbd>⌃ ⌥ W</kbd>，点「保存当前布局」，选择要保留的窗口，取名后保存。下次再按同一组快捷键，用方向键选中工作区，按回车恢复布局。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/workspace-dark.png">
    <img src="docs/screenshots/workspace.png" width="1058" alt="工作区选择器中并排预览网页开发、专注写作、资料整理和阅读笔记四种布局">
  </picture>
</p>

恢复布局需要「辅助功能」权限。默认只匹配已打开的窗口。在「设置 → 桌面与窗口 → 工作区」里，可以指定切换后聚焦的窗口，或开启「自动打开未运行的应用」。打开应用不会替你找回已关闭的文档或网页。

## 文件中转站

按 <kbd>⌃ ⌥ T</kbd>，或把文件拖到屏幕右边缘，分几次放入照片、文件夹和截图。选中文件后按空格预览，最后将「拖出全部」拖到邮件、聊天窗口或访达。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/transfer-station-dark.png">
    <img src="docs/screenshots/transfer-station.png" width="476" alt="文件中转站已收集五项内容，正在拖入另外两个文件">
  </picture>
</p>

截图、贴图和剪贴板中的图片也能直接加入中转站。清空列表会保留原文件。星期五生成的临时图片默认保留 24 小时，可在「设置 → 文件与剪贴板 → 文件中转站」中调整。

## 端口管理

按 <kbd>⌥ ⇧ M</kbd> 打开「系统监控」，切到「端口管理」。例如开发服务启动时提示 5173 已占用，输入 `5173` 就能查看监听它的进程、PID 和地址。也可以按 TCP、UDP 筛选，给常用端口取名并收藏。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/ports-dark.png">
    <img src="docs/screenshots/ports.png" width="438" alt="系统监控中的端口管理，示例端口 5173 已收藏并命名为前端预览">
  </picture>
</p>

「停止进程」只对可核验的当前用户开发服务开放。一个进程可能同时监听多个端口，确认前请检查受影响的服务。

## 截图贴图

按 <kbd>⌥ ⇧ A</kbd>，点选窗口或拖动框选区域。文字识别、表格识别和长图拼接都在本机完成。

<details>
<summary>查看截图快捷键和贴图操作指南</summary>

在「设置 → 截图与录音 → 截图贴图」修改快捷键。选择「管理贴图」可以查看移动、缩放、调节透明度和另存为 PNG 的方法。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/settings-capture-dark.png">
    <img src="docs/screenshots/settings-capture.png" width="832" alt="截图贴图设置中的开始截图按钮、快捷键和截图与标注操作指南">
  </picture>
</p>

</details>

### 智能打码

点「智能打码」，勾选要遮挡的手机号、邮箱等信息。可添加关键词，或用「手动补选」补上遗漏区域。分享前请在原图上逐项检查。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/smart-redaction-dark.png">
    <img src="docs/screenshots/smart-redaction.png" width="960" alt="在示例报名名单中遮挡手机号和邮箱，右侧可调整识别类别与遮挡方式">
  </picture>
</p>

### 识别表格

点「更多 → 识别表格」。选中单元格，左侧会高亮原图对应位置。双击可以改字，校对后点「复制为表格」粘贴到电子表格，也可以复制 Markdown 或导出 CSV。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/table-review-dark.png">
    <img src="docs/screenshots/table-review.png" width="960" alt="对照西湖半日行程表校对单元格，两侧同时标出平湖秋月">
  </picture>
</p>

### 长图编辑

点「滚动截图」，向下滚动后点「完成」。用「删除中段」框住重复的内容，确认后上下两段会接在一起。还可以裁剪、标注、打码，或将长图分段导出。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/scroll-preview-dark.png">
    <img src="docs/screenshots/scroll-preview.png" width="960" alt="长图编辑器左侧显示整图，右侧标出了待删除的中间段落">
  </picture>
</p>

<details>
<summary>查看文字识别、滚动截图、标注和贴图示例</summary>

| 识别文字（OCR） | 滚动长截图 |
| :---: | :---: |
| [![在西湖游记原图中选中文字，右侧打开校对面板](docs/screenshots/ocr.png)](docs/screenshots/ocr.png) | [![向下滚动游记，右侧显示已拼接的内容和当前选区](docs/screenshots/scroll-progress.png)](docs/screenshots/scroll-progress.png) |
| 在原图上拖选文字，或在右侧校对、合并断行后复制。 | 标注前点「滚动截图」，向下滚动后点「完成」。[预览界面](docs/screenshots/scroll-preview.png) · [完整长图](docs/screenshots/scroll-result.png) |
| **截图标注** | **悬浮贴图** |
| [![用矩形、箭头和荧光笔标出标题与步行距离](docs/screenshots/annotation.png)](docs/screenshots/annotation.png) | [![西湖游记贴在屏幕上，悬浮工具条已锁定贴图](docs/screenshots/pinned-image.png)](docs/screenshots/pinned-image.png) |
| 用箭头、荧光笔或马赛克标注，按回车复制。 | 按 <kbd>P</kbd> 贴出选区，或按 <kbd>⌥ ⇧ V</kbd> 贴出已复制的图片或[短文字](docs/screenshots/pinned-text.png)。 |

</details>

## 窗口管理

按 <kbd>⌥ Tab</kbd> 打开窗口总览，输入应用名或窗口标题，按回车切换。

[![窗口总览中选中了第二个窗口，缩略图下方显示应用内存占用](docs/screenshots/window-overview.png)](docs/screenshots/window-overview.png)

在「设置 → 桌面与窗口 → 排除应用」中搜索应用，打开右侧开关即可将它从总览中隐藏。手动截图仍会包含屏幕上的可见内容。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/exclusions-dark.png">
    <img src="docs/screenshots/exclusions.png" width="832" alt="排除应用设置页选中已排除，显示备忘录、邮件和信息">
  </picture>
</p>

## 剪贴板历史

在「设置 → 文件与剪贴板 → 剪贴板」开启记录后，按 <kbd>⌘ ⇧ V</kbd> 搜索复制过的文字、图片和文件，选中卡片后按回车粘贴。历史默认关闭，开启后在本机加密保存。

[![剪贴板历史中选中了收藏的行程卡片，旁边是图片、文件和文字](docs/screenshots/clipboard-history.png)](docs/screenshots/clipboard-history.png)

## 菜单栏监控

要在菜单栏查看网速或内存，打开「设置 → 系统与应用 → 系统监控」，开启「在菜单栏显示系统监控」。如果菜单栏空间有限，可将「显示内容」改为「仅网速」或「仅内存」。关闭常驻显示后，仍可按 <kbd>⌥ ⇧ M</kbd> 查看详情。

<details>
<summary>查看菜单栏预览和内存提醒设置</summary>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/settings-monitor-dark.png">
    <img src="docs/screenshots/settings-monitor.png" width="832" alt="系统监控设置可预览网速和内存、修改全局快捷键及设置持续高占用提醒">
  </picture>
</p>

</details>

| 系统监控 | 风扇与温度 |
| :---: | :---: |
| 按 <kbd>⌥ ⇧ M</kbd> 查看网速和内存，按 CPU 或内存占用查找进程。 | 点菜单栏风扇图标，查看风扇转速和 CPU、GPU 温度。 |
| [![网速和内存趋势，以及按内存排序的进程列表](docs/screenshots/system-monitor.png)](docs/screenshots/system-monitor.png) | [![系统自动调速下的左右风扇转速和各核心温度](docs/screenshots/fan-temperature.png)](docs/screenshots/fan-temperature.png) |

图中使用示例数据。风扇默认由 macOS 自动调速。实验性调速仅支持符合条件的 M1 Pro 机型（`MacBookPro18,3`）。

<details>
<summary>风扇调速 · 从旧版升级与温度保护</summary>

仅查看温度和转速无需授权。若旧版已授权调速，建议升级前先切回「系统自动」，再点「取消调速服务」。升级后如需调速，请在「设置 → 系统与应用 → 风扇与温度」授权新版服务，避免同时使用多个调速工具。

两侧风扇的目标转速都设为各自的硬件上限时，CPU 或 GPU 温度达到 85°C 仍可应用最大转速。其他手动档位保留 85°C 限制。系统热压力过高或温度读数不完整时，两种模式都会停止调速或拒绝应用。

</details>

<details>
<summary>权限设置与默认快捷键</summary>

在「通用」中检查屏幕录制和辅助功能权限，设置登录启动和自动更新。要修改上文的默认快捷键，在「快捷键」中点按当前组合键，再按下新组合键。

| 功能 | 默认快捷键 |
| --- | --- |
| 窗口总览 | <kbd>⌥ Tab</kbd> |
| 一键工作区 | <kbd>⌃ ⌥ W</kbd> |
| 文件中转站 | <kbd>⌃ ⌥ T</kbd> |
| 文件处理轮盘 | 按住 <kbd>⇧ Shift</kbd> 拖动文件 |
| 截图 | <kbd>⌥ ⇧ A</kbd> |
| 悬浮贴图 | <kbd>⌥ ⇧ V</kbd> |
| 剪贴板历史 | <kbd>⌘ ⇧ V</kbd> |
| 系统监控、端口管理与开发服务 | <kbd>⌥ ⇧ M</kbd> |

`⌃` Control　`⌥` Option　`⇧` Shift　`⌘` Command

</details>

[构建与发布](https://github.com/xialijun0110-droid/WindowPeek/blob/v2.3.1/README.md#维护者发布) · [非商业许可](LICENSE) · Sparkle 适用其随附许可证。
