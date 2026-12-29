"""星期五正式版发布。仅依赖 macOS、Xcode 命令行工具及 gh。"""
import argparse
import base64
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shlex
import subprocess
import sys
import tempfile
import time
import xml.etree.ElementTree as ET

REPO = "xialijun0110-droid/WindowPeek"
URL = "https://github.com/" + REPO
FEED = URL + "/releases/latest/download/appcast.xml"
MIRROR_REF = "refs/heads/updates"
MIRROR_MARKER = ".windowpeek-mirror"
PLIST = "Resources/Info.plist"
PRODUCT = "星期五"
APP_FILE = PRODUCT + ".app"
SIGNING_IDENTITY = "Resources/SigningIdentity.txt"
START, END = "<!-- release:start -->", "<!-- release:end -->"
ARCHS = ("arm64", "x86_64")
SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def output(*args, **kwargs):
    return subprocess.check_output(args, text=True, **kwargs).strip()


def run(*args, **kwargs):
    subprocess.run(args, check=True, **kwargs)


def remote_read(*args, binary=False):
    # 只重试只读请求。创建草稿、推送和公开发布的响应丢失时不能盲目重发。
    for attempt in range(5):
        try:
            data = subprocess.check_output(args, stderr=subprocess.DEVNULL if binary else None)
            return data if binary else data.decode().strip()
        except subprocess.CalledProcessError:
            if attempt == 4:
                raise
            time.sleep(min(4, 2 ** attempt))


def version_tuple(value):
    require(re.fullmatch(r"(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}", value),
            "请使用三段数字正式版本号，例如 1.2.0")
    return tuple(map(int, value.split(".")))


def update_info(path, version):
    # 只改这两个值，保留 Info.plist 的排版以及包括更新公钥在内的所有其他配置。
    raw = path.read_text()
    info = plistlib.loads(raw.encode())
    previous = info["CFBundleShortVersionString"]
    require(version_tuple(version) > version_tuple(previous), f"版本号必须高于 {previous}")
    require(info["SUFeedURL"] == FEED, "应用的更新地址与发布仓库不匹配")
    info["CFBundleShortVersionString"] = version
    info["CFBundleVersion"] = str(int(info["CFBundleVersion"]) + 1)
    for key in ("CFBundleShortVersionString", "CFBundleVersion"):
        raw, count = re.subn(rf"(<key>{key}</key>\s*<string>)[^<]*", r"\g<1>" + info[key], raw)
        require(count == 1, f"无法唯一定位 {key}")
    require(plistlib.loads(raw.encode()) == info, "版本信息写入校验失败")
    path.write_text(raw)
    return previous, info


def check_feed(feed, info, dmg, link):
    channel = ET.parse(feed).find("channel")
    require(channel is not None and len(channel.findall("item")) == 1, "更新清单应只包含本次发布")
    item = channel.find("item")
    expected = {"version": "CFBundleVersion", "shortVersionString": "CFBundleShortVersionString",
                "minimumSystemVersion": "LSMinimumSystemVersion"}
    require(channel.findtext(SPARKLE + "bundleIdentifier") == info["CFBundleIdentifier"],
            "更新清单的应用标识不匹配")
    for name, key in expected.items():
        require(item.findtext(SPARKLE + name) == info[key], f"更新清单中的 {name} 不匹配")
    files = item.findall("enclosure")
    require(len(files) == 1 and files[0].get("url") == link
            and files[0].get("length") == str(dmg.stat().st_size)
            and files[0].get(SPARKLE + "edSignature"), "安装包链接、长度或签名不匹配")


def requirement(hashes):
    require(len(hashes) == len(ARCHS) and len(set(hashes)) == len(ARCHS)
            and all(re.fullmatch("[a-f0-9]{40}", h) for h in hashes), "两种架构的 CDHash 不完整")
    return " or ".join(f'cdhash H"{h}"' for h in hashes)


