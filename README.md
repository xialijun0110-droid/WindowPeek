# 星期五 · WindowPeek

星期五是一款 macOS 菜单栏工具，支持窗口切换、截图贴图、文字识别（OCR）、滚动长截图和剪贴板历史。菜单栏可显示网速、内存占用、CPU 温度和风扇转速。

**[下载最新版](https://github.com/xialijun0110-droid/WindowPeek/releases/latest)** · macOS 14 及以上 · 支持 Apple 芯片和 Intel

<details>
<summary>安装、旧版升级与首次打开提示</summary>

<!-- release:start -->
**[下载星期五 2.3.1](https://github.com/xialijun0110-droid/WindowPeek/releases/download/v2.3.1/WindowPeek-2.3.1.dmg)** · macOS 14 及以上 · Apple 芯片和 Intel 通用版 · [版本说明与 SHA-256](https://github.com/xialijun0110-droid/WindowPeek/releases/tag/v2.3.1)

## 安装

1. 如果「应用程序」里已有 `WindowPeek.app`，请先保存贴图并退出旧版。确认没有同名应用后，将旧版重命名为 `星期五.app`，避免保留两份。
2. 打开 DMG，把 `星期五.app` 拖入「应用程序」。升级时选择「替换」，然后推出安装盘。
3. 在「应用程序」里双击 **星期五**。如果看到“Apple 无法验证”，按下方说明处理。
4. 在星期五设置中按需开启「屏幕录制」和「辅助功能」。若权限未生效，退出并重新打开应用。

从 1.1.3 或更早版本升级时，macOS 可能需要重新授权。若系统开关已打开但应用仍显示「去开启」，请先退出星期五，在「隐私与安全性」中移除相应权限下的旧记录，再添加「应用程序」里的新版并按需开启。

## 首次打开提示“Apple 无法验证”

星期五 2.3.1 使用固定的自签名证书，尚未获得 Apple Developer ID 签名和公证。以下两种方法任选其一，仅适用于从[本项目发布页](https://github.com/xialijun0110-droid/WindowPeek/releases/tag/v2.3.1)下载、确认可信的版本。**若提示应用已损坏、含恶意软件或将损害电脑，请停止安装。**

**通过系统设置打开（推荐）**

在提示框点「完成」，一小时内前往「系统设置 → 隐私与安全性」，向下滚动找到星期五，点「仍要打开」，再按提示确认。详见 [Apple 操作说明](https://support.apple.com/zh-cn/guide/mac-help/mh40616/mac)。

**通过终端处理（仅限 2.3.1）**

先确认应用已放在 `/Applications/星期五.app`。打开「终端」，复制下面一整行，粘贴并按回车。

```sh
(app="/Applications/星期五.app"; [ ! -L "$app" ] && /usr/bin/codesign --verify --deep --strict --all-architectures -R='(cdhash H"88ee54bb961f205279863f0da3c1ffba4c3654d0" or cdhash H"a38abb9b5ae6f2ae43aaae815231edfd36f38c09") and identifier "io.github.xialijun0110-droid.WindowPeek" and certificate leaf = H"f4907714befe29f3128c9e526d49f0c5d62bb5d3"' "$app" && /usr/bin/xattr -drs com.apple.quarantine "$app")
```

这行命令会检查应用是否完整，并核对 2.3.1 的代码签名哈希。只有校验通过，才会移除星期五应用包的下载隔离标记。Mac 的全局安全检查会保持开启，应用仍未经 Apple 公证。

执行成功后，回到「应用程序」双击星期五（星期五.app）。若校验失败，请停止操作并核对下载来源和版本。若提示权限不足，请使用上面的系统设置方法，无需加 `sudo`。
<!-- release:end -->

</details>

## 界面预览

点击截图查看原图。图中的快捷键为自定义示例，可在「设置 → 快捷键」中修改。

| 通用 | 快捷键 |
| :---: | :---: |
| [![通用设置中的系统权限、登录启动与自动更新](docs/screenshots/general.png)](docs/screenshots/general.png) | [![全局快捷键与键盘示意图](docs/screenshots/shortcuts.png)](docs/screenshots/shortcuts.png) |
| **窗口管理** | **截图贴图** |
| [![窗口切换方式和缩略图布局](docs/screenshots/windows.png)](docs/screenshots/windows.png) | [![截图标注、文字识别与滚动截图](docs/screenshots/capture.png)](docs/screenshots/capture.png) |
| **剪贴板** | **风扇与温度** |
| [![剪贴板历史、保留时间与隐私设置](docs/screenshots/clipboard.png)](docs/screenshots/clipboard.png) | [![CPU 温度趋势与风扇转速](docs/screenshots/fans.png)](docs/screenshots/fans.png) |
| **系统监控** | **排除应用** |
| [![菜单栏网速和内存预览、高占用提醒与应用保护](docs/screenshots/monitor.png)](docs/screenshots/monitor.png) | [![选择不在窗口总览中显示的应用](docs/screenshots/exclusions.png)](docs/screenshots/exclusions.png) |

## 默认快捷键

| 快捷键 | 操作 |
| --- | --- |
| ⌥ Tab | 按应用名或窗口标题搜索，按回车切换窗口 |
| ⌥ ⇧ A | 框选区域后，点「识别文字」在本机提取文字，或点「滚动截图」后向下滚动 |
| ⌥ ⇧ V | 将截图选区、已复制的图片或短文字置顶显示 |
| ⌘ ⇧ V | 搜索并粘贴剪贴板历史，需先在「设置 → 剪贴板」开启记录 |
| ⌥ ⇧ M | 查看实时网速，按 CPU 或内存占用查找进程 |

剪贴板历史默认关闭，开启后在本机加密保存。风扇默认由 macOS 调速，实验性手动调速仅支持符合条件的 `MacBookPro18,3`，详见 [2.3.1 使用说明](https://github.com/xialijun0110-droid/WindowPeek/blob/v2.3.1/README.md#风扇与温度)。

[构建与发布](https://github.com/xialijun0110-droid/WindowPeek/blob/v2.3.1/README.md#维护者发布) · [非商业许可](LICENSE) · Sparkle 适用其随附许可证。
