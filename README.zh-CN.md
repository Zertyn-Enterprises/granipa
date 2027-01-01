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

**Grañipa 2.4.0（构建号 14）** 分别录制麦克风和系统音频，无需机器人加入通话。默认使用 Apple 的语音识别功能在 Mac 上转写两条音轨。启用 AI Notes 后，还可以把对话整理成摘要、待办事项和跟进邮件草稿，并为未命名的会议添加标题。

[下载最新公开版](https://github.com/Zertyn-Enterprises/granipa/releases/latest) · [从 2.1.0 升级有哪些变化](CHANGELOG.md#240-build-14) · [工作区指南](docs/Workspace.md) · [哪些数据会离开 Mac](#隐私) · [常见问题](#常见问题)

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

在 **Notes** 中用 Markdown 写笔记、保存版本，关联会议或其他笔记。在项目中点 **Activity → New review note**，按负责人汇总待办事项，同时列出决策和近期会议链接。[自动归档](docs/Workspace.md#meeting-organizer)可将匹配明确的会议归入项目。点 **Find projects** 可以审核过去的会议和笔记的分组建议。标记任务完成前，还可以[查看后续会议中提到的承诺](docs/Workspace.md#commitment-review)。

## 录制与回听

**可以录制哪些通话？** Grañipa 录制 Mac 播放的声音，适用于 Zoom、Google Meet、Microsoft Teams、Webex 和 Slack Huddles 等。**Settings → General → Meeting detection** 中的 **Detect calls automatically** 默认开启。当 Zoom、Teams、Webex 或支持的浏览器（Chrome、Safari、Firefox、Brave、Arc 或 Edge）开始使用麦克风时，应用会提示你录制。使用 Slack 桌面版时，请手动开始录制。**When call ends** 可选 **Ask to stop**（询问是否停止）、**Stop automatically**（自动停止）或 **Do nothing**（不处理）。

日历中有会议链接的日程可在 **Today** 点 **Join and record** 加入并录制。应用会用日程标题命名会议。对于例会，还可以查看上次的摘要和待办事项。

点侧边栏的 **Record** 开始录制，会议结束时点 **Stop**。麦克风和通过 Core Audio 捕获的系统声音各存为一份 AAC 文件。麦克风目标码率为 64 kbps（单声道），系统声音为 128 kbps（最多双声道）。更高的采样率和多余的声道会自动转换。默认在停止后开始转写。如需边开会边看文字，可在 **Settings → General** 打开 **Live transcription**，还可以打开悬浮字幕 **Live captions overlay**。

<p align="center">
  <img src="docs/transcript.png" width="900" alt="团队会议的转写，按发言人分行显示">
</p>

- **回听时听清自己的声音。** 如果麦克风录下的声音比其他人轻很多，播放时会自动调高你的音量，原始录音保持不变。
- **减少扬声器带来的误判。** 麦克风也可能录到扬声器里的声音。Grañipa 会比对两条音轨的音量变化、用词和时间，在本地备份后，从 **Me** 的转写中去掉检测到的回声。多人同时说话时，简短的回应仍有可能被误判。
- **看清每句话是谁说的。** Grañipa 在本地分离声音，发言人切换时可以拆分同一行。应用会比对本地保存的声纹，认出的人显示姓名，拿不准时保留通用标签。也可以在转写中修改姓名，在 **Settings → AI → Speakers** 的 **Remembered voices** 中管理已记住的声音。**Infer speaker names** 可根据对话内容推断姓名。
- **调整语言和拼写。** 可在 **Settings → General** 中选择最多三种语言供自动检测。若识别的语言有误，可用 **Re-transcribe in…** 重新转写保存的录音。在 **Settings → AI → Vocabulary** 中添加人名和生僻词，有助于转写和生成笔记。
- **回到原话。** 用 ⌘K 查找转写原文。点击带时间信息的单词即可跳到对应的录音，播放时会高亮当前词。点击波形旁的倍速可选 1×、1.5× 或 2×。两条音轨都在时，还可选 **Both**（混合）、**Mic**（麦克风）或 **System**（系统声音）。
- **分享会议内容。** 可导出 Markdown 笔记、SRT 或 WebVTT 字幕、混合后的 M4A 音频，也可以复制适合粘贴到 Slack 或 Notion 的摘要。
- **腾出空间。** 在 **Settings → General → Storage & startup** 中点 **Free space** 可清理超过 30 天、90 天或全部录音，保留转写、任务和笔记。用 **Keep audio files** 可设置保留 7、30、90 天或永久保留。

## 向会议记录提问

打开会议可查看 **Summary**、**Ask AI**、**Transcript** 和 **My notes**。按 **⌘J** 可跨会议提问，也可以指定几场会议、通过引用的时间戳回到原话，或将回答另存为笔记。

<p align="center">
  <img src="docs/ask-ai.png" width="900" alt="Ask AI 回答团队会议中的问题，附可点击的时间戳">
</p>

- **单场会议。** **Fast** 最多读取 20,000 个转写字符，较长的会议会选取相关片段。**Full** 最多可读 400,000 个转写字符，并参考摘要、笔记、任务和之前的提问。
- **多场会议。** 按 ⌘J 后，Fast 最多自动选择 8 场会议，Full 最多 20 场。点 **Choose meetings** 可自行指定会议。点 `[#1 12:34]` 这样的引用可跳转到录音对应的位置。
- **保存回答。** 可以边生成边阅读回答，在 **History → Filter history** 中查找过去的问答。单场会议用 **Add to Notes** 添加到笔记，跨会议问答用 **Save as Note** 另存为笔记。还可以保存 Markdown 文件，把建议的待办事项转成任务。
- **自定义。** 在 **Settings → AI → Templates** 编辑 **1:1**、**Standup**、**Sales call** 等内置模板，也可以点 **New template** 新建。在 **Providers** 打开 **Choose model and speed**，根据服务支持的选项调整模型、推理强度、速度和转写范围。Codex 的 `gpt-6.2-sol` 等兼容模型支持 **Ultrafast**。

## 听写与 Mac 工具

- **听写。** 按住右侧 ⌥ 说话，松开后粘贴。也可以点按开始，再点按结束，按 Esc 取消。历史记录显示词数和估计节省的打字时间。**Settings → Dictation → Instant rewrite** 可把文字发给 SpaceXAI 或自定义的 OpenAI 兼容服务进行润色。默认用 Apple 在本地识别。**如果为听写选择 Muse，麦克风录下的听写音频会发送给 Meta。**
- **剪贴板与文字识别。** 可以搜索本地剪贴板历史、按类型筛选、预览图片、查看来源应用并粘贴。标为机密或临时的内容会被跳过。框选屏幕上的文字即可用 Apple Vision 识别并复制。
- **窗口与快捷键。** 窗口贴边或平铺时会为台前调度的侧栏留出空间。在 **Settings → Shortcuts** 中可选右 Shift 或 Caps Lock 等作为宏键。用作宏键时，Caps Lock 不再切换大小写。
- **罗技鼠标和键盘控制默认关闭。** 若通过蓝牙连接 MX Master 3S 或 MX Keys Mini，可在 **Settings → Extras → Mouse** 开启 **Control Logitech devices**。请先退出 Logi Options+ 或 OpenLogi。可调整按键、手势、环形菜单、指针速度和滚轮方向，也可以为不同应用设置不同操作。连接设备需要输入监控权限，在其他应用中执行操作需要辅助功能权限。详见 [OpenLogi 许可说明](THIRD_PARTY_NOTICES.md)。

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

在搭载 Apple 芯片且运行 macOS 26 或更高版本的 Mac 上，从[最新公开版](https://github.com/Zertyn-Enterprises/granipa/releases/latest)下载 ZIP，解压后将 **Grañipa.app** 拖入“应用程序”。下载的应用已使用 Developer ID 签名并经过 Apple 公证。可在菜单栏中点 **Check for Updates…** 检查更新。

录音、Apple 转写、本地说话人分离、听写和 Mac 实用工具均**无需安装 AI 命令行工具**。首次使用时可能需要下载 Apple 语音识别模型和 FluidAudio 说话人分离模型。

### 可选配置：AI Notes 和 Ask AI

任选**一个**工具安装并在终端登录。在 **Settings → AI → Providers**，未安装的 npm 工具可点 **Copy install command** 复制安装命令。Grok CLI 需要单独安装。若未识别新安装的工具，点 **Rescan** 重新扫描。选好服务后，点 **Test** 会通过这个工具发送一条简短的测试提示词。

| 工具 | npm 安装命令（如适用） | 登录命令 |
|---|---|---|
| [Claude Code](https://docs.anthropic.com/claude-code) | `npm install -g @anthropic-ai/claude-code` | `claude` |
| OpenAI Codex（ChatGPT） | `npm install -g @openai/codex` | `codex` |
| Gemini CLI | `npm install -g @google/gemini-cli` | `gemini` |
| Grok CLI | 单独安装 | `grok login` |

### 权限

首次设置时可按需授权，也可以稍后在 **Settings → Permissions** 中操作。启动时可能会请求日历和通知权限。罗技设备另有设置，位于 **Settings → Extras → Mouse**。

| macOS 权限 | 用途 |
|---|---|
| Microphone（麦克风） | 录制自己在会议中的发言和听写语音。 |
| System Audio Recording（系统音频录制） | 录制其他参会者和 Mac 播放的其他声音。 |
| Calendars（日历） | 显示日程、为录音命名、查看例会的会前简报。 |
| Notifications（通知） | 检测到通话时发出通知、提醒停止录制、显示转写状态。 |
| Screen Recording（屏幕录制） | 截取框选区域以识别文字。 |
| Accessibility（辅助功能） | 使用右 ⌥ 或右 ⌘ 听写、自动粘贴、宏键、窗口管理以及罗技设备在其他应用中的操作。 |
| Input Monitoring（输入监控） | 与可选的罗技鼠标和键盘通信。 |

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

本地服务器和工作区访问默认关闭。[智能体指南](docs/Workspace.md#enabling-an-agent)介绍了单独的工作区令牌以及只读和读写权限。智能体令牌保存在钥匙串中。原有的会议 API 支持用 `?folder=ID` 按文件夹筛选会议、用 `GET /v1/meetings/ID/notes` 读取笔记，或用 `POST /v1/meetings/ID/enhance` 请求生成 AI 笔记。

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

### 带签名的 Webhook

在 **Settings → Integrations → Webhooks** 点 **Add webhook**，填写网址，选择要发送的事件并点 **Save**。Grañipa 在本地将 JSON 格式的 `POST` 请求排队。发送失败会逐渐延长重试间隔，含首次在内最多尝试五次。

| 事件 | 接收方收到的内容 |
|---|---|
| `meeting.started` | 开始录制时的会议基本信息。 |
| `meeting.completed` | 会议详情和转写全文。请确认接收方可以查看会议内容。 |
| `notes.enhanced` | 含新生成笔记的会议详情。 |

用 `X-Granipa-Delivery` 识别重试，用 `X-Granipa-Event` 判断事件类型。可用原始请求正文和 Webhook 密钥验证 `X-Granipa-Signature` 中的 HMAC-SHA256 签名。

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

## 路线图

正在考虑的功能包括 ⌥Space 全局命令面板、浅色和跟随系统的外观，以及同时检测三种以上语言。需要 Windows 版？[在 #11 投票或参与讨论](https://github.com/Zertyn-Enterprises/granipa/issues/11)。

## 常见问题

**转写为空，或只能看到自己的发言怎么办？**

在 **Settings → Permissions** 检查 **Microphone** 和 **System Audio Recording**，按提示点 **Check** 或 **Open Settings**。如果缺少对方的声音，在系统设置的“隐私与安全性”中检查“屏幕与系统录音”权限，然后在通话有声音时重新开始录制。如果更换签名证书后权限卡住，可运行 `tccutil reset AudioCapture com.zertyn.granipa` 重置音频捕获权限，再录制一次重新授权。如果已有录音，请查看 **Languages on this Mac**，语言有误时用 **Re-transcribe in…** 重新转写。

**连接 Claude、ChatGPT、Gemini 或 Grok 需要 API 密钥吗？**

生成笔记和提问用的是[已登录的命令行工具](#可选配置ai-notes-和-ask-ai)，这两项功能都无需在 Grañipa 中填写密钥。**Installed** 表示已找到程序。点 **Test** 可以确认能否收到回答。

**AI 笔记生成失败或耗时过长怎么办？**

按会议中的提示操作，检查所选工具的登录状态并点 **Test**。可以取消耗时过长的请求，在 **Choose model and speed** 中更换模型，再到 **Summary** 点 **Write notes** 或 **Write again**。

**快捷键、粘贴或窗口操作无效怎么办？**

检查辅助功能权限，查看其他应用是否占用相同的快捷键。可在 **Settings → Shortcuts** 中更换按键组合。听写按键需在 **Settings → Dictation → Activation** 中更改。

**如何更新？**

Sparkle 会自动通过 GitHub Releases 检查更新。也可以在菜单栏中点 **Check for Updates…**。从源码构建的用户需要在更新代码后重新构建。

**数据在哪里，怎样删除？**

[会议库](#隐私)保存在应用之外。**Delete meeting** 会删除会议及其任务。若要保留文字、只删录音，请用 **Free space**。剪贴板历史可在 **Settings → Extras → Clipboard & OCR** 点 **Clear history…** 清空。

## 致谢

- [GRDB.swift](https://github.com/groue/GRDB.swift)（MIT）— 存储。
- [FluidAudio](https://github.com/FluidInference/FluidAudio)（Apache-2.0）— 说话人分离。其 CoreML 模型源自 [pyannote](https://github.com/pyannote/pyannote-audio)，采用 [CC-BY-4.0](https://creativecommons.org/licenses/by/4.0/) 许可。
- [AudioCap](https://github.com/insidegui/AudioCap) 与 Apple 官方 Core Audio taps 示例 — 系统音频捕获的参考实现。
- [Sparkle](https://sparkle-project.org)（MIT）— macOS 软件更新。

文中提到的产品名称和商标归各自所有者所有。Grañipa 是独立的开源项目。

## 许可证

[MIT](LICENSE)
