# Lyris 协作规则

## 产品

- 只做 macOS。原生 SwiftUI + AppKit，SwiftPM 工程，不加 Xcode 工程、Windows 或跨平台壳。
- 2.0 于 2026-12 从零重写，1.x 代码已删除。不要恢复旧代码或旧的荧光绿设计约定；新的视觉方向、图标和品牌改动先经小夫同意。
- 只用公开 API。屏幕几何（刘海、安全区、可见区域）一律在运行时从 `NSScreen` 读取，不写死机型尺寸。
- 播放信息只走本机 Spotify 或「音乐」App 的自动化（Apple Events）。Spotify 网页 API 只在小夫自己登录后用于收藏、歌单和 Premium 播放控制（第七轮小夫同意）。新增网络服务、账号授权或付费 API 前先问小夫。

## 结构

- `Sources/LyrisKit`：与界面无关的核心，只依赖 Foundation，必须能在 Linux 上编译和测试。新逻辑优先放这里并配测试。
- `Sources/Lyris`：macOS 应用层，只做系统桥接、状态编排和视图。
- 界面文案两种语言一起写：`tr("中文", "English")`（见 `LyrisKit/Localization/L10n.swift`），不用 `.strings` 资源。写进文件的名字（服务名、存档文件夹名、歌词来源）不跟界面语言变，显示时再用 `L10n.service` 转。
- 选屏和摆放规则在 `LyrisKit/Display/DisplayLayout.swift`；改多屏行为先改这里的测试。

## 数据

- 用户数据在 `~/Library/Application Support/Lyris/`。导入的歌词（`Lyrics/Manual/`）和用户设置属于用户，清理代码或缓存时不得删除。
- 仓库里旧的 `LyrisData/`（1.x 留下的本地数据）已被忽略，不要删除或提交。
- 不得提交 API Key、Client ID、令牌、Cookie、个人歌词、封面缓存或账号截图。

## 验证

- 改核心后跑 `swift test`。改应用层后至少要通过 CI 的 macOS 编译；能在真机上看效果时说明测了哪些屏幕组合。
- 没测过的就写没测过，不编造结果。

## Git

- 提交、推送、开 PR、发布都需要小夫授权；默认在功能分支上工作，用草稿 PR 交付。
