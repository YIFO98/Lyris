# Lyris

常驻菜单栏的歌词，跟着 Spotify 或 Apple Music（「音乐」App），原生 macOS 应用（SwiftUI + AppKit）。

- **灵动岛**：在带刘海的屏幕上贴着摄像头两侧显示封面和当前歌词，短句时自动收窄，悬停或点击展开播放控制。
- **小卡片和桌面歌词**：可拖动的紧凑卡片（封面、歌词、翻译、可拖的进度条）或一条大号歌词条，位置按显示器分别记住；背景可选封面渐变、液态玻璃、磨砂、纯色。
- **歌词窗口**：封面颜色做的渐变背景，整页歌词跟着播放滚动，点任意一句跳过去。
- **唱到哪亮到哪**：正在唱的一句从左到右柔和亮起来。LRC 没有逐字时间，按这句大概要唱多久推进，句后长间奏不会拖慢。
- **自动翻译**：外语歌词一加载就整首翻成简体中文，译文跟原句共用时间轴。可选 macOS 26 自带的离线翻译（免费），或填自己的 Claude / OpenAI 兼容 API Key；翻过的歌存在本地。中文歌（含繁体、粤语）默认不翻，也可以设哪些语言不翻、单独翻某一首。
- **多显示器**：自动选屏（刘海屏 → 内建屏 → 有菜单栏的屏），也可以指定某一台；显示器插拔或重新排列后按同一规则重新摆放。
- **翻译风格和解释**：API 翻译可选直译、意译、诗意押韵，各自存档；歌词窗里右键一句「解释这一句」，让同一个模型讲讲意思、俚语和梗，每句只付一次费。
- **沉浸全屏**：选一块屏进系统全屏，大字歌词居中滚动；Esc 退出，空格暂停，鼠标不动几秒后控件和指针自动隐藏。
- **播放来源和音量**：自动跟着正在放歌的那个 App（Spotify 或「音乐」），两个都在放时不来回跳，也可以固定一个。灵动岛、卡片、桌面歌词上有喇叭按钮（点一下静音），鼠标停在上面滚动滚轮调音量；菜单栏和歌词窗里有音量条、随机和循环。
- **快捷键和自动隐藏**：全局快捷键（默认 ⌃⌥⌘ 加 L / S / ← / → / F）显示隐藏、收藏、校准、沉浸全屏；指定的应用（默认 OBS）运行时自动隐藏屏幕上的歌词；`lyris://hide` 等链接可以交给「快捷指令」按专注模式自动隐藏。

> 2.0 是从零重写的版本。Spotify 账号登录是可选的，用来一键收藏到「喜欢的歌曲」、把当前歌加到自己的歌单；Premium 账号还能单曲循环、换播放设备、看接下来播放、直接放歌单。歌词、同步、翻译、播放暂停切歌、音量、随机都不需要登录。用自己的 Client ID 登录时，创建它的 Spotify 账号需要 Premium（Spotify 2026 年 2 月起的规定）。

## 系统要求

- macOS 14 或更新
- Spotify 桌面版或「音乐」App（至少一个）
- 编译需要 Xcode 16 以上，或对应版本的 Command Line Tools（Swift 6）

## 安装和运行

最简单：双击仓库根目录的 `启动 Lyris.command`，它会编译、装到「应用程序」并打开。

或者在终端里：

```bash
scripts/build-app.sh --install
```

第一次运行时 macOS 会问「Lyris 想要控制 Spotify」（用 Apple Music 时是「音乐」），点「好」。点错了可以到「系统设置 › 隐私与安全性 › 自动化」里打开。

钥匙串里有 Apple Development 证书时脚本会自动用它签名，这样重新编译后不用再授权一次；没有证书就用临时签名，每次重新编译后可能要再允许一次。

## 工作方式

