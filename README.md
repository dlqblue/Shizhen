<p align="center">
  <img src="Docs/Images/app-icon.png" width="128" height="128" alt="拾帧应用图标">
</p>

<h1 align="center">拾帧 · Shizhen</h1>

<p align="center">把一段 Mac 录屏或视频，做成多张 Live Photo（实况照片）</p>

<p align="center">
  <strong><a href="https://github.com/dlqblue/Shizhen/releases/download/v1.2/Shizhen-1.2-macOS-arm64.zip">下载 1.2 试用版（Apple 芯片）</a></strong> ·
  <a href="#下载与安装">安装说明</a> ·
  <a href="#做第一张实况照片">快速上手</a> ·
  <a href="https://github.com/dlqblue/Shizhen/releases/tag/v1.2">版本说明</a> ·
  <a href="Docs/DEVELOPMENT.md">开发文档</a>
</p>

![拾帧编辑器中的湖畔日落示例。底部时间线用黄色标出片段和封面，右侧列出两张待导出的实况照片。](Docs/Images/workspace.png)

录一次屏，就能把喜欢的几个瞬间分别保存下来。每段可选 **1–6 秒**，单独设置封面，最后一起导入 Mac 的「照片」。也可以直接拖入一段已有视频。

## 下载与安装

适用于 **Apple 芯片 Mac 和 macOS 15 或更新版本**。暂不支持 Intel Mac。

1. 在 [Releases](https://github.com/dlqblue/Shizhen/releases/latest) 的 Assets 中下载 [`Shizhen-1.2-macOS-arm64.zip`](https://github.com/dlqblue/Shizhen/releases/download/v1.2/Shizhen-1.2-macOS-arm64.zip)。Source code 压缩包供自行编译使用。
2. 解压，把「拾帧.app」拖入「应用程序」。试用版使用本地临时签名，尚未通过 Apple 公证。若系统提示无法验证开发者，请先核对文件来源和校验值。仅在确认信任后，按 [Apple 的说明](https://support.apple.com/zh-cn/102445) 在「系统设置 → 隐私与安全性」中选择「仍要打开」。
3. 可以先用内置示例试剪。首次录屏时，按提示允许「屏幕与系统音频录制」。首次存入「照片」时，允许添加照片。

<details>
<summary>核对下载文件的 SHA-256</summary>

在终端运行 `shasum -a 256 ~/Downloads/Shizhen-1.2-macOS-arm64.zip`，将结果与下方数值或[校验文件](https://github.com/dlqblue/Shizhen/releases/download/v1.2/Shizhen-1.2-macOS-arm64.zip.sha256)对照。

```text
dccd42c51c861326932c691f035f5d941b9adcf9c1b6f3d1a44cede342fee0a2
```

</details>

## 做第一张实况照片

1. **选素材**。打开「湖畔日落」示例、导入视频，或按 **⌃⌥R** 开始选屏。按 Tab 切换显示器，点击窗口可吸附，也可以直接拖出矩形。回车开始，Esc 取消，录制中再按一次 ⌃⌥R 停止。
2. **剪片段**。拖动黄色选框的两端调整时长，拖动底部横条移动整个片段。用 ← 和 → 逐帧查看，点「将当前帧设为封面」，也可以直接拖动黄色菱形。
3. **多选几个瞬间**。把播放头移到另一处，点右侧「添加」，分别调整每一段的长度和封面。点击右上角的「导出」，选择「照片图库」或「文件夹」。

**发到 iPhone 时**，请在 Mac 的「照片」中选中实况照片，再点「共享 → 隔空投送」。导出到文件夹时，每张会得到同名的 HEIC 封面和 MOV 视频，需要成对保留。单独发送 HEIC 只会得到静态图。

## 录制与导出

| 选项 | 用法 |
| --- | --- |
| HDR 和 SDR | 自动模式会在支持 HDR 的屏幕上优先录制 HDR。可以在「录屏设置」中指定仅录 SDR，也可以在导出时把 HDR 转为 SDR。 |
| 屏幕与窗口 | 整屏和区域模式录制对应范围。窗口模式单独采集选中的应用窗口，移动窗口时画面会跟随。 |
| 声音与快捷键 | 在「录屏设置」中选择是否录制系统声音，或更换全局录屏快捷键。 |
| 原始文件 | 录屏保存在 `~/Movies/拾帧录屏/`。剪辑不会覆盖原片，可以从「录屏设置」打开该文件夹。 |

视频在本机处理。若启用了 iCloud 照片，加入「照片」的内容会按系统设置同步。反馈问题可前往 [Issues](https://github.com/dlqblue/Shizhen/issues)，请避免附上含私人信息的屏幕录制。

## 从源码构建

在 Apple 芯片 Mac 上安装 Xcode 命令行工具，使用包含 macOS 26 或更新 SDK 的工具链。在仓库目录执行以下命令。

```sh
zsh ./构建.command
bash ./smoke.sh
```

应用会生成在 `构建/拾帧.app`。测试使用仓库里的示例视频，不会录制桌面或写入照片图库。更多说明见[开发文档](Docs/DEVELOPMENT.md)。

本仓库公开源码，未另行授予开源许可。