def signing_fingerprint(text):
    require(re.fullmatch(r"[0-9A-F]{40}\n?", text), f"{SIGNING_IDENTITY} 需要一行 40 位大写证书指纹")
    return text.rstrip("\n")


def configure_signing(source, env, dry_run):
    if dry_run:
        env.update(SIGN_UPDATES="0", CODE_SIGN_IDENTITY="-", WINDOWPEEK_LOCAL_SIGNING="0", NOTARY_PROFILE="")
        return None
    path = source / SIGNING_IDENTITY
    require(path.is_file() and not path.is_symlink(), f"正式发布必须提交 {SIGNING_IDENTITY}")
    fingerprint = signing_fingerprint(path.read_text())
    require(env.get("CODE_SIGN_IDENTITY", fingerprint) == fingerprint,
            "CODE_SIGN_IDENTITY 必须与仓库中的证书指纹一致，禁止临时签名或更换证书")
    mode = env.get("WINDOWPEEK_LOCAL_SIGNING", "0" if env.get("NOTARY_PROFILE") else "1")
    require(mode in ("0", "1") and not (mode == "1" and env.get("NOTARY_PROFILE")),
            "自签模式不支持 Apple 公证，Developer ID 模式请设置 WINDOWPEEK_LOCAL_SIGNING=0")
    env.update(SIGN_UPDATES="1", CODE_SIGN_IDENTITY=fingerprint, WINDOWPEEK_LOCAL_SIGNING=mode)
    return fingerprint


def inspect_dmg(dmg, info, mount, fingerprint, local_signing=True):
    # 从将要上传的实际 DMG 读取签名，不依赖构建目录中的散装应用。
    run("hdiutil", "attach", "-readonly", "-nobrowse", "-mountpoint", mount, dmg)
    try:
        app = mount / APP_FILE
        require(info["CFBundleDisplayName"] == info["CFBundleName"] == PRODUCT, "应用名称不匹配")
        require(app.is_dir() and not app.is_symlink() and list(mount.glob("*.app")) == [app],
                f"磁盘映像中必须仅包含一个 {APP_FILE}")
        require(plistlib.loads((app / "Contents/Info.plist").read_bytes()) == info, "应用版本或配置不一致")
        require(set(output("lipo", "-archs", app / "Contents/MacOS/WindowPeek").split()) == set(ARCHS),
                "需要同时包含 Apple 芯片和 Intel 架构")
        identity_rule = None
        if fingerprint is not None:
            identifier = info["CFBundleIdentifier"]
            require(re.fullmatch(r"[A-Za-z0-9.-]+", identifier), "应用标识无效")
            pin = signing_fingerprint(fingerprint).lower()
            identity_rule = f'identifier "{identifier}" and certificate leaf = H"{pin}"'
            if not local_signing:
                identity_rule += " and anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
        hashes = []
        for arch in ARCHS:
            details = output("/usr/bin/codesign", "-d", "-r-", "--verbose=4", "--arch", arch, app,
                             stderr=subprocess.STDOUT)
            if identity_rule and local_signing:
                # 系统记录的是应用自己的指定要求。即使证书没换，额外绑定 CDHash 也会丢失授权。
                designated = re.findall(r"^(?:# )?designated => (.+)$", details, re.M)
                require(designated == [identity_rule], f"{arch} 指定要求与固定签名身份不一致，停止发布")
            match = re.search(r"^CDHash=(\w+)$", details, re.M)
            require(match, f"无法读取 {arch} 签名")
            hashes.append(match[1])
        rule = requirement(hashes)
        if identity_rule:
            # CDHash 仅用于校验这一版的安装包，不写入应用的指定要求。
            rule = f"({rule}) and {identity_rule}"
        run("/usr/bin/codesign", "--verify", "--deep", "--strict", "--all-architectures", "-R=" + rule, app)
        return rule
    finally:
        run("hdiutil", "detach", mount)


def package_name(version):
    return f"{PRODUCT}-{version}.dmg"


