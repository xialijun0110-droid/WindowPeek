# WindowPeek

默认按 **⌥ Option + Tab** 预览 Mac 上的窗口，输入标题搜索，用方向键选中窗口后按回车切换。

要换快捷键，点击菜单栏的 WindowPeek 图标，选择「设置 → 通用 → 全局快捷键」，点「自定义…」后按下新的组合键。设置会自动保存。

「切换方式」有三种，升级会保留原来的选择。

- **按一次，自由浏览**　松开快捷键后总览保持打开，按 Esc 退出。
- **按住选择，松开切换**　松开修饰键时切换到选中的窗口。
- **按住浏览，松开收起**　松开修饰键只收起总览。点击窗口或按回车才切换，数字键不会直接选窗。

获得录屏权限后，WindowPeek 默认在后台提前加载缩略图。打开总览时先显示最近的预览，再补充新窗口并刷新旧画面。刚启动、刚解锁或新打开的窗口可能短暂显示图标。受保护或无法截图的窗口会保留图标。

缩略图只保存在本机内存中，后台缓存最多 64 张、48 MiB。锁屏、切换用户或关闭「设置 → 窗口预览 → 提前加载窗口预览」时会清空缓存。关闭后仅在打开总览时抓取。排除的应用不会参与预加载。

<!-- release:start -->
**[下载 WindowPeek 1.1.6](https://github.com/xialijun0110-droid/WindowPeek/releases/download/v1.1.6/WindowPeek-1.1.6.dmg)** · macOS 14 及以上 · Apple 芯片和 Intel 通用版 · [版本说明与 SHA-256](https://github.com/xialijun0110-droid/WindowPeek/releases/tag/v1.1.6)

## 安装

1. 打开下载的 DMG，将 **WindowPeek** 拖入「应用程序」，然后推出安装盘。
2. 在「应用程序」里双击 **WindowPeek**。如果看到“Apple 无法验证”，按下方说明处理。
3. 在 WindowPeek 设置中按需开启「屏幕录制」以显示缩略图，开启「辅助功能」以切换到指定窗口。若权限未生效，退出并重新打开应用。

从 1.1.3 或更早版本升级时，macOS 可能需要重新授权。若系统开关已打开但应用仍显示「去开启」，请先退出 WindowPeek，在「隐私与安全性」中移除相应权限下的 WindowPeek 旧记录，再添加「应用程序」里的新版并按需开启。

## 首次打开提示“Apple 无法验证”

WindowPeek 1.1.6 使用固定的自签名证书，尚未获得 Apple Developer ID 签名和公证。以下两种方法任选其一，仅适用于从[本项目发布页](https://github.com/xialijun0110-droid/WindowPeek/releases/tag/v1.1.6)下载、确认可信的版本。**若提示应用已损坏、含恶意软件或将损害电脑，请停止安装。**

**通过系统设置打开（推荐）**

在提示框点「完成」，一小时内前往「系统设置 → 隐私与安全性」，向下滚动找到 WindowPeek，点「仍要打开」，再按提示确认。详见 [Apple 操作说明](https://support.apple.com/zh-cn/guide/mac-help/mh40616/mac)。

**通过终端处理（仅限 1.1.6）**

先确认应用已放在 `/Applications/WindowPeek.app`。打开「终端」，复制下面一整行，粘贴并按回车。

```sh
(app=/Applications/WindowPeek.app; [ ! -L "$app" ] && /usr/bin/codesign --verify --deep --strict --all-architectures -R='(cdhash H"dfad3c8fa367ad1cac7b13bc48f22c0910c1ee58" or cdhash H"20967b532d729315a45af2d9c65b7bd3e49e0bc5") and identifier "io.github.xialijun0110-droid.WindowPeek" and certificate leaf = H"f4907714befe29f3128c9e526d49f0c5d62bb5d3"' "$app" && /usr/bin/xattr -drs com.apple.quarantine "$app")
```

这行命令会检查应用是否完整，并核对 1.1.6 的代码签名哈希。只有校验通过，才会移除 WindowPeek 应用包的下载隔离标记。Mac 的全局安全检查会保持开启，应用仍未经 Apple 公证。

执行成功后，回到「应用程序」双击 WindowPeek。若校验失败，请停止操作并核对下载来源和版本。若提示权限不足，请使用上面的系统设置方法，无需加 `sudo`。
<!-- release:end -->

## 更新与许可

默认每天自动检查更新，确认后才会安装并重启。也可以在菜单栏选择「检查更新…」。

从 1.1.3 起，检查更新和下载安装包各有最多 3 次重试机会，依次等待 1、2、4 秒。临时断连或部分 HTTP 错误会触发 GitHub Release 与本仓库 GitHub Raw 备用地址之间的切换。手动检查时可在菜单栏取消重试。

同一次下载中，重试时会重新验证清单。只有已确认的更新条目完全一致时才继续下载。更新内容变化会再次询问，证书异常或验签失败会停止。安装并重启仍需确认。旧版首次升级沿用原来的更新逻辑，反复失败时可从发布页下载安装包。

仅限非商业使用。修改和再分发时须保留版权及[许可声明](LICENSE)。Sparkle 适用其随附许可证。

## 维护者发布

在 Mac 上安装 Xcode 命令行工具和 GitHub CLI，用 `gh auth login` 登录有发布权限的账号。正式发布需要钥匙串里与应用公钥配对的 Sparkle 私钥，以及与 `Resources/SigningIdentity.txt` 中公开指纹匹配的代码签名证书和私钥。请妥善保管两份密钥，不要提交私钥。临时签名仅用于本地开发和预演。

从 1.1.4 起，正式发布默认使用固定的自签名证书。脚本会对照上一正式版标签中的证书指纹，检查实际安装包两种架构的签名和身份要求。更换证书时需要另行规划迁移及重新授权。使用已固定的 Apple Developer ID 证书时，设置 `WINDOWPEEK_LOCAL_SIGNING=0` 和 `NOTARY_PROFILE` 以启用签名与公证。

在干净的 `main` 分支运行，示例版本号请换成下一正式版。

- `./release.sh 1.2.0 --dry-run` 在临时目录试打包、校验并预览说明，跳过 Sparkle 签名、Apple 公证和 GitHub 发布。
- `./release.sh 1.2.0` 递增构建号，生成签名更新清单，核对 GitHub 草稿附件，推送版本标签，公开 Release 并复查下载，最后同步 `main`、首页及 `updates` 分支上的备用清单和安装包。可加 `--notes-file ../changes.md` 指定公开的更新说明。

安装说明由发布脚本维护。修改首次打开提示请编辑 `scripts/first-open.md.in`。已通过 Apple 公证的版本会自动省略这段提示。若发布中断，请先核对远端草稿、标签和分支状态，脚本不会覆盖已有版本。
