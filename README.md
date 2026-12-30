# 星期五 · WindowPeek

星期五是一款 macOS 菜单栏工具，支持窗口切换、截图贴图、文字识别（OCR）、滚动长截图和剪贴板历史。菜单栏可显示网速、内存占用、CPU 温度和风扇转速。

**[下载最新版](https://github.com/xialijun0110-droid/WindowPeek/releases/latest)** · macOS 14 及以上 · 支持 Apple 芯片和 Intel

<details>
<summary>安装、旧版升级与首次打开提示</summary>

<!-- release:start -->
**[下载星期五 2.3.2](https://github.com/xialijun0110-droid/WindowPeek/releases/download/v2.3.2/WindowPeek-2.3.2.dmg)** · macOS 14 及以上 · Apple 芯片和 Intel 通用版 · [版本说明与 SHA-256](https://github.com/xialijun0110-droid/WindowPeek/releases/tag/v2.3.2)

## 安装

1. 如果「应用程序」里已有 `WindowPeek.app`，请先保存贴图并退出旧版。确认没有同名应用后，将旧版重命名为 `星期五.app`，避免保留两份。
2. 打开 DMG，把 `星期五.app` 拖入「应用程序」。升级时选择「替换」，然后推出安装盘。
3. 在「应用程序」里双击 **星期五**。如果看到“Apple 无法验证”，按下方说明处理。
4. 在星期五设置中按需开启「屏幕录制」和「辅助功能」。若权限未生效，退出并重新打开应用。

从 1.1.3 或更早版本升级时，macOS 可能需要重新授权。若系统开关已打开但应用仍显示「去开启」，请先退出星期五，在「隐私与安全性」中移除相应权限下的旧记录，再添加「应用程序」里的新版并按需开启。

## 首次打开提示“Apple 无法验证”

星期五 2.3.2 使用固定的自签名证书，尚未获得 Apple Developer ID 签名和公证。以下两种方法任选其一，仅适用于从[本项目发布页](https://github.com/xialijun0110-droid/WindowPeek/releases/tag/v2.3.2)下载、确认可信的版本。**若提示应用已损坏、含恶意软件或将损害电脑，请停止安装。**

**通过系统设置打开（推荐）**

在提示框点「完成」，一小时内前往「系统设置 → 隐私与安全性」，向下滚动找到星期五，点「仍要打开」，再按提示确认。详见 [Apple 操作说明](https://support.apple.com/zh-cn/guide/mac-help/mh40616/mac)。

**通过终端处理（仅限 2.3.2）**

先确认应用已放在 `/Applications/星期五.app`。打开「终端」，复制下面一整行，粘贴并按回车。

```sh
(app="/Applications/星期五.app"; [ ! -L "$app" ] && /usr/bin/codesign --verify --deep --strict --all-architectures -R='(cdhash H"ee6442808b78ad9f84b6d7b19e3519dfe9a5cf1c" or cdhash H"791f4f9e4d673b8d7ea60289a65575ca0d87d934") and identifier "io.github.xialijun0110-droid.WindowPeek" and certificate leaf = H"f4907714befe29f3128c9e526d49f0c5d62bb5d3"' "$app" && /usr/bin/xattr -drs com.apple.quarantine "$app")
```

这行命令会检查应用是否完整，并核对 2.3.2 的代码签名哈希。只有校验通过，才会移除星期五应用包的下载隔离标记。Mac 的全局安全检查会保持开启，应用仍未经 Apple 公证。

执行成功后，回到「应用程序」双击星期五（星期五.app）。若校验失败，请停止操作并核对下载来源和版本。若提示权限不足，请使用上面的系统设置方法，无需加 `sudo`。
<!-- release:end -->

</details>

## 截图贴图

按 <kbd>⌥ ⇧ A</kbd>，点选窗口或拖动框选区域。文字识别和长图拼接都在本机完成。

| 识别文字（OCR） | 滚动长截图 |
| :---: | :---: |
| [![在西湖游记原图中选中文字，右侧打开校对面板](docs/screenshots/ocr.png)](docs/screenshots/ocr.png) | [![向下滚动游记，右侧显示已拼接的内容和当前选区](docs/screenshots/scroll-progress.png)](docs/screenshots/scroll-progress.png) |
| 在原图上拖选文字，或在右侧校对、合并断行后复制。 | 标注前点「滚动截图」，向下滚动后点「完成」。[预览界面](docs/screenshots/scroll-preview.png) · [完整长图](docs/screenshots/scroll-result.png) |
| **截图标注** | **悬浮贴图** |
| [![用矩形、箭头和荧光笔标出标题与步行距离](docs/screenshots/annotation.png)](docs/screenshots/annotation.png) | [![西湖游记贴在屏幕上，悬浮工具条已锁定贴图](docs/screenshots/pinned-image.png)](docs/screenshots/pinned-image.png) |
| 用箭头、荧光笔或马赛克标注，按回车复制。 | 按 <kbd>P</kbd> 贴出选区，或按 <kbd>⌥ ⇧ V</kbd> 贴出已复制的图片或[短文字](docs/screenshots/pinned-text.png)。 |

## 窗口管理

按 <kbd>⌥ Tab</kbd> 打开窗口总览，输入应用名或窗口标题，按回车切换。

[![窗口总览中选中了第二个窗口，缩略图下方显示应用内存占用](docs/screenshots/window-overview.png)](docs/screenshots/window-overview.png)

在「设置 → **排除应用**」中搜索应用，打开右侧开关即可将它从总览中隐藏。手动截图仍会包含屏幕上的可见内容。

<p align="center">
  <a href="docs/screenshots/exclusions.png"><img src="docs/screenshots/exclusions.png" width="560" alt="已排除列表中有备忘录、邮件和信息三个应用"></a>
</p>

## 剪贴板历史

在「设置 → 剪贴板」开启记录后，按 <kbd>⌘ ⇧ V</kbd> 搜索复制过的文字、图片和文件，选中卡片后按回车粘贴。历史默认关闭，开启后在本机加密保存。

[![剪贴板历史中选中了收藏的行程卡片，旁边是图片、文件和文字](docs/screenshots/clipboard-history.png)](docs/screenshots/clipboard-history.png)

## 菜单栏监控

| 系统监控 | 风扇与温度 |
| :---: | :---: |
| 按 <kbd>⌥ ⇧ M</kbd> 查看网速和内存，按 CPU 或内存占用查找进程。 | 点菜单栏风扇图标，查看风扇转速和 CPU、GPU 温度。 |
| [![网速和内存趋势，以及按内存排序的进程列表](docs/screenshots/system-monitor.png)](docs/screenshots/system-monitor.png) | [![系统自动调速下的左右风扇转速和各核心温度](docs/screenshots/fan-temperature.png)](docs/screenshots/fan-temperature.png) |

图中使用示例数据。风扇默认由 macOS 自动调速。实验性调速仅支持符合条件的 M1 Pro 机型（`MacBookPro18,3`）。

<details>
<summary>风扇调速 · 从旧版升级与温度保护</summary>

仅查看温度和转速无需授权。若旧版已授权调速，建议升级前先切回「系统自动」，再点「取消调速服务」。升级后如需调速，请在「设置 → 风扇与温度」授权新版服务，避免同时使用多个调速工具。

两侧风扇的目标转速都设为各自的硬件上限时，CPU 或 GPU 温度达到 85°C 仍可应用最大转速。其他手动档位保留 85°C 限制。系统热压力过高或温度读数不完整时，两种模式都会停止调速或拒绝应用。

</details>

<details>
<summary>通用与快捷键设置 · 查看权限、登录启动和改键示例</summary>

在「通用」中检查屏幕录制和辅助功能权限，设置登录启动和自动更新。要修改上文的默认快捷键，在「快捷键」中点按当前组合键，再按下新组合键。

| 通用 | 快捷键 |
| :---: | :---: |
| [![通用设置中的系统权限、登录启动与自动更新](docs/screenshots/general.png)](docs/screenshots/general.png) | [![自定义全局快捷键与键盘示意图](docs/screenshots/shortcuts.png)](docs/screenshots/shortcuts.png) |

</details>

[构建与发布](https://github.com/xialijun0110-droid/WindowPeek/blob/v2.3.1/README.md#维护者发布) · [非商业许可](LICENSE) · Sparkle 适用其随附许可证。