def update_filename(version):
    # 旧客户端按此文件名严格匹配主、备地址，改名会使备用下载失效。
    return f"WindowPeek-{version}.dmg"


def download_url(version):
    return f"{URL}/releases/download/v{version}/{update_filename(version)}"


def mirror_version(data):
    items = ET.fromstring(data).findall("channel/item")
    require(len(items) == 1, "镜像清单必须指向唯一版本")
    version = items[0].findtext(SPARKLE + "shortVersionString", "")
    version_tuple(version)
    packages = items[0].findall("enclosure")
    require(len(packages) == 1 and packages[0].get("url") == download_url(version)
            and packages[0].get(SPARKLE + "edSignature"), "镜像清单的下载地址或签名不完整")
    build = items[0].findtext(SPARKLE + "version", "")
    require(build.isdecimal(), "镜像清单缺少构建号")
    return version, int(build)


def installation(version, rule, identity, notarized, local_signing=False):
    link = download_url(version)
    text = f"""**[下载{PRODUCT} {version}]({link})** · macOS 14 及以上 · Apple 芯片和 Intel 通用版 · [版本说明与 SHA-256]({URL}/releases/tag/v{version})

## 安装

1. 如果「应用程序」里已有 `WindowPeek.app`，请先保存贴图并退出旧版。确认没有同名应用后，将旧版重命名为 `{APP_FILE}`，避免保留两份。
2. 打开 DMG，把 `{APP_FILE}` 拖入「应用程序」。升级时选择「替换」，然后推出安装盘。
3. 在「应用程序」里双击 **{PRODUCT}**。{'' if notarized else '如果看到“Apple 无法验证”，按下方说明处理。'}
4. 在{PRODUCT}设置中按需开启「屏幕录制」和「辅助功能」。若权限未生效，退出并重新打开应用。"""
    if notarized:
        return text
    if local_signing:
        text += ("\n\n从 1.1.3 或更早版本升级时，macOS 可能需要重新授权。若系统开关已打开但应用仍显示"
                 f"「去开启」，请先退出{PRODUCT}，在「隐私与安全性」中移除相应权限下的旧记录，"
                 "再添加「应用程序」里的新版并按需开启。")
    command = (f'(app="/Applications/{APP_FILE}"; [ ! -L "$app" ] && /usr/bin/codesign --verify '
               f'--deep --strict --all-architectures -R={shlex.quote(rule)} "$app" && '
               '/usr/bin/xattr -drs com.apple.quarantine "$app")')
    template = Path(__file__).with_name("first-open.md.in").read_text()
    signing = "使用本地签名，尚未获得 Apple Developer ID 签名和公证" if identity == "-" else "尚未经过 Apple 公证"
    if local_signing:
        signing = "使用固定的自签名证书，尚未获得 Apple Developer ID 签名和公证"
    first_open = template.format(product=PRODUCT, app_file=APP_FILE, version=version, url=URL,
                                 command=command, signing=signing).strip()
    require(first_open.count(command) == 1, "首次打开说明必须包含唯一的校验命令")
    return text + "\n\n" + first_open


def replace_installation(readme, block):
    require(readme.count(START) == readme.count(END) == 1 and readme.index(START) < readme.index(END),
            "README 中的发布区标记缺失或重复")
    return readme.split(START)[0] + START + "\n" + block + "\n" + END + readme.split(END)[1]


def clean_head():
    require(output("git", "branch", "--show-current") == "main", "请在 main 分支发布")
    require(not output("git", "status", "--porcelain"), "存在未提交的修改，请先检查工作区")
    return output("git", "rev-parse", "HEAD")


