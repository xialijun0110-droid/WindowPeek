# WindowPeek

按 **⌥ Option + Tab** 预览 Mac 上的窗口，输入标题搜索，用方向键选中窗口后按回车切换。快捷键可在菜单栏的「WindowPeek → 设置」中修改。

**[下载 WindowPeek 1.1.0](https://github.com/xialijun0110-droid/WindowPeek/releases/download/v1.1.0/WindowPeek-1.1.0.dmg)** · macOS 14 及以上 · Apple 芯片和 Intel 通用版 · [版本说明与 SHA-256](https://github.com/xialijun0110-droid/WindowPeek/releases/tag/v1.1.0)

## 安装

1. 打开下载的 DMG，将 **WindowPeek** 拖入「应用程序」，然后推出安装盘。
2. 在「应用程序」里双击 **WindowPeek**。如果看到“Apple 无法验证”，按下方说明处理。
3. 在 WindowPeek 设置中按需开启「屏幕录制」以显示缩略图，开启「辅助功能」以切换到指定窗口。若权限未生效，退出并重新打开应用。

## 首次打开提示“Apple 无法验证”

WindowPeek 1.1.0 使用本地签名，尚未获得 Apple Developer ID 签名和公证。以下两种方法任选其一，仅适用于从[本项目发布页](https://github.com/xialijun0110-droid/WindowPeek/releases/tag/v1.1.0)下载、确认可信的版本。**若提示应用已损坏、含恶意软件或将损害电脑，请停止安装。**

**通过系统设置打开（推荐）**

在提示框点「完成」，一小时内前往「系统设置 → 隐私与安全性」，向下滚动找到 WindowPeek，点「仍要打开」，再按提示确认。详见 [Apple 操作说明](https://support.apple.com/zh-cn/guide/mac-help/mh40616/mac)。

**通过终端处理（仅限 1.1.0）**

先确认应用已放在 `/Applications/WindowPeek.app`。打开「终端」，复制下面一整行，粘贴并按回车。

```sh
(app=/Applications/WindowPeek.app; [ ! -L "$app" ] && /usr/bin/codesign --verify --deep --strict --all-architectures -R='cdhash H"b04bff8d168bcbfac7a6a082c31f9d63fc6beaf9" or cdhash H"756511e5713cb56dbf6444dc7860428309ce56ee"' "$app" && /usr/bin/xattr -drs com.apple.quarantine "$app")
```

这行命令会检查应用是否完整，并核对 1.1.0 的代码签名哈希。只有校验通过，才会移除 WindowPeek 应用包的下载隔离标记。Mac 的全局安全检查会保持开启，应用仍未经 Apple 公证。

执行成功后，回到「应用程序」双击 WindowPeek。若校验失败，请停止操作并核对下载来源和版本。若提示权限不足，请使用上面的系统设置方法，无需加 `sudo`。

## 更新与许可

默认每天自动检查更新，确认后才会安装并重启。也可以在菜单栏选择「检查更新…」。

仅限非商业使用。修改和再分发时须保留版权及[许可声明](LICENSE)。Sparkle 适用其随附许可证。
