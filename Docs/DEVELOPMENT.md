# 拾帧开发说明

## 构建

使用 Apple 芯片 Mac。编译目标为 `arm64-apple-macos15.0`，运行时最低 macOS 15。源码在 macOS 26 及以上使用 ScreenCaptureKit 的 HDR10 录制预设，编译时需要包含这一 API 的 SDK。

```sh
xcrun swiftc --version
xcrun --sdk macosx --show-sdk-version
zsh ./构建.command
```

脚本用 Swift 5 语言模式编译，包含图标和「湖畔日落」示例，使用临时签名并校验。默认产物是 `构建/拾帧.app`。为避免覆盖已有版本，目标已存在时脚本会退出。可在命令后指定另一个绝对路径，例如 `zsh ./构建.command "$HOME/Developer/Shizhen-build/拾帧.app"`。构建不需要下载第三方依赖。

临时签名用于本地运行。重新构建的应用可能需要重新授予录屏权限。签名校验不等于通过 Apple 公证。

## 代码入口

| 文件 | 职责 |
| --- | --- |
| `Sources/Application.swift`、`Studio.swift` | 窗口、菜单、播放与录制状态、草稿和批量导出 |
| `Sources/CapturePicker.swift`、`CaptureTarget.swift` | 多屏面板、窗口命中、矩形移动与缩放、逻辑坐标和像素换算 |
| `Sources/Capture.swift`、`Shortcut.swift` | ScreenCaptureKit 采集、音视频写入和 Carbon 全局热键 |
| `Sources/Media.swift` | 30 fps 时间基准、片段边界、动态范围与屏幕白点处理 |
| `Sources/Editor.swift`、`Timeline.swift`、`Dialogs.swift` | 编辑器、时间线、录制和导出选项 |
| `Sources/LiveExport.swift` | HEIC 和 MOV 生成、实况元数据、PhotoKit 写入 |

片段区间采用左闭右开形式，封面必须在片段内。MOV 的封面时刻为素材封面帧减去片段起始帧。每对资源共用独立的内容标识，分别写入 HEIC 的 MakerApple 字段 `17` 和 QuickTime 的 content identifier。MOV 另有 `com.apple.quicktime.still-image-time` 定时元数据轨。

## 验证

执行 `bash ./smoke.sh`。脚本在临时目录编译测试，检查 Retina 坐标换算、选区八向缩放和移动、屏幕偏移。然后从示例中导出 1 秒和 6 秒两段，以片段首帧和末帧为封面，核对时长、配对标识和封面时间，最后通过 `PHLivePhoto.request` 读取两组本地资源。退出时清理临时文件。

发版前另行测试下列交互。

- 在整屏、窗口、区域之间切换，检查多显示器边界和 Esc 取消。选中窗口后关闭该窗口，确认不会回退到整屏录制。
- 在支持 HDR 的显示器上分别录制 HDR 和 SDR，检查转换为 SDR 后的亮度。确认关闭系统声音时导出无音轨。
- 把多个片段加入「照片」，检查动态播放和封面，再从「照片」隔空投送到 iPhone。

## 资源与发布

`Resources/Shizhen.icns` 是应用图标，`Resources/Sunset.mp4` 是程序生成的示例视频。首页截图使用该示例。应用 ZIP 和对应的 SHA-256 校验文件通过 GitHub Releases 发布，源码包由 GitHub 从对应版本标签生成。