class GitHub:
    def __init__(self):
        # 支持仅为当前仓库配置独立的 GitHub CLI，不在仓库中保存凭据。
        def setting(key, default=""):
            return output("git", "config", "--local", "--default", default, "--get", "windowpeek." + key)

        self.gh = setting("gh", "gh")
        config = setting("ghConfigDir")
        if config:
            os.environ["GH_CONFIG_DIR"] = config
        os.environ.update(GH_HOST="github.com", GH_PROMPT_DISABLED="1", GIT_TERMINAL_PROMPT="0")
        allowed = {URL, URL + ".git", f"git@github.com:{REPO}.git"}
        for flags in ([], ["--push"]):
            require(output("git", "remote", "get-url", *flags, "--all", "origin") in allowed,
                    "origin 必须指向 " + URL)
        self.git = ["git", "-c", "credential.helper=", "-c",
                    "credential.helper=!" + shlex.quote(self.gh) + " auth git-credential"]
        user = json.loads(remote_read(self.gh, "api", "user"))
        self.author = user["login"]
        self.email = f"{user['id']}+{self.author}@users.noreply.github.com"

    def api(self, path):
        return json.loads(remote_read(self.gh, "api", f"repos/{REPO}/{path}"))

    def refs(self, tag):
        lines = remote_read(*self.git, "ls-remote", "origin", "refs/heads/main", "refs/tags/" + tag)
        return {ref: sha for sha, ref in (line.split() for line in lines.splitlines())}

    def releases(self, tag):
        # 按 ID 复核草稿，避免同名的历史记录被覆盖。
        rows = remote_read(self.gh, "api", f"repos/{REPO}/releases?per_page=100", "--paginate",
                      "--jq", ".[] | [.id,.tag_name] | @tsv")
        return [int(i) for i, name in (row.split("\t", 1) for row in rows.splitlines()) if name == tag]

    def preflight(self, tag, previous, base, info, fingerprint):
        refs = self.refs(tag)
        require("refs/heads/main" in refs and "refs/tags/" + tag not in refs and not self.releases(tag),
                "远端缺少 main，或该版本已存在标签、草稿或 Release")
        run("git", "merge-base", "--is-ancestor", refs["refs/heads/main"], base)
        require(self.api("releases/latest")["tag_name"] == "v" + previous,
                "上一正式版与本地版本号不一致，请先同步 main")
        previous_info = self.api(f"contents/{PLIST}?ref=v{previous}")
        old = plistlib.loads(base64.b64decode(previous_info["content"]))
        require(int(old["CFBundleVersion"]) < int(info["CFBundleVersion"]), "构建号必须高于上一正式版")
        for key in ("CFBundleIdentifier", "SUPublicEDKey", "SUFeedURL"):
            require(old[key] == info[key], f"{key} 已变更，请先核对升级兼容性")
        # 仅允许从最后一个临时签名版本首次迁移。此后缺失、读取失败或变更都必须停止。
        require(old["CFBundleShortVersionString"] == previous and version_tuple(previous) >= (1, 1, 3),
                "上一正式版标签与实际版本不匹配或不支持迁移")
        if previous != "1.1.3":
            previous_pin = self.api(f"contents/{SIGNING_IDENTITY}?ref=v{previous}")
            pin = signing_fingerprint(base64.b64decode(previous_pin["content"]).decode())
            require(pin == fingerprint, "代码签名证书与上一正式版不一致，停止发布以保护已授权的权限")
        return refs

    def check_release(self, release, release_id, tag, notes, files, draft):
        require(release["id"] == release_id and release["tag_name"] == tag
                and release["draft"] == draft and not release["prerelease"]
                and release["body"].replace("\r\n", "\n").strip() == notes.strip(),
                "GitHub 版本、状态或发布说明不一致")
        assets = release["assets"]
        require(len(assets) == len(files) and {a["name"] for a in assets} == set(files),
                "GitHub 附件清单不匹配")
        for asset in assets:
            file = files[asset["name"]]
            if asset["name"] == update_filename(tag[1:]):
                require(asset.get("label") == package_name(tag[1:]), "安装包显示名称不匹配")
            require(asset["state"] == "uploaded" and asset["size"] == file.stat().st_size,
                    f"{file.name} 上传不完整")
            if draft:
                data = remote_read(self.gh, "api", f"repos/{REPO}/releases/assets/{asset['id']}",
                                   "-H", "Accept: application/octet-stream", binary=True)
                require(data == file.read_bytes(), f"草稿附件 {file.name} 与构建产物不一致")

    def verify_readme(self, ref, expected):
        for attempt in range(4):
            try:
                if base64.b64decode(self.api("readme?ref=" + ref)["content"]) == expected:
                    return
            except subprocess.CalledProcessError:
                if attempt == 3:
                    raise
            if attempt < 3:
                time.sleep(2 ** attempt)
        raise ValueError(f"GitHub 的 {ref} README 与预览不符")

    def mirror_head(self):
        lines = remote_read(*self.git, "ls-remote", "origin", MIRROR_REF, "refs/tags/updates")
        refs = {ref: sha for sha, ref in (line.split() for line in lines.splitlines())}
        require("refs/tags/updates" not in refs, "存在同名 updates 标签，无法确定 Raw 下载分支")
        return refs.get(MIRROR_REF)

    def publish_mirror(self, files):
        """只接收已验签并与正式版公开下载逐字节核对过的附件，支持原样重试。"""
        feed = files["appcast.xml"].read_bytes()
        version, build = mirror_version(feed)
        dmg = update_filename(version)
        require(set(files) == {"appcast.xml", dmg}, "镜像附件与版本不符")

        # 直接写 Git 对象，避免受 .gitignore、换行转换及 LFS 过滤影响，不切换工作区。
        def blob(data):
            return subprocess.check_output(["git", "hash-object", "-w", "--stdin"], input=data).decode().strip()

        changes = {MIRROR_MARKER: blob((URL + "\n").encode()), "appcast.xml": blob(feed),
                   dmg: blob(files[dmg].read_bytes())}
        head = self.mirror_head()
        entries = {}
        if head:
            remote_read(*self.git, "fetch", "--no-tags", "--no-write-fetch-head", "--refmap=", "origin", MIRROR_REF)
            for line in output("git", "ls-tree", "-z", head).split("\0")[:-1]:
                attrs, name = line.split("\t", 1)
                mode, kind, oid = attrs.split()
                require(mode == "100644" and kind == "blob" and (name in {MIRROR_MARKER, "appcast.xml"}
                        or re.fullmatch(r"WindowPeek-[0-9]+\.[0-9]+\.[0-9]+\.dmg", name)),
                        "远端 updates 含非镜像文件，停止同步")
                entries[name] = oid
            require(entries.get(MIRROR_MARKER) == changes[MIRROR_MARKER] and "appcast.xml" in entries,
                    "远端 updates 不是本项目创建的镜像分支")
            if all(entries.get(name) == oid for name, oid in changes.items()):
                return head
            require(dmg not in entries, "已有同名安装包或版本清单不一致，拒绝覆盖")
            old, old_build = mirror_version(subprocess.check_output(["git", "cat-file", "blob", entries["appcast.xml"]]))
            require(version_tuple(version) > version_tuple(old) and build > old_build,
                    "镜像版本或构建号不能回退")

        entries.update(changes)
        tree = output("git", "mktree", input="".join(
            f"100644 blob {oid}\t{name}\n" for name, oid in entries.items()))
        commit = output("git", "-c", "user.name=" + self.author, "-c", "user.email=" + self.email,
                        "commit-tree", tree, *(["-p", head] if head else []), "-m", "Mirror WindowPeek v" + version)
        # 单次快进同时更新清单和安装包。旧版 DMG 保留给仍读到 CDN 缓存清单的客户端。
        run(*self.git, "push", "--no-follow-tags", "origin", f"{commit}:{MIRROR_REF}")
        require(self.mirror_head() == commit, "远端 updates 未指向已校验的镜像提交")
        return commit

    def publish(self, source, base, refs, tag, notes, files):
        run("git", "-C", source, "-c", "user.name=" + self.author, "-c", "user.email=" + self.email,
            "commit", "--only", "-m", "Release WindowPeek " + tag, "--", PLIST, "README.md")
        commit = output("git", "-C", source, "rev-parse", "HEAD")
        require(not output("git", "-C", source, "status", "--porcelain"), "临时源码存在其他变更")
        require(clean_head() == base and self.refs(tag) == refs and not self.releases(tag),
                "构建期间本地或远端状态发生变化，已停止")
        print("创建草稿并逐字节复核附件…", flush=True)
        # GitHub 的显示标签和下载地址分开维护，同一份 DMG 只上传一次。
        label = package_name(tag[1:])
        assets = [f"{file}#{label}" if name == update_filename(tag[1:]) else file for name, file in files.items()]
        run(self.gh, "release", "create", tag, *assets, "--repo", REPO, "--draft", "--target", "main",
            "--title", PRODUCT + " " + tag[1:], "--notes-file", notes)
        ids = self.releases(tag)
        require(len(ids) == 1, "无法定位本次创建的唯一草稿")
        rid = ids[0]
        path = f"releases/{rid}"
        print(f"草稿 ID {rid}，若中断请先检查 {URL}/releases 和标签 {tag}。", flush=True)
        self.check_release(self.api(path), rid, tag, notes.read_text(), files, True)
        require(clean_head() == base and self.refs(tag) == refs, "上传期间代码或标签发生变化")
        # 先固定发布源码，等公开下载可用后再更新 main，避免首页提前指向草稿。
        run(*self.git, "push", "origin", f"{commit}:refs/tags/{tag}")
        expected = {**refs, "refs/tags/" + tag: commit}
        require(self.refs(tag) == expected, "上传标签期间远端分支或标签发生变化")
        run("git", "tag", tag, commit)
        readme = (source / "README.md").read_bytes()
        self.verify_readme(commit, readme)
        require(clean_head() == base, "本地分支已变更，请检查草稿")
        print(f"将草稿 {rid} 发布为正式版，并复查公开下载…", flush=True)
        run(self.gh, "api", f"repos/{REPO}/{path}", "--method", "PATCH", "--silent",
            "-F", "draft=false", "-f", "make_latest=true")
        for attempt in range(4):
            try:
                self.check_release(self.api("releases/latest"), rid, tag, notes.read_text(), files, False)
                for name, file in files.items():
                    link = FEED if name == "appcast.xml" else download_url(tag[1:])
                    dest = file.with_suffix(".download")
                    run("curl", "--proto", "=https", "--proto-redir", "=https", "--fail", "--location",
                        "--silent", "--show-error", "--max-time", "90", "--retry", "3", "--retry-all-errors",
                        "-o", dest, link)
                    require(dest.read_bytes() == file.read_bytes(), f"公开下载的 {name} 校验失败")
                break
            except (ValueError, subprocess.CalledProcessError):
                if attempt == 3:
                    print("已请求公开发布，但公开下载未通过复核，请立即检查 Release。", file=sys.stderr)
                    raise
                time.sleep(2 ** attempt)

        try:
            print(f"公开下载已通过校验，正在将 main 快进至 {tag}…", flush=True)
            require(self.refs(tag) == expected and clean_head() == base,
                    "发布期间分支已变化，请核对正式版标签并手动合入版本提交")
            run(*self.git, "push", "origin", f"{commit}:refs/heads/main")
            run("git", "merge", "--ff-only", commit)
            self.verify_readme("main", readme)
            print("已发布并通过校验：" + URL + "/releases/tag/" + tag)
        finally:
            # 主分支或 README 回读中断时仍同步已公开的附件。镜像失败不回滚正式版。
            try:
                mirror = self.publish_mirror(files)
                print(f"备用更新源已核对远端提交 {mirror}，Raw 缓存可能稍后刷新。")
            except (OSError, ValueError, KeyError, ET.ParseError, subprocess.CalledProcessError) as error:
                print(f"正式版 {tag} 已公开，备用更新源未通过校验，请仅重试镜像同步：{error}", file=sys.stderr)