- 播放信息：通过 macOS 自动化（AppleScript）读取本机 Spotify 或「音乐」App，不需要登录，也不调用网页 API，只在 App 已经开着时才读，不会替你打开它。
- Spotify 网页 API：登录后才用。收藏和歌单用 `/me/library`、`/me/playlists`；单曲循环、换设备、接下来播放、放歌单用 `/me/player` 那一组（要 Premium，2026 年 2 月的开发模式调整没有动这些接口）。
- 歌词：先用你导入的 LRC，再查本地缓存，最后查 [LRCLIB](https://lrclib.net)。找不到的结果缓存 3 天，避免反复请求。
- 翻译：只翻歌词里不重复的句子，整首一次发出，结果按原句挂回时间轴，所以不会和原文错开。中文歌（简体、繁体、中英混唱）和自带双语的歌词不翻。API Key 存在钥匙串里。
- 翻译顺序：先读本地存档（任何引擎翻过的都算，0 消耗）→ 系统翻译先顶上 → 选了 API 时再用 API 译一遍替换。关掉自动翻译或暂停 API 时，存档照样显示。设置里能看到每个模型翻了多少首、用了多少 token、大约花了多少钱，可以按人民币、美元、欧元或日元显示（汇率可改），单价也能按人民币填。
- 解释一句：先读本地存档，没有才问模型，结果存在翻译存档旁的 `Explanations/`；暂停 API 时只读存档。用量统计里单独记次数。
- 快捷键用系统公开的 `RegisterEventHotKey`，不需要辅助功能权限，也看不到其他按键。macOS 没有公开接口判断「是否正在录屏」，所以自动隐藏按指定应用是否在运行来判断。
- 链接：`lyris://hide`、`lyris://show`、`lyris://toggle`、`lyris://immersive`、`lyris://like`。终端里 `open lyris://toggle` 也行。
- 数据位置：`~/Library/Application Support/Lyris/`。`Lyrics/Manual/` 是导入的歌词，`Lyrics/Cache/` 是下载缓存，`Lyrics/Translations/` 是翻译存档（可以在设置里改到 iCloud 云盘），`usage.json` 是用量统计。文件名是「歌名 - 歌手 [语言·引擎·短哈希].json」，在访达里能直接认出是哪首；旧版的纯哈希文件照样读，读到时自动改成新名字。

## 代码结构

```
Package.swift
Sources/
  LyrisKit/          与界面无关的核心，Linux 上也能编译和测试
    Playback/        曲目模型、播放时钟、Spotify 和「音乐」脚本输出解析、来源选择、音量
    Spotify/         登录、收藏、歌单、Premium 播放控制（网页 API）
    Lyrics/          LRC 解析、匹配打分、LRCLIB、缓存、歌词服务
    Translation/     翻译规划、翻译缓存、Claude 和 OpenAI 兼容接口、解释一句、用量
    Display/         选屏规则、灵动岛和悬浮歌词的几何计算
    Controls/        快捷键组合、lyris:// 链接、自动隐藏规则、沉浸全屏字号
  Lyris/             macOS 应用
    App/             入口、AppModel
    Playback/        Spotify 和「音乐」桥接、播放控制、封面
    Lyrics/          歌词加载、歌词窗口、沉浸全屏
    Translation/     系统翻译、钥匙串、用量记录
    Controls/        全局快捷键、自动隐藏监听
    Overlay/         显示器监听、浮层面板和摆放
    Views/           灵动岛、悬浮歌词、菜单栏弹窗、通用组件
    Settings/        偏好设置、登录启动、设置窗口
Tests/LyrisKitTests/ 核心测试
Packaging/           Info.plist、权限声明、图标（Icon/LyrisIcon.svg 是母版）
scripts/build-app.sh 打包 Lyris.app
scripts/icon/        从母版生成 Lyris.icns
```

## 开发

```bash
swift test                      # 核心测试
swift build                     # 编译（macOS 上包含应用）
scripts/build-app.sh            # 打包到 .build/Lyris.app
python3 scripts/icon/make-icns.py  # 改了图标母版后重新生成 Lyris.icns（要 Node、Playwright 和 Pillow）
```

每次推送到 main 或提交 PR，GitHub Actions 会在 Linux 上跑核心测试，并在 macOS 26 上编译、测试、打包，打好的 `Lyris.zip` 可以在该次运行的 Artifacts 里下载。

## 路线

- [x] 2.0：多屏、菜单栏、灵动岛、悬浮歌词、歌词窗口、LRC 导入导出、时间校准、自动翻译
- [x] 翻译风格、解释一句、沉浸全屏、全局快捷键、自动隐藏
- [x] 唱到哪亮到哪、封面渐变卡片和菜单栏弹窗、紧凑卡片、灵动岛短句收窄、可读的存档文件名、多币种用量
- [x] Spotify 加到歌单、翻译语言规则、形态直接互切、弹窗和设置界面新外观
- [ ] Apple Music（谁在放跟谁）
- [ ] 每首歌单独的时间校准
- [ ] macOS 15 上的系统翻译
- [x] 新图标「刘海里的光」和菜单栏图标，名字保留 Lyris
- [ ] 签名公证的正式发布包
