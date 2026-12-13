<div align="center">
  <img src="Resources/icon-512.png" width="140" alt="Grañipa 图标">

  # Grañipa

  **开源的 macOS 会议、任务、笔记、项目与听写应用。**

  ![macOS 26+](https://img.shields.io/badge/macOS-26%2B-blue)
  ![Swift 6](https://img.shields.io/badge/Swift-6-F05423)
  ![License: MIT](https://img.shields.io/badge/License-MIT-green)
  ![PRs welcome](https://img.shields.io/badge/PRs-welcome-brightgreen)

  [English](README.md) | **简体中文**
</div>

---

Grañipa 可以录制你的会议（无需机器人加入通话）、在设备端转写、识别每句话的发言人、用 AI 把你的粗略笔记整理成结构化笔记，并把所有内容推送到你自己的服务 — 同时还能取代你的剪贴板管理器、OCR 工具和窗口管理器。

**默认本地。** 录音、转写和听写都在你的 Mac 上进行，除非你主动开启云引擎（Muse）或通过已有的 AI CLI 发送笔记。

> 这是 Granola（每月 14 美元）、Raycast 剪贴板历史、TextSniper 和 Rectangle 的个人自建替代品 — 集成在一个原生应用里。

> **2.3.0（构建号 13）目前仅供本地测试。** 独立的任务与笔记页面、项目整理和本地智能体工具详见[工作区指南](docs/Workspace.md)。以下功能中有一部分尚未公开发布。
>
> 当前公开版本是 **[2.1.0](../../releases/tag/v2.1.0)**（已签名公证，支持 Sparkle 自动更新）。完整最新功能说明与更新记录请参阅 [English README](README.md) 与 [CHANGELOG.md](CHANGELOG.md)。发现问题？[提交 issue](../../issues)。

<p align="center">
  <img src="docs/home.png" width="760" alt="Grañipa 主页 — 按日期组织的会议">
</p>
<p align="center">
  <img src="docs/ask-ai.png" width="760" alt="Grañipa Ask AI — 时间戳引用、一键导出行动项与 Codex Ultrafast 模型控制">
</p>
<p align="center">
  <img src="docs/transcript.png" width="760" alt="Grañipa 交互式转写 — 双音轨波形播放与逐词实时高亮跳转">
</p>

## 功能

### 任务、笔记与项目

- **Tasks → Review** 分开显示已逾期的任务、待确认的日期和长期没有进展的承诺。默认在 7 天后提醒。可以选择 3、7、14 或 30 天。
- **Waiting on** 按负责人列出待跟进的事项。**My day** 可以安排今天的工作，保留原来的截止日期。
- **Notes** 支持 Markdown、版本记录、双向链接和关联会议。**Projects → Organizer → Find projects** 从历史会议和笔记中提议分组，确认后再归档。

### 🎙 会议

- **无机器人录制** — 通过 Core Audio process tap 将你的麦克风和系统音频（其他参会者）作为两条独立干净的音轨捕获。适用于 Zoom、Meet、Teams、Webex 等任何会播放声音的应用。
- **设备端转写** — 默认在录音结束后使用 Apple SpeechAnalyzer（macOS 26）处理两条音轨。也可以在设置中启用实时转写。
- **自动语言检测** — 最多可选 3 种语言。应用根据两个声道中的语音判断使用哪种语言。
- **说话人分离（Diarization）** — 在本地（CoreML）把远端参会者分为 Speaker 1/2/3，再根据对话上下文推断他们的真实姓名。
- **AI 增强笔记** — 你的粗略笔记 + 会议转写 = 结构化笔记、摘要、行动项，以及一封可直接发送的跟进邮件。还会自动为会议命名。
- **使用你已有的 AI 订阅** — 直接调用你已付费的 `claude`、`codex`、`gemini` 或 `grok` 命令行工具。**不需要 API key，没有按 token 计费。**
- **模板** — 按会议类型定制提示词（1:1、站会、销售电话……），完全可编辑。
- **Ask AI**（`⌘J`）— 可针对单场会议或多场会议提问，并从引用跳转到转写原文。
- **日历集成** — 在应用内查看即将开始的会议，一键录制，自动以日历事件命名。
- **自动检测** — 发现会议应用开始使用麦克风时提示录制；通话结束时可自动停止。
- **搜索** — 对标题、笔记和转写内容全文搜索。

### 🧰 效率工具

- **剪贴板历史**（`⌥⇧V`）— Raycast 风格的浮动面板：搜索、类型筛选、图片预览、来源应用、自动粘贴到当前应用。尊重密码管理器的保密标记。100% 本地。
- **屏幕文字识别 / OCR**（`⌥⇧T`）— 框选任意屏幕区域，文字直接进入剪贴板（Vision 框架，识别语言跟随你的语言设置）。
- **窗口管理**（`⌃⌥` + 方向键/字母）— 与 Rectangle 兼容的快捷键：左右/上下半屏、四分之一、三分之一、最大化、居中、还原。

### 🔌 集成

- **MCP 与 REST 工作区** — 默认关闭，使用独立的智能体令牌，可选择只读或读写模式。读写模式提供 24 项操作。详见[工作区指南](docs/Workspace.md)。

- **本地 REST API** — `127.0.0.1:7799`，Bearer token 认证：会议、转写、笔记、文件夹、触发 AI 增强。
- **Webhooks** — 在 `meeting.started`、`meeting.completed`（含完整转写）、`notes.enhanced` 时发送带 HMAC-SHA256 签名的 POST 请求，失败自动重试。

## 快捷键

| 快捷键 | 功能 |
|---|---|
| `⌥⇧V` | 剪贴板历史面板 |
| `⌥⇧T` | 屏幕文字识别（OCR） |
| `⌃⌥ ←` `→` `↑` `↓` | 窗口贴半屏 |
| `⌃⌥ ⏎` / `⌃⌥ C` | 最大化 / 居中窗口 |
| `⌃⌥ U` `I` `J` `K` | 四分之一窗口 |
| `⌃⌥ D` `F` `G` | 三分之一窗口 |
| `⌃⌥ ⌫` | 恢复窗口原始大小 |

## 系统要求

- **macOS 26+**（Apple Silicon）。
- Xcode 26 工具链（从源码构建时需要）。
- 至少安装并登录一个 AI 命令行工具：[Claude Code](https://docs.anthropic.com/claude-code)、OpenAI Codex、Gemini CLI 或 Grok — 仅笔记增强需要；录制和转写无需任何 AI 工具。

## 安装

### 下载（推荐）

从 [Releases](../../releases) 下载最新的公证版本，解压后把 **Grañipa.app** 拖入 `/Applications`。已签名并经过 Apple 公证 — 没有任何 Gatekeeper 警告。

### 从源码构建

```sh
git clone https://github.com/Zertyn-Enterprises/granipa.git
cd granipa
swift build
swift test --no-parallel
```

维护者打包时需要团队 `R4V252C833` 的 Developer ID Application 证书。缺少证书时脚本会停止。参见[发布说明](docs/RELEASING.md)。

```sh
./Scripts/bundle.sh release
open "build/Grañipa.app"
```

### 首次运行权限

| 权限提示 | 用途 | 时机 |
|---|---|---|
| 麦克风 | 你这一侧的声音 | 首次录制 |
| 系统音频录制 | 其他参会者的声音 | 首次录制 |
| 日历 | 侧边栏显示即将开始的会议 | 启动时 |
| 通知 | "检测到会议 — 录制吗？" | 启动时 |
| 屏幕录制 | OCR 截取（`⌥⇧T`） | 首次使用 OCR |
| 辅助功能 | 自动粘贴 + 窗口管理 | 首次使用 |

每种语言首次录制时，macOS 会下载一次语音模型。首次使用说话人分离功能时会下载模型，之后在本地运行。

## REST API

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


## 隐私

- 录音、转写和笔记存放在 `~/Library/Application Support/Granipa/`。智能体令牌单独保存在钥匙串中。
- 项目整理和任务检查在本地完成。授权的智能体可以按设置的权限读取或修改工作区内容。
- AI 笔记、问答及发言人命名可能通过所选命令行工具将文本发送给服务商。已启用的 Webhook 会将事件数据发送到指定地址。
- 会议中启用 Muse 会发送系统音频。听写中启用 Muse 会发送听写音频。可选的听写润色会发送文本。Sparkle 可以检查更新。

## 开发

```sh
swift build         # 编译
swift test --no-parallel
python3 Tests/Shell/test_bundle_signing.py
./Scripts/bundle.sh # 调试版 .app
```

贡献者（以及 AI agent）的架构说明见 [CLAUDE.md](CLAUDE.md)。欢迎 PR — 见 [CONTRIBUTING.md](CONTRIBUTING.md)。

## 路线图

- **⌥Space 命令面板** — 会议、剪贴板、片段和操作集于一个启动器。
- 自定义快捷键 · 浅色模式 · 任意语言的音频语言识别。
- **Windows 支持** — [在这里投票和讨论](../../issues/11)。

## 常见问题

**转写一直是空的，或者只有我自己的声音被转写。**
请授予 *系统音频录制* 权限（系统设置 → 隐私与安全性 → 屏幕与系统音频录制），然后停止并**重新开始**一次录制。系统音频只在会议应用实际播放声音时才会流动。如果你用临时签名（ad-hoc）从源码构建，macOS 每次重新构建都会忘记权限 — 请使用真实证书。

**会议结束后提示 "Enhancement failed"。**
所选的 AI 命令行工具未安装或未登录。在终端里运行一次（例如 `claude`）并完成登录，然后确认 设置 → AI 中显示已检测到。

**如何连接我的 Claude / ChatGPT / Gemini / Grok 账户？需要 API key 吗？**
完全不需要 API key。Grañipa 调用各提供商的官方命令行工具，用你已付费的订阅进行认证：安装它（例如 `npm install -g @anthropic-ai/claude-code`），在终端运行一次，浏览器会自动打开完成登录。这次性登录之后一切都是自动的 — 凭证由 CLI 自己保存，Grañipa 永远不会接触到。设置 → AI 中有每个提供商的安装命令和 **Test** 按钮。

**窗口管理或剪贴板快捷键不起作用。**
其他应用占用了这些快捷键 — 退出 Rectangle（相同的 ⌃⌥ 方案）或检查 Raycast 的自定义快捷键，然后重启 Grañipa。自动粘贴和窗口管理还需要辅助功能权限。

**如何更新应用？**
从 release 安装的：应用会检查 GitHub Releases 并提供“安装并重启”（菜单栏 → Check for Updates…）。从源码构建的：`git pull && ./Scripts/bundle.sh release`。你的会议数据存放在应用之外，更新永远不会影响它们。

**我的数据在哪里？如何删除？**
所有数据都在 `~/Library/Application Support/Granipa/`。删除该文件夹即可全部清除。

## 致谢

- [GRDB.swift](https://github.com/groue/GRDB.swift)（MIT）— 存储。
- [FluidAudio](https://github.com/FluidInference/FluidAudio)（Apache-2.0）— 说话人分离。其 CoreML 模型源自 [pyannote](https://github.com/pyannote/pyannote-audio)，采用 CC-BY-4.0 许可。
- [AudioCap](https://github.com/insidegui/AudioCap) 与 Apple 官方 Core Audio taps 示例 — 系统音频捕获的参考实现。
- [Granola](https://granola.ai)、[Raycast](https://raycast.com) 与 [Rectangle](https://rectangleapp.com) — 灵感来源。想要精致且有支持的产品就付费支持它们；想要本地且完全属于自己的就用这个。

Granola、Raycast、Rectangle、TextSniper 及文中提到的其他产品名称均为其各自所有者的商标。Grañipa 是独立项目，与上述任何公司均无关联，也未获得其认可。

## 许可证

[MIT](LICENSE)
