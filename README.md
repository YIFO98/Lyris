<p align="center"><img src="docs/images/icon.webp" alt="Lyris 图标，浅色和深色" width="560"></p>

# Lyris

常驻菜单栏的 macOS 歌词应用：跟着 Spotify 或 Apple Music（「音乐」App）逐句同步，外语歌自动翻成中文。原生 SwiftUI + AppKit，开源免费。界面有简体中文和 English，默认跟随系统语言，可以在「设置 › 通用」里切换。

> **English**: Lyris is a native macOS menu bar app that shows time-synced lyrics for Spotify and Apple Music, with automatic translation, an Island for notched displays, a card, desktop lyrics and an immersive full-screen view. The interface is available in English and Simplified Chinese (Settings › General › Language). Requires an Apple Silicon Mac with macOS 14 or later.

**[下载 2.4.0](https://github.com/YIFO98/Lyris/releases/tag/v2.4.0)** · [所有版本](https://github.com/YIFO98/Lyris/releases) · macOS 14 或更新，Apple Silicon（M 系列芯片）

<p align="center"><img src="docs/images/immersive.webp" alt="沉浸全屏：大封面和双语歌词" width="860"></p>

## 亮点

### 1. Spotify 和 Apple Music 都能用

自动跟着正在放歌的那个 App，两个都在放时不来回跳，也可以固定一个。歌词、同步、翻译、播放暂停切歌、音量、随机和循环都不用登录。

登录 Spotify 是可选的，登录后多出：一键收藏到「喜欢的歌曲」、加到自己的歌单；Premium 账号还能换播放设备、单曲循环，在「接下来播放」里点一首直接切过去（后台切歌，不会把 Spotify 弹到前面）。登录用你自己创建的 Client ID，按 Spotify 2026 年 2 月起的规定，创建它的账号需要 Premium。Apple Music 的红心喜爱、单曲循环、「接下来播放」、直接点播「喜爱歌曲」与自建歌单、把当前歌曲加入歌单都走本机自动化，不用登录。

<p align="center"><img src="docs/images/card-queue.webp" alt="小卡片：悬停出现控制条，展开接下来播放" width="420"></p>

### 2. 五种形态，每块屏幕各选各的

- **灵动岛**：贴着屏幕顶边，顶部纯黑、往下溶进封面渐变，刘海屏上正好接住摄像头；也可以选整块通铺。展开后有控制条和内嵌队列。
- **小卡片和桌面歌词**：随手拖，松手吸附屏幕边缘和正中；悬停出现控制条、音量条和队列。背景可选封面渐变、通透毛玻璃（浅色网页上清晰不刺眼）、磨砂或纯色，一根「浓淡」滑块调到顺眼，`↺` 一键复位。
- **沉浸全屏**：大封面加双语大字，正在唱的一句从左到右亮起来。Esc 退出，空格暂停。
- **菜单栏实时歌词**：顶部菜单栏直接滚动当前一句，可选双语滚动、优先译文或只显示原文，能限宽避开刘海。
- **多屏独立**：每块屏幕单独选灵动岛、小卡片、桌面歌词或不显示；换形态默认只改当前这块屏。

<p align="center"><img src="docs/images/island.webp" alt="刘海屏上的灵动岛" width="720"></p>
<p align="center"><img src="docs/images/desktop-queue.webp" alt="桌面歌词：控制条和内嵌队列" width="760"></p>

<table>
  <tr>
    <td width="50%" align="center"><img src="docs/images/popup.webp" alt="菜单栏弹窗：播放控制、每块屏幕的形态、菜单栏歌词开关" width="340"></td>
    <td width="50%" align="center"><img src="docs/images/glass.webp" alt="通透毛玻璃背景的桌面歌词，盖在浅色页面上" width="340"><br><sub>通透毛玻璃盖在浅色页面上，清晰不刺眼</sub><br><br><img src="docs/images/appearance-settings.webp" alt="外观设置：实时预览、浓淡滑块和一键复位" width="340"><br><sub>外观设置：实时预览，一根滑块，<code>↺</code> 复位</sub></td>
  </tr>
</table>

### 3. AI 翻译和逐句解读，翻过的不再花钱

- **引擎随你选**：macOS 26 自带的离线翻译（免费），或者填自己的 Claude、DeepSeek、通义千问、Gemini、任意 OpenAI 兼容接口的 Key。Key 存在系统钥匙串里。
- **整首一次翻**：外语歌一加载就整首翻成简体中文，译文和原句共用时间轴，不会错位。中文歌（含繁体、粤语）默认不翻，也可以设哪些语言不翻。
- **解释这一句**：歌词窗里右键一句，让同一个模型讲讲意思、俚语和梗。
- **本地存档，不重复扣费**：翻过、解释过的都存在本机，按歌手分文件夹放，按歌词内容的指纹匹配。同一首歌在 Spotify 和 Apple Music 里时长差一两秒也认得出，再听 0 消耗。设置里能看每个模型翻了多少首、用了多少 token、大概花了多少钱，也能一键暂停付费翻译。

<p align="center"><img src="docs/images/explain.webp" alt="逐句解读卡片，标着本地存档、0 消耗" width="620"></p>
<p align="center"><img src="docs/images/translation-settings.webp" alt="翻译设置：引擎、哪些歌要翻、接口地址和模型" width="580"></p>

### 4. 配置按模块导出导入

「设置 › 通用」里可以把外观与皮肤、屏幕布局与快捷键、翻译偏好与单价分别勾选，导出成一个 JSON，换电脑或调乱了随时恢复。

- API Key 和 Spotify Client ID **默认不导出**；手动勾上才会写进文件，文件权限设成只有你自己能读。Spotify 登录令牌从不导出。
- 导入别人给的配置时，如果它会把翻译接口改到新的地址，Lyris 会列出新地址并默认不改，免得你的 Key 被发到别处。

## 下载和第一次打开

1. 到 [Releases](https://github.com/YIFO98/Lyris/releases) 下载最新的 `Lyris-….zip`，双击解压，把 `Lyris.app` 拖进「应用程序」文件夹。
2. 第一次双击时 macOS 会说无法验证开发者（Lyris 没有经过 Apple 公证）。先点「完成」，再打开「系统设置 › 隐私与安全性」，往下滚到「安全性」，点「仍要打开」，输入登录密码。这个按钮在你尝试打开后一小时内有效，之后就能正常双击打开。（[Apple 官方说明](https://support.apple.com/zh-cn/guide/mac-help/mh40616/mac)）
3. Lyris 不在程序坞里显示，打开后到屏幕右上角菜单栏找带符尾的 L 形图标。
4. 在 Spotify 或「音乐」里放一首歌，macOS 会问「Lyris 想要控制 Spotify」（或「音乐」），点「好」。点错了可以到「系统设置 › 隐私与安全性 › 自动化」里，打开 Lyris 下面对应的开关。
5. 可选：用 API 翻译时在「设置 › 翻译」填 Key；要收藏、歌单和队列时在「设置 › 通用」登录 Spotify，那里有拿 Client ID 的三步说明。

安装包是临时签名（ad hoc）的，装了新版本后 macOS 可能会再问一次自动化权限，再点一次「好」即可。

## 其他功能

- **歌词窗口**：封面颜色做的渐变背景，整页歌词跟着播放滚动，点任意一句跳过去；可以导入、导出 LRC，手动校准时间。
- **手动搜索歌词**　点「搜索」才会把搜索词发给 LRCLIB。保留默认的歌名和歌手时，如果没找到匹配的带时间歌词，Lyris 会再用歌名查一次。自己改写的搜索词只查一次。同名歌可能完全不同，列表里的时长差只能帮助挑选版本。
- **本曲对齐**　手动搜索后可在有人声的段落点「听歌选词并对齐」，用同一段声音比对前 8 份带时间歌词，按结果顺序尝试最多 3 种本机可用的离线语言。简体和繁体中文可以共用一个本机模型。也可以核对单份结果，或在歌词窗口点波形按钮校准现有歌词。预览合拍再保存。点一句可把那句对到当前播放位置，越唱越偏时勾选「再点一句校速」，再点相隔至少 20 秒的一句。校准只影响这首歌的这份时间轴，原始 LRC、译文与全局延迟保持不变。
- **卡片缩放和队列回看**：小卡片拖边或拖角自由缩放，够大时显示大封面；队列往上滚能回看之前播过的歌，登录 Spotify 后收藏过的歌带红心标记。
- **唱到哪亮到哪**：LRC 没有逐字时间，按这句大概要唱多久推进，句后长间奏不会拖慢。
- **快捷键和自动隐藏**：全局快捷键（默认 ⌃⌥⌘ 加 L / S / ← / → / F）显示隐藏、收藏、校准、沉浸全屏；指定的应用（默认 OBS）运行时自动隐藏屏幕上的歌词；`lyris://hide` 等链接可以交给「快捷指令」按专注模式自动隐藏。
- **选屏**：自动选屏（刘海屏 → 内建屏 → 有菜单栏的屏），显示器插拔或重新排列后按同一规则重新摆放。

## 从源码编译

需要 Xcode 16 以上，或对应版本的 Command Line Tools（Swift 6）。双击仓库根目录的 `启动 Lyris.command`，或者在终端里：

```bash
scripts/build-app.sh --install
```

钥匙串里有 Apple Development 证书时脚本会自动用它签名，重新编译后不用再授权；没有证书就用临时签名。

## 工作方式

- 播放信息：通过 macOS 自动化（Apple 事件）读取本机 Spotify 或「音乐」App，不需要登录，也不调用网页 API。只问已经开着的那个 App，不会替你打开它；你退出播放器后，Lyris 也不会把它再拉起来。
- Spotify 网页 API：登录后才用。收藏和歌单用 `/me/library`、`/me/playlists`；单曲循环、换设备、接下来播放、放歌单用 `/me/player` 那一组（要 Premium，2026 年 2 月的开发模式调整没有动这些接口）。
- 歌词：先用你导入的 LRC 和「音乐」App 曲目内嵌的时间轴歌词，再查本地缓存，接着查开源词库 [LRCLIB](https://lrclib.net)。找不到的结果缓存 3 天，避免反复请求。
- 换名再找：当 LRCLIB 没找到带时间轴的歌词时（包括日文、韩文、中文歌曲以及纯英文标题的曲目，因为纯英文标题也可能是美区上架的亚洲曲库发行），Lyris 会经无 Cookie 的隔离会话向 Apple 公开的 [iTunes Search API](https://performance-partners.apple.com/search-api) 查美区及台港/日韩区的歌名、歌手名和曲目/专辑目录 ID（比如「ヴァンパイア」是 Vampire、「Rhythm of the Rain」是「聽見下雨的聲音」、「孙燕姿」是 Yanzi Sun），拿到对应别名后再查一次 LRCLIB。发给 Apple 的只有歌名、歌手或目录 ID，不用登录、不带账号和 Cookie；要同歌手且时长与版本相符才采用；每分钟最多 15 次请求。可以在「设置 › 歌词 › 找歌词」随时关掉（关掉后不向 Apple 发任何别名查询）。
- 第三方补充词库（公开版默认停用）：未核清公开授权的第三方歌词源（如酷狗公开接口）在公开构建中保持停用，且设置开关默认关闭，不会在未授权时对外发送歌词查询或手动搜索词。
- **Apple Music 封面**　每次切歌或曲目信息更新都会重新核对封面。缺图时会查本机资料库和歌单里的同曲同专辑，并在约 1、3、7、15 秒后复查「音乐」App。可从播放菜单选择「重新获取当前封面」。公开构建停用 Apple 目录在线补图。
- **听歌对齐的隐私**　仅在主动点击后，才会请求 macOS 的语音识别与系统音频权限。需要 macOS 14.2 或更新版本和可用的本机离线识别。只短时分析当前播放器的输出，最多 20 秒。不开麦克风，不保存或上传音频、识别稿，也不调用翻译 API 做校准。受保护的音源、远端播放、静音或无法确认唱词时，可直接点一句。采用新歌词后仍按原有自动翻译设置处理，在线翻译可能产生费用。
- 检查更新：Lyris 每天最多自动检查一次有没有新版本，在「设置 › 关于」可以关，也可以手动点「检查更新」。请求发给 GitHub Releases（`github.com`，那里还没有更新清单时再问一次 `api.github.com`）。官方发布的包如果带了更新公钥，会先问项目自己的下载源，GitHub 连不上时再试 `ghfast.top` 和 `gh-proxy.com` 这两个第三方加速站。请求里只有 Lyris 的版本号，没有账号和听歌信息；和打开任何网站一样，对方能看到你的 IP。点「立即更新」才会下载安装包，大小和 SHA-256 对得上才装（带公钥的包还要过 Ed25519 签名）；旧版本移到废纸篓，不删除。
- 共享译文库（默认不联网）：在「设置 › 翻译」点「同步最新共享译文库」时，Lyris 下载一个整包的静态文件 `translations-pack-v2.json`，在本机按歌词指纹匹配，不按单首歌查询，同步时也不上传任何东西；打开「每周自动同步」后每 7 天下载一次。下载顺序是项目自己的下载源（官方发布的包才有）、`raw.githubusercontent.com` 上的 [Lyris-Translations](https://github.com/YIFO98/Lyris-Translations) 仓库、`ghfast.top` 和 `gh-proxy.com` 两个第三方加速站。词包里没有歌词原文：每句原文只留一段哈希，Lyris 拿你正在看的歌词算出同样的哈希来对上译文。词包没有签名校验，里面的内容只当译文显示，不会盖掉你自己翻的。「导出我的脱敏译文贡献包」只在本机写一个文件，里面有歌名、歌手、每句原文的哈希和译文，不含原文、翻译时间、播放器和接口地址；交不交给词库由你决定。「一键投稿新译文…」只在你点了确认后才上传：Lyris 先下载当前词包，算出词库还没收录的歌，在弹窗里列给你看；确认后把这些歌的歌名、歌手、每句原文的哈希和译文发到 `lyris.duyifo.com/api/contribute`，网关校验后写进 Lyris-Translations 仓库的一个待审 PR，审过才进词库。网关会看到你的 IP，只用来做每小时 3 次的限流，不写进仓库。
- 翻译：只翻歌词里不重复的句子，整首一次发出，结果按原句挂回时间轴，所以不会和原文错开。中文歌（简体、繁体、中英混唱）和自带双语的歌词不翻。API Key 存在钥匙串里。
- 翻译顺序：先读本地存档（任何引擎翻过的都算，0 消耗）→ 系统翻译先顶上 → 选了 API 时再用 API 译一遍替换。关掉自动翻译或暂停 API 时，存档照样显示。设置里能看到每个模型翻了多少首、用了多少 token、大约花了多少钱，可以按人民币、美元、欧元或日元显示（汇率可改），单价也能按人民币填。
- 解释一句：先读本地存档，没有才问模型，结果存在翻译存档旁的 `Explanations/`；暂停 API 时只读存档。用量统计里单独记次数。
- 快捷键用系统公开的 `RegisterEventHotKey`，不需要辅助功能权限，也看不到其他按键。macOS 没有公开接口判断「是否正在录屏」，所以自动隐藏按指定应用是否在运行来判断。
- 链接：`lyris://hide`、`lyris://show`、`lyris://toggle`、`lyris://immersive`、`lyris://like`。终端里 `open lyris://toggle` 也行。
- 数据位置：`~/Library/Application Support/Lyris/`。`Lyrics/Manual/` 是导入的歌词，`Lyrics/ManualBackups/` 保留被新稿覆盖前的手工稿，更早的备份放在 `Earlier/`（备份失败时中止覆盖）。「移除本曲导入稿」把当前文件移到 `Lyrics/ManualBackups/Removed/`，可重新导入恢复。借用的别名稿和相邻时长稿仅供显示。`Lyrics/Cache/` 是下载缓存，`Lyrics/Translations/` 是翻译存档，按歌手分文件夹（可以在设置里改到 iCloud 云盘），`History/` 是纯离线听歌历史，`usage.json` 是用量统计。文件名是「歌名 - 歌手 [语言·引擎·短哈希].json」，在访达里能直接认出是哪首；旧版的纯哈希文件照样读，读到时自动改成新名字。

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
scripts/build-app.sh --zip      # 另外打一个 .build/Lyris.zip
python3 scripts/icon/make-icns.py  # 改了图标母版后重新生成 Lyris.icns（要 Node、Playwright 和 Pillow）
```

每次推送到 main 或提交 PR，GitHub Actions 会在 Linux 上跑核心测试，并在 macOS 26 上编译、测试、打包，打好的 `Lyris.zip` 可以在该次运行的 Artifacts 里下载。

## 路线

- [x] 2.0：多屏、菜单栏、灵动岛、悬浮歌词、歌词窗口、LRC 导入导出、时间校准、自动翻译
- [x] 翻译风格、解释一句、沉浸全屏、全局快捷键、自动隐藏
- [x] 唱到哪亮到哪、封面渐变卡片和菜单栏弹窗、紧凑卡片、灵动岛短句收窄、可读的存档文件名、多币种用量
- [x] Spotify 加到歌单、翻译语言规则、形态直接互切、弹窗和设置界面新外观
- [x] Apple Music（谁在放跟谁）
- [x] 每首歌单独的时间校准
- [ ] macOS 15 上的系统翻译
- [x] 新图标「刘海里的光」和菜单栏图标，名字保留 Lyris
- [x] 菜单栏实时歌词、灵动岛内嵌队列、Spotify 后台切歌、存档按歌手分文件夹、配置导出导入
- [ ] 签名公证的正式发布包