def release(args):
    version_tuple(args.version)
    tag = "v" + args.version
    base = clean_head()
    require(not output("git", "tag", "--list", tag), f"本地标签 {tag} 已存在")
    with tempfile.TemporaryDirectory(prefix="WindowPeek-", suffix=".noindex") as tmp:
        source, artifacts = Path(tmp) / "source", Path(tmp) / "dist"
        run("git", "worktree", "add", "--quiet", "--detach", source, base)
        try:
            previous, info = update_info(source / PLIST, args.version)
            notes = (args.notes_file.read_text().strip() if args.notes_file else
                     f"[查看自 {previous} 以来的代码变更]({URL}/compare/v{previous}...{tag})")
            require(notes, "更新说明为空")
            env = dict(os.environ)
            fingerprint = configure_signing(source, env, args.dry_run)
            if not args.dry_run:
                github = GitHub()
                refs = github.preflight(tag, previous, base, info, fingerprint)

            if env.get("SPARKLE_ARCHIVE"):
                env["SPARKLE_ARCHIVE"] = str(Path(env["SPARKLE_ARCHIVE"]).resolve())
            print(f"构建 {tag}，构建号 {info['CFBundleVersion']}…", flush=True)
            run("./build.sh", artifacts, cwd=source, env=env)
            dmg = artifacts / package_name(args.version)
            feed = artifacts / "appcast.xml"
            if not args.dry_run:
                check_feed(feed, info, dmg, download_url(args.version))
            local_signing = env["WINDOWPEEK_LOCAL_SIGNING"] == "1"
            rule = inspect_dmg(dmg, info, Path(tmp) / "mounted", fingerprint, local_signing)
            # build.sh 已在公证流程末尾验证 stapler 票据，失败时不会导出 DMG。
            block = installation(args.version, rule, env["CODE_SIGN_IDENTITY"],
                                 bool(env.get("NOTARY_PROFILE")), local_signing)
            readme = source / "README.md"
            readme.write_text(replace_installation(readme.read_text(), block))
            digest = hashlib.sha256(dmg.read_bytes()).hexdigest()
            body = Path(tmp) / "notes.md"
            body.write_text(f"{block}\n\nDMG SHA-256 为 `{digest}`。\n\n## 本次更新\n\n{notes}\n\n"
                            f"限非商业使用。修改和再分发须保留版权及[许可声明]({URL}/blob/{tag}/LICENSE)。"
                            "Sparkle 适用其随附许可证。\n")
            if args.dry_run:
                print("以下为临时签名预演，未校验正式证书、签署 Sparkle 更新或推送发布。预演校验值不可用于正式包。")
                print(body.read_text())
                return
            # 仅对发布临时目录中的文件使用兼容路径，文件内容和签名不变。
            asset = dmg.rename(artifacts / update_filename(args.version))
            github.publish(source, base, refs, tag, body, {asset.name: asset, feed.name: feed})
        finally:
            # 仅移除本次创建的临时工作树，绝不清理当前项目中的用户文件。
            run("git", "worktree", "remove", "--force", source)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(prog="./release.sh", description="构建并发布星期五正式版")
    parser.add_argument("version", help="新版本号，例如 1.2.0")
    parser.add_argument("--dry-run", action="store_true", help="本机试打包，不签署更新或访问 GitHub 发布接口")
    parser.add_argument("--notes-file", type=Path, help="公开发布的 Markdown 更新说明")
    options = parser.parse_args()
    try:
        release(options)
    except (OSError, ValueError, KeyError, ET.ParseError, subprocess.CalledProcessError) as error:
        print(f"流程中止：{error}", file=sys.stderr)
        if not options.dry_run:
            print("如已开始上传，请检查 GitHub 草稿、分支和标签。已有版本不会被自动覆盖。", file=sys.stderr)
        sys.exit(1)
