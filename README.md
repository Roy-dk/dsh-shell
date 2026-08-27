# zsh-ai

把 AI Agent 接进 zsh 的插件（**dsh 版**）：**不改变任何使用习惯**，输入命令照常执行；输入自然语言，则由 dsh（DeepSeek Harness CLI）代你操作终端。

## 架构：插件与 dsh 的分工

```
你在终端输入，回车
        │
        ▼
┌─ 插件（zsh-ai）─────────────────────────────┐
│  输入判断（命令 or 自然语言）                 │
│  自然语言 → 交给 dsh --profile cli           │
│  流式显示 AI 回复 + 右侧等待动画              │
│  记住会话 id，下次自动续接                    │
└─────────────────────────────────────────────┘
        │
        ▼
┌─ dsh（DeepSeek Harness CLI）───────────────┐
│  agent 执行循环、工具调用                    │
│  会话记忆（-s 续接，跨请求记忆）              │
│  失败自动修复、上下文管理                    │
└─────────────────────────────────────────────┘
```

- **插件负责**：回车拦截、命令/自然语言识别、流式显示、右侧 spinner、会话 id 管理
- **dsh 负责**：agent 执行、工具调用、会话记忆、错误修复

## 特性

- 🔍 **智能输入检测**：回车时自动判断是「常规命令」还是「自然语言」
  - `ls`、`git status`、`sudo apt update`、`FOO=1 cmd`、`if...fi` 等 → 原样直接执行
  - `帮我看看磁盘空间`、`部署一个 nginx` 等 → 交给 dsh
- 🤖 **dsh 执行**：AI 在**你的当前目录、你的 shell 环境**里执行命令，多轮 agent 循环
- ⚡ **流式输出**：AI 回复边生成边显示（行级），不用等全部完成
- 📝 **纯文本回复**：通过 system prompt 让 AI 输出纯文本（不用 markdown 符号、无 emoji），用段落和编号列表组织，终端显示干净
- ⏳ **右侧等待动画**：AI 处理期间右侧提示符显示旋转动画（`⠋⠙⠹… AI 处理中…`），处理完自动恢复
- 🧠 **会话记忆**：插件自动记住 dsh 会话 id（`~/.cache/zsh-ai/dsh-session`），下次输入自然语言自动续接同一会话 —— 你说"继续上次的活"它记得上次做了什么
- 🪄 **安静模式**：默认不显示横幅，只有流式回复和右侧动画（`ZAI_SHOW_PROGRESS=1` 打开横幅）
- ⌨️ **零侵入**：别名、函数、补全、高亮、历史全部不受影响；自然语言输入也会写入 zsh 历史
- ✍️ **强制前缀**：输入 `ai: 你的需求` 可强制走 AI（即使被误判为命令）

## 依赖

| 依赖 | 用途 | 安装 |
|------|------|------|
| zsh (5.x) | 插件宿主 | 一般已自带 |
| dsh（DeepSeek Harness CLI） | AI 执行 | `npm i -g @deepseek-ai/dsh`（并配置 `cli` profile） |

模型 / API Key 等由 **dsh 自身配置**管理（`dsh` 的 profile 配置），插件不直接接触 API。

## 安装

### oh-my-zsh

```sh
git clone https://github.com/<你的仓库>/zsh-ai ${ZSH_CUSTOM:-~/.oh-my-zsh/custom}/plugins/zsh-ai
```

然后在 `~/.zshrc`：

```zsh
plugins=(... zsh-ai)
```

### zinit / antigen / 手动

```zsh
zinit load <你的仓库>/zsh-ai   # 或 source /path/to/zsh-ai/zsh-ai.plugin.zsh
```

重新打开终端或 `source ~/.zshrc` 生效。

## 配置项

全部可选，在 `~/.zshrc` 中设置：

| 变量 | 默认值 | 说明 |
|------|--------|------|
| `ZAI_SHOW_PROGRESS` | `0` | `1` = 显示横幅（默认隐藏，只看流式回复） |
| `ZAI_HISTORY` | `1` | `1` = 自然语言输入写入 zsh 历史 |
| `ZAI_FORCE_PREFIX` | `ai:` | 强制走 AI 的前缀 |
| `ZAI_SESSION_FILE` | `~/.cache/zsh-ai/dsh-session` | 记住的 dsh 会话 id 文件 |
| `ZAI_DSC_PROFILE` | `cli` | `dsh --profile` 名称 |

> 纯文本回复由 dsh 的 system prompt（`dsh-cli-memory/cordis.patch.yml` 的 `persona`）控制，想调整输出风格改那里即可。

## 使用示例

```zsh
# 常规命令：和以前一模一样
$ git status
$ ls -la
$ cd ~/project && npm install

# 自然语言：回车后自动交给 dsh（流式显示 + 右侧动画）
$ 帮我看看磁盘空间还剩多少
$ 把当前目录的 py 文件按行数排序

# 强制前缀（被误判为命令时用）
$ ai: 删除三天前的临时文件

# 手动调用
$ zai 查看 docker 容器状态
```

## 会话记忆说明

- 第一次输入自然语言时，dsh 新建会话，插件把输出的会话 id 保存到 `ZAI_SESSION_FILE`；
- 之后的自然语言自动带 `-s <id>` 续接，AI 记得之前的对话内容；
- 想重置记忆：`rm ~/.cache/zsh-ai/dsh-session`（或删掉该文件）。

## 安全性说明

- 只在你明确按下回车、且输入被判定为自然语言时才会调用 dsh；
- AI 执行命令的权限由 **dsh 的 agent 配置**控制。

## 常见问题

**Q: 某些正常命令被误判成自然语言？**
命令解析优先查别名/函数/内建/可执行文件，命中即直通；误判时可加 `ai:` 前缀强制走 AI。

**Q: 与 zsh-autosuggestions / zsh-syntax-highlighting 兼容吗？**
兼容。二者不占用 `accept-line`。若与其他也覆盖 `accept-line` 的插件冲突，加载顺序在后的生效，调整插件顺序即可。

**Q: 右侧 spinner 为什么有时闪一下？**
AI 处理期间右侧显示 `⠋⠙⠹… AI 处理中…`，处理完自动恢复原 RPROMPT，属正常现象。

## 目录结构

```
zsh-ai/
├── zsh-ai.plugin.zsh   # 插件主文件（全部逻辑）
├── README.md
└── tests/
    ├── mock_server.py   # 旧版 OpenAI 接口测试（已不适用于 dsh 版）
    └── mock_server2.py  # 旧版多工具调用测试（已不适用于 dsh 版）
```
