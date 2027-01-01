<div align="center">
  <img src="Resources/icon-512.png" width="140" alt="Grañipa 图标">

  # Grañipa

  **在 Mac 上录制会议，看看谁答应了做什么。**

  ![macOS 26+](https://img.shields.io/badge/macOS-26%2B-blue)
  ![Swift 6](https://img.shields.io/badge/Swift-6-F05423)
  ![License: MIT](https://img.shields.io/badge/License-MIT-green)
  ![PRs welcome](https://img.shields.io/badge/PRs-welcome-brightgreen)

  [English](README.md) | **简体中文** · [更新日志](CHANGELOG.md)
</div>

---

**Grañipa 2.4.0（构建号 14）** 分别录制麦克风和系统音频，无需机器人加入通话。默认使用 Apple 的语音识别功能在 Mac 上转写两条音轨。启用 AI Notes 后，还可以把对话整理成摘要、待办事项和跟进邮件草稿。

[下载最新公开版](https://github.com/Zertyn-Enterprises/granipa/releases/latest) · [从 2.1.0 升级有哪些变化](CHANGELOG.md#240-build-14) · [工作区指南](docs/Workspace.md) · [哪些数据会离开 Mac](#隐私)

**从 2.1.0 升级？** 这一版修复了停止录音时应用可能意外退出的问题。打开 **Today**，就能查看即将开始的日历会议、自己的待办事项、需要跟进的人和最近的会议。以下截图均使用虚构数据。

<p align="center">
  <img src="docs/home.png" width="900" alt="Today 页面显示自己的待办、等待他人完成的事项和最近的会议">
</p>

## 会后跟进

AI Notes 会筛选出会议结束时仍需完成的事项。打开 **Tasks**，按需切换三个标签页。

| 标签页 | 用法 |
|---|---|
| **For me（我来做）** | 查看自己的待办事项，默认把已逾期的排在前面。点太阳图标可将任务放进 Today，截止日期保持不变。 |
| **Waiting on（等别人做）** | 按人查看对方答应的事项。除了截止日期，还可以单独设置跟进日期。 |
| **To sort（待整理）** | 确认负责人、核对可能重复或已完成的任务、查看建议日期。比如会上有人说“by Friday”（周五前交），你可以确认建议的日期，也可以留空。 |

<p align="center">
  <img src="docs/tasks.png" width="900" alt="Tasks 的三个标签页和当前任务列表">
</p>

点 **Select** 可以批量分配、完成或删除任务，点 **Undo** 可撤销这次操作。已完成的任务可在 **Filter → Show completed tasks** 中查看。

在 **Notes** 中用 Markdown 写笔记、保存版本并关联会议。**Projects** 将相关会议、笔记和任务放在一起。[工作区指南](docs/Workspace.md)介绍了怎样核对项目归类建议，以及怎样查看后续会议中提到的承诺。

## 录制与回听

点侧边栏的 **Record** 开始录制，会议结束时点 **Stop**。默认在停止后开始转写。如需边开会边看文字，可在 **Settings → General** 打开 **Live transcription**，还可以打开悬浮字幕 **Live captions overlay**。

<p align="center">
  <img src="docs/transcript.png" width="900" alt="团队会议的转写，按发言人分行显示">
</p>

- **回听时听清自己的声音。** 如果麦克风录下的声音比其他人轻很多，播放时会自动调高你的音量，原始录音保持不变。
- **减少扬声器带来的误判。** 麦克风也可能录到扬声器里的声音。Grañipa 会比对两条音轨的音量变化、用词和时间，在本地备份后，从 **Me** 的转写中去掉检测到的回声。多人同时说话时，简短的回应仍有可能被误判。
- **看清每句话是谁说的。** Grañipa 在本地分离声音，发言人切换时可以拆分同一行。应用会比对本地保存的声纹，认出的人显示姓名，拿不准时保留通用标签。你也可以在转写中修改姓名。
- **调整语言和拼写。** 可在 **Settings → General** 中选择最多三种语言供自动检测。若识别的语言有误，可用 **Re-transcribe in…** 重新转写保存的录音。在 **Settings → AI → Vocabulary** 中添加人名和生僻词，有助于转写和生成笔记。
- **回到原话。** 点击带时间信息的单词即可跳到对应的录音。可导出 Markdown、SRT 或 WebVTT 字幕、混合后的 M4A 音频，也可以复制适合粘贴到 Slack 或 Notion 的摘要。
- **腾出空间。** 在 **Settings → General → Storage & startup** 中点 **Free space** 可清理录音，保留转写和笔记。

## 向会议记录提问

打开会议可查看 **Summary**、**Ask AI**、**Transcript** 和 **My notes**。按 **⌘J** 可跨会议提问，也可以指定几场会议、通过引用的时间戳回到原话，或将回答另存为笔记。

<p align="center">
  <img src="docs/ask-ai.png" width="780" alt="在示例会议库中使用 Ask AI 跨会议提问">
</p>

AI Notes 和 Ask AI 调用已在 Mac 上登录的命令行工具（`claude`、`codex`、`gemini` 或 `grok`），这两项功能无需另填 API 密钥。在 **Settings → AI** 点 **Test**，会通过所选工具发送一条简短的测试提示词。生成笔记失败时，应用会提示下一步该检查什么。

针对单场会议提问时，**Fast** 选取相关片段，**Full** 最多可包含 400,000 个字符的转写。你可以按服务支持的选项调整模型和推理强度、自定义笔记模板，或查看以往的问答。还可以把回答保存为 Markdown 文件，或将建议的行动项转为任务。

## 听写与 Mac 工具

- **听写。** 按住右侧 ⌥ 说话，松开后粘贴。也可以点按开始，再点按结束。默认用 Apple 在本地识别。**如果为听写选择 Muse，麦克风录下的听写音频会发送给 Meta。**
- **快捷键。** 查看剪贴板历史、识别屏幕文字或平铺窗口。可在 **Settings → Shortcuts** 中自定义快捷键和宏键。
- **罗技鼠标和键盘控制默认关闭。** 若通过蓝牙连接 MX Master 3S 或 MX Keys Mini，可在 **Settings → Extras → Mouse** 开启 **Control Logitech devices**。可调整按键、手势和滚轮方向，也可以为不同应用设置不同操作。连接设备需要输入监控权限，在其他应用中执行操作需要辅助功能权限。详见 [OpenLogi 许可说明](THIRD_PARTY_NOTICES.md)。

## 快捷键

| 快捷键 | 功能 |
|---|---|
| `⌘K` | 搜索标题、笔记和转写 |
| `⇧⌘N` | 在 Tasks 中创建任务 |
| `⌘N` | 在 Notes 中创建笔记 |
| `⌘F` | 搜索当前任务或笔记列表 |
| `⌘J` | 跨会议提问 |
| 按住右侧 `⌥` | 听写 |
| `⌥⇧E` | 表情与符号 |
| `⌥⇧H` | 听写历史 |
| `⌥⇧V` | 剪贴板历史面板 |
| `⌥⇧T` | 屏幕文字识别（OCR） |
| `⌃⌥ ←` `→` `↑` `↓` | 窗口贴半屏 |
| `⌃⌥ ⏎` / `⌃⌥ C` | 最大化 / 居中窗口 |
| `⌃⌥ U` `I` `J` `K` | 四分之一窗口 |
| `⌃⌥ D` `F` `G` | 三分之一窗口 |
| `⌃⌥ ⌫` | 恢复窗口原始大小 |
| `⌃⌥ A` | 平铺当前应用的窗口 |

## 安装与更新

在搭载 Apple 芯片且运行 macOS 26 或更高版本的 Mac 上，从[最新公开版](https://github.com/Zertyn-Enterprises/granipa/releases/latest)下载 ZIP，解压后将 **Grañipa.app** 拖入“应用程序”。可在菜单栏中点 **Check for Updates…** 检查更新。

要录制双方的声音，请允许访问麦克风和系统音频。授权访问日历后，Today 可以显示即将开始的会议。首次使用时可能需要下载语音识别和说话人分离模型。可在 **Settings → Permissions** 查看权限。

## 隐私

会议库、转写、笔记和保存的录音位于 `~/Library/Application Support/Granipa/`。录音、Apple 转写、本地说话人分离、项目匹配和日期检查都在 Mac 上完成。

| 功能 | 可能离开 Mac 的数据 |
|---|---|
| AI 笔记、问答与发言人姓名推断 | 所选的命令行工具可能将包括会议内容在内的文本发送给服务商。 |
| 会议实时转写选用 Muse | 系统音频发送给 Meta，会议的麦克风音轨留在 Mac 上。 |
| 听写选用 Muse | 这是单独的设置，会将听写音频发送给 Meta。使用 Muse 需要 Meta API 密钥。 |
| 可选的听写润色 | 转写后的文字发送到指定的服务端点。 |
| Webhook 与智能体 | 开启的 Webhook 将事件数据发送到指定网址。授权的智能体可在权限范围内读取或修改工作区内容。 |
| 更新 | Sparkle 通过 GitHub Releases 检查更新。 |

## 本地 REST API、MCP 和 Webhook

本地服务器和工作区访问默认关闭。[智能体指南](docs/Workspace.md#enabling-an-agent)介绍了单独的工作区令牌以及只读和读写权限。下例使用原有的会议 API 和对应的令牌。

原有会议 API 的令牌位于 Settings → Integrations → API。通过客户端环境变量 `GRANIPA_API_TOKEN` 提供令牌，并将下方的会议 ID 替换为列表中返回的 ID。智能体工作区使用独立的令牌。

```sh
MEETING_ID='replace-with-meeting-id'
granipa_local_api() {
  printf 'Authorization: Bearer %s\n' "$GRANIPA_API_TOKEN" | curl -fsS -H @- "$@"
}
granipa_local_api http://127.0.0.1:7799/v1/meetings
granipa_local_api "http://127.0.0.1:7799/v1/meetings/$MEETING_ID/transcript"
granipa_local_api http://127.0.0.1:7799/v1/folders
```

可用原始请求正文和 Webhook 密钥验证 `X-Granipa-Signature` 中的 HMAC-SHA256 签名。

## 从源码构建

使用 Xcode 26 工具链。

```sh
git clone https://github.com/Zertyn-Enterprises/granipa.git
cd granipa
swift build --disable-keychain
swift test --disable-keychain --no-parallel
python3 Tests/Shell/test_bundle_signing.py
```

维护者可以运行 `./Scripts/bundle.sh release` 生成 **build/Grañipa.app**。调试版和发布版打包都需要团队 `R4V252C833` 的 **Developer ID Application** 证书。可用 `CODESIGN_ID` 指定符合要求的证书名称或哈希值。缺少证书或签名失败时，脚本会直接停止，不会改用其他身份或临时签名。

[贡献指南](CONTRIBUTING.md) · [发布说明](docs/RELEASING.md) · [反馈问题](https://github.com/Zertyn-Enterprises/granipa/issues)

## 致谢

- [GRDB.swift](https://github.com/groue/GRDB.swift)（MIT）— 存储。
- [FluidAudio](https://github.com/FluidInference/FluidAudio)（Apache-2.0）— 说话人分离。其 CoreML 模型源自 [pyannote](https://github.com/pyannote/pyannote-audio)。
- [AudioCap](https://github.com/insidegui/AudioCap) 与 Apple 官方 Core Audio taps 示例 — 系统音频捕获的参考实现。
- [Sparkle](https://sparkle-project.org)（MIT）— macOS 软件更新。

## 许可证

[MIT](LICENSE)
