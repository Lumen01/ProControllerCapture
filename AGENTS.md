# AGENTS.md

本文件给在本仓库工作的 AI 助手提供指引。

## 项目概述

手柄截图（ProControllerCapture）是一款 macOS 菜单栏应用。连接 Switch Pro 手柄后，单按截图键截屏，连按两次开始录屏，录屏中单按结束并保存。

- 语言：Swift 6.2，严格并发（Swift 6 语言模式）
- 界面：SwiftUI，菜单栏常驻（`NSStatusItem` + `NSHostingMenu`）
- 屏幕采集：ScreenCaptureKit（截图用 `SCScreenshotManager`，录屏用 `SCStream` + `SCRecordingOutput`）
- 手柄输入：GameController，`GCInputButtonShare`
- 最低系统：macOS 26.0
- 构建：Swift Package Manager，单可执行目标 `ProControllerCapture`

## 构建与验证

```bash
# 仅编译验证（Agent 沙箱内也能跑）
swift build --disable-sandbox --configuration release --product ProControllerCapture

# 完整打包：release 构建 + 图标编译 + Apple Development 签名，输出 dist/手柄截图.app
./build.sh
```

- 在 WorkBuddy 等 Agent 沙箱内，`swift build` 必须带 `--disable-sandbox`。macOS 沙箱不能嵌套，否则会报 `sandbox-exec: sandbox_apply: Operation not permitted`。该开关只影响 `Package.swift` 清单的编译。
- `./build.sh` 里的签名需要钥匙串，只能在用户自己的终端运行。Agent 改完代码后，提醒用户自己跑 `./build.sh` 打包安装。
- 不要为了迁就沙箱去改 `build.sh`，CI 也用它。
- 仓库没有单元测试。每次改动至少做到 release 编译通过且零警告。
- 录屏逻辑可以脱离界面单独验证：把 `Sources/ProControllerCapture/ScreenRecording.swift` 和一个临时 `main.swift` 用 `swiftc -swift-version 6 -target arm64-apple-macos26.0` 编译后运行，录几秒再检查产出的 MP4。
- 手柄按键无法由 Agent 模拟，涉及按键流程的改动必须交给用户用真实手柄验收。

## 项目结构

```
Info.plist                                  App 的 Info.plist，版本号在这里
AppIcon.icon/                               Icon Composer 图标源文件
art/ProControllerCapture.png                README 用的应用图标（1024×1024）
build.sh                                    打包脚本
.github/workflows/build.yml                 CI：推 main 构建产物，推 v* 标签发布 Release
Sources/ProControllerCapture/
├── CaptureApp.swift                        入口、窗口、菜单栏菜单、设置页、关于页
├── CaptureModel.swift                      核心状态：手柄按键判定、截图、录屏的开始与结束
├── ScreenRecording.swift                   录屏会话，每台显示器一个 SCStream
├── CaptureScope.swift                      截图范围（当前活动显示器 / 所有显示器）
├── CaptureStatusIcon.swift                 菜单栏图标绘制
├── ClipboardHistoryView.swift              剪贴板截图列表
└── UpdateModel.swift                        检查更新
```

## 实现要点

- **按键判定**（`CaptureModel.handleCaptureButton`）：单按后在 0.3 秒（`doublePressInterval`）内再按一次视为双击。第一次按下时立即取图，只把保存推迟到截止时间，这样截图内容不延迟；第二次按下时取消这次截图并开始录屏。录屏中按下即结束。
- **录屏**（`ScreenRecordingSession`）：每台显示器一路 `SCStream` 加 `SCRecordingOutput`，由系统直接写出 H.264 MP4。`capturesAudio` 打开，录入系统声音（48 kHz 立体声），不录麦克风；系统声音是全局的，所以多显示器时每个文件带相同的声音。录屏期间应用自己不发声音（`excludesCurrentProcessAudio`）。
- 录屏音频的验证方法：录屏时用 `afplay` 循环播一个系统提示音（必须是别的进程，当前进程的声音会被排除），录完后用 `AVAssetReader` 解码音轨算峰值；峰值大于 0 说明声音确实录进去了。
- `SCRecordingOutput` 的 `delegate` 是弱引用，中转对象必须自己持有，否则结束回调永远不会到来。
- 视频编码默认 H.265（HEVC），可在设置页和菜单里切到 H.264（`RecordingCodec`，存在 `recordingCodec`）。`SCRecordingOutputConfiguration` 不开放码率设置，所以 HEVC 的体积和 H.264 基本持平，实测两者都在同一区间（约 16–140 MB/分钟，取决于画面变化）。默认用 HEVC 是产品决定，界面说明不要写「体积更小」。若机器不支持所选编码，会回退到 H.264。
- 退出应用或停用手柄截图时，先结束录屏再继续，否则文件不完整。入口在 `CaptureAppDelegate.applicationShouldTerminate`。
- `UpdateVersion` 只接受三段式版本号（`1.2.3`），比较时逐段比大小。

## 版本号规范

版本号由 AI 按变更类型主动升级，写进 `Info.plist`，不必等用户提醒。

- 格式：`主版本.次版本.修订号`（`CFBundleShortVersionString`），Git 标签为 `v主版本.次版本.修订号`。
- 升级规则：
  - 修复缺陷、调整文案 → 修订号加 1
  - 新增功能 → 次版本加 1，修订号归零
  - 不兼容的改动 → 主版本加 1，其余归零
- `CFBundleVersion` 是构建号，每次升版本时加 1，只增不减。历史上从 3 起步（1.0.2 的构建号是 5），不要去「修正」已发布的值。
- 已有标签：`v1.0.0`、`v1.0.1`、`v1.0.2`、`v1.1.0`、`v1.2.0`。当前源码版本：`1.3.0`（构建号 8）。

## 发布流程

1. 改完代码，按上面的规则升版本，更新 `README.md` 里涉及的行为说明。
2. 经用户确认后再推送到 `main`。推 `main` 只构建产物，不发布。
3. 用户确认后创建并推送标签，标签必须与 `Info.plist` 的版本完全一致，CI 会校验：

   ```bash
   git tag -a v1.3.0 -m "手柄截图 1.3.0"
   git push origin v1.3.0
   ```

4. 推送标签会触发 GitHub Actions，把 `ProControllerCapture-<版本>-macOS-arm64.zip` 发到 GitHub 发布页。应用内的「检查更新」读的就是这个发布页。

## 协作约定

- **推送 `main`、打标签、发布之前必须先向用户确认。** 本地改动、编译验证可以直接做。
- 提交信息用简体中文陈述句，说明做了什么，例如「提供可复制和拖放的剪贴板截图列表」「将应用版本更新为 1.1.0」。
- 界面文案和文档使用简体中文，语气温和直接，不用感叹号。
- `dist/`、`.build/` 是构建产物，不提交。`.workbuddy/` 是工作记录，不提交，也不要删除。
- 不要改动用户已经安装的 `~/Applications/手柄截图.app`，也不要结束它的进程。需要试运行时，直接运行 `.build/release/ProControllerCapture`，结束后只关闭这一个进程。
- README 的应用图标放在 `art/ProControllerCapture.png`。修改 `AppIcon.icon` 后需要重新导出：先跑 `./build.sh`，再用 `NSWorkspace.shared.icon(forFile:)` 读取 `dist/手柄截图.app` 的图标，按 1024×1024 像素绘制成 PNG。
- 耗时较长的任务，用 bark-notify 向用户推送进度和完成通知。
