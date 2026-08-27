#====================================================================#
#  zsh-ai.plugin.zsh
#
#  把 AI Agent 接进 zsh 的插件（dsh 版）：
#    • 常规命令        → 直接执行，不改变使用习惯
#    • 自然语言        → 交给 dsh（DeepSeek Harness CLI）处理
#
#  职责分工：
#    • 插件负责：输入判断、回车拦截、流式显示、右侧等待动画、会话 id 管理
#    • dsh 负责   ：agent 执行循环、工具调用、会话记忆（-s 续接）
#
#  依赖：dsh（DeepSeek Harness CLI）、zsh 5.x
#  用法：直接输入自然语言回车，或 ai: 前缀，或 zai 命令
#====================================================================#

if [[ -n "${ZAI_LOADED:-}" ]]; then
  return 0
fi
typeset -g ZAI_LOADED=1

0="${(%):-%N}"
typeset -g ZAI_HOME="${0:A:h}"

#-------------------------- 配置（可在 ~/.zshrc 覆盖） -------------------------#
: ${ZAI_SHOW_PROGRESS:=0}                         # 1 = 显示横幅（默认隐藏）
: ${ZAI_HISTORY:=1}                               # 1 = 自然语言输入写入 zsh 历史
: ${ZAI_FORCE_PREFIX:=ai:}                        # 强制走 AI 的前缀，如 "ai: 打开浏览器"
: ${ZAI_SESSION_FILE:=${XDG_CACHE_HOME:-$HOME/.cache}/zsh-ai/dsh-session}  # 记住的 dsh 会话 id 文件
: ${ZAI_DSC_PROFILE:=cli}                         # dsh --profile 名称（默认 cli）

#-------------------------- 依赖检查 -------------------------#
if (( ! $+commands[dsh] )); then
  print -P "%F{red}[zsh-ai]%f 错误：需要 dsh（DeepSeek Harness CLI）。请先安装 dsh。"
  return 1
fi

#-------------------------- 输入检测 -------------------------#
# 判断一行输入是"常规命令"还是"自然语言"
# 返回 0 = 常规命令（直接执行）；1 = 自然语言（交给 AI）
_zai_is_command_line() {
  local line="$1" first wt

  line="${line#"${line%%[![:space:]]*}"}"          # 去行首空白
  [[ -z "$line" ]] && return 0                      # 空行
  [[ "$line" == \#* ]] && return 0                  # 注释
  [[ "$line" == *$'\n'* ]] && return 0              # 多行/续行 → 脚本

  # 去掉行首的变量赋值，如 "FOO=1 BAR=2 cmd ..."
  while [[ "$line" =~ '^[A-Za-z_][A-Za-z0-9_]*=' ]]; do
    line="${line#*[[:space:]]}"
    line="${line#"${line%%[![:space:]]*}"}"
  done
  [[ -z "$line" ]] && return 0                      # 纯赋值语句

  first="${line%%[[:space:]]*}"

  # 保留字 / 复合结构开头 → 按命令处理
  case "$first" in
    if|then|else|elif|fi|for|while|until|do|done|case|esac|select|repeat|time|noglob|nocorrect|coproc|\{|\}|\(|\)|\[\[|\[|\]|\!)
      return 0 ;;
  esac

  # 带路径的写法
  if [[ "$first" == */* ]]; then
    [[ -x "$first" ]] && return 0
    return 1
  fi

  # 别名 / 函数 / 内建 / 外部命令 / 保留字
  wt=$(whence -w "$first" 2>/dev/null)
  case "$wt" in
    *": alias"|*": global alias"|*": function"|*": builtin"|*": reserved"|*": command"|*": hashed")
      return 0 ;;
  esac

  return 1   # 都不是 → 自然语言
}

#-------------------------- 显示过滤 -------------------------#
# 剔除 emoji 与装饰性非文字符号（如 😄 🧠 ─ ★ ※ 等），只保留文字。
# 显示层兜底：即使旧会话的 AI 仍输出这些符号，终端也不会显示。
_zai_strip_symbols() {
  print -r -- "$1" | python3 -c '
import sys, re
text = sys.stdin.read().rstrip("\n")
# emoji/表情/符号区域 + 常见装饰符号
text = re.sub(
    r"[\U0001F000-\U0001FAFF\U0001F900-\U0001F9FF\U00002600-\U000027BF"
    r"\U00002190-\U000021FF\U00002B00-\U00002BFF\U0000FE0F\U0000200D"
    r"\U000000A9\U000000AE\u2500-\u257F\u25A0-\u25FF\u2580-\u259F"
    r"\u2600-\u26FF\u2700-\u27BF\u2190-\u21FF\u2B00-\u2BFF\u2460-\u24FF"
    r"\u2030-\u203B\u2014\u2022\u00B7]+",
    "", text)
# 清理残留的孤立修饰符/多余空格
text = re.sub(r" +", " ", text)
print(text, end="")
'
}

#-------------------------- Ctrl+C 取消处理 -------------------------#
# 在 _zai_nl_flow 运行期间按 Ctrl+C：停止当次的 dsh（杀其进程及子进程）、
# 清理临时文件、恢复 RPROMPT。不会影响其他 dsh 或 zsh 本身。
_zai_cancel() {
  ZAI_CTX_INTERRUPTED=1
  # 只终止当次 dsh：先杀子进程，再杀主进程
  if [[ -n "$ZAI_CTX_PID" ]]; then
    pkill -P "$ZAI_CTX_PID" 2>/dev/null
    kill "$ZAI_CTX_PID" 2>/dev/null
  fi
  rm -rf "$ZAI_CTX_TMP" 2>/dev/null
  RPROMPT="$ZAI_CTX_RPROMPT"
  zle reset-prompt 2>/dev/null
}

#-------------------------- 会话文件（按目录独立） -------------------------#
# 相同目录使用同一个会话，不同目录各自独立。
# sid 文件按当前目录存放：~/.cache/zsh-ai/sessions/<目录>.sid
_zai_session_file() {
  local dkey="${PWD//\//-}"   # 路径编码：/Users/roy/proj → -Users-roy-proj
  if (( ${#dkey} > 100 )); then
    # 超长路径用 hash 缩短
    dkey="$(print -r -- "$PWD" | python3 -c 'import sys,hashlib;print(hashlib.sha1(sys.stdin.read().encode()).hexdigest()[:24])' 2>/dev/null)"
    [[ -n "$dkey" ]] && dkey="-${dkey}"
  fi
  print -r -- "${ZAI_SESSION_FILE:h}/sessions/${dkey}.sid"
}

#-------------------------- 自然语言主流程（交给 dsh，流式显示） -------------------------#
_zai_nl_flow() {
  local user_input="$1" sid="" err tmp sfile
  local -a args
  local -a spin=(⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏)
  local spin_i=0 streamed=0 off=0 saved_rprompt="$RPROMPT"
  local content new pid sid_out sdir pline line

  # 横幅（默认隐藏，ZAI_SHOW_PROGRESS=1 打开）
  if (( ZAI_SHOW_PROGRESS )); then
    print -P ""
    print -P "%F{blue}──────────────────────────────────────────%f"
    print -r -- "  -------dshc------"
    print -r -- "  输入:"
    print -r -- "    $user_input"
    print -P "%F{blue}──────────────────────────────────────────%f"
  fi

  # 读取当前目录对应的会话 id（有则续接；不同目录各用各的会话）
  sfile=$(_zai_session_file)
  if [[ -f "$sfile" ]]; then
    sid=$(<"$sfile")
  fi

  # 构建 dsh 命令
  args=(--profile "$ZAI_DSC_PROFILE")
  if [[ -n "$sid" ]]; then
    args+=(-s "$sid")
  fi
  args+=("$user_input")

  if (( ZAI_SHOW_PROGRESS )); then
    print -P "  %F{cyan}⏳ AI 处理中…%f"
  fi

  tmp="${TMPDIR:-/tmp}/zai.$$.$RANDOM"
  mkdir -p "$tmp" 2>/dev/null
  # &! = 后台执行并立即 disown（不产生 "[n] done" job 通知）
  command dsh "${args[@]}" >"$tmp/out" 2>"$tmp/err" &!
  pid=$!

  # Ctrl+C 取消：杀后台 dsh、恢复 RPROMPT、清理临时文件
  ZAI_CTX_INTERRUPTED=0
  ZAI_CTX_PID="$pid"
  ZAI_CTX_TMP="$tmp"
  ZAI_CTX_RPROMPT="$saved_rprompt"
  trap '_zai_cancel' INT

  # ---- 流式显示（行级缓冲）：边生成边显示；过滤 dsh 的会话提示行（[新会话 id]…/下次续接：…）----
  pline=""
  while kill -0 "$pid" 2>/dev/null && (( ! ZAI_CTX_INTERRUPTED )); do
    if [[ -f "$tmp/out" ]]; then
      content=$(<"$tmp/out")
      new="${content:$off}"
      if [[ -n "$new" ]]; then
        pline+="$new"
        off=$((off + ${#new}))
        # 处理已完整到达的行
        while [[ "$pline" == *$'\n'* ]]; do
          line="${pline%%$'\n'*}"
          pline="${pline#*$'\n'}"
          # 过滤 dsh 的会话提示行
          [[ "$line" == '[新会话 id]'* || "$line" == '下次续接：'* ]] && continue
          if (( streamed == 0 )); then
            # 首个内容行：清掉 spinner、恢复 RPROMPT，再换行开始输出
            RPROMPT="$saved_rprompt"
            [[ -o interactive ]] && zle reset-prompt 2>/dev/null
            print ""
            print -r -- "-------dshc------"
          fi
          print -r -- "$(_zai_strip_symbols "$line")"
          streamed=1
        done
      fi
    fi
    if (( ! streamed )); then
      # 等待期：spinner 动画（此时无文本输出，reset-prompt 安全）
      if [[ -o interactive ]]; then
        spin_i=$((spin_i % ${#spin} + 1))
        RPROMPT="%F{cyan}${spin[$spin_i]} AI 处理中…%f"
        zle reset-prompt 2>/dev/null
      fi
    fi
    sleep 0.15
  done
  trap - INT 2>/dev/null   # 恢复正常 Ctrl+C 行为

  # 用户 Ctrl+C 取消：当次 dsh 已在 _zai_cancel 中被终止
  if (( ZAI_CTX_INTERRUPTED )); then
    RPROMPT="$saved_rprompt"
    [[ -o interactive ]] && zle reset-prompt 2>/dev/null
    print -P "%F{yellow}已取消。%f"
    return 1
  fi

  # 处理剩余未完整行（dsh 已退出）
  if [[ -n "$pline" ]]; then
    if [[ "$pline" != '[新会话 id]'* && "$pline" != '下次续接：'* ]]; then
      if (( streamed == 0 )); then
        RPROMPT="$saved_rprompt"
        [[ -o interactive ]] && zle reset-prompt 2>/dev/null
        print ""
        print -r -- "-------dshc------"
      fi
      print -r -- "$(_zai_strip_symbols "$pline")"
      streamed=1
    fi
  fi
  (( streamed )) && print ""

  # 恢复右侧提示符
  RPROMPT="$saved_rprompt"
  [[ -o interactive ]] && zle reset-prompt 2>/dev/null

  # 错误处理：dsh 的错误统一写 stderr（&! 后拿不到退出码，用 stderr 判断）
  err=$(<"$tmp/err")
  if [[ -n "$err" ]]; then
    print -P "%F{red}✗ 执行失败%f"
    print -r -- "$err" | head -5
    rm -rf "$tmp" 2>/dev/null
    return 1
  fi

  # 新建会话时，输出尾部有 "[新会话 id] session-xxx"，保存到当前目录对应的会话文件
  if [[ -f "$tmp/out" ]]; then
    sid_out=$(grep -oE 'session-[0-9a-f-]{36}' "$tmp/out" 2>/dev/null | head -1)
    if [[ -n "$sid_out" ]]; then
      sdir="${sfile:h}"
      [[ -d "$sdir" ]] || mkdir -p "$sdir" 2>/dev/null
      print -r -- "$sid_out" > "$sfile" 2>/dev/null
    fi
  fi

  rm -rf "$tmp" 2>/dev/null

  if [[ -o interactive ]] && (( ZAI_HISTORY )); then
    print -s -- "$user_input"
  fi

  if (( ZAI_SHOW_PROGRESS )); then
    print -P "%F{blue}──────────────────────────────────────────%f"
  fi
  return 0
}

#-------------------------- 手动调用入口 -------------------------#
zai() {
  if (( $# == 0 )); then
    print -P "%F{cyan}用法:%f zai <自然语言指令>"
    return 1
  fi
  _zai_nl_flow "$*"
}

#-------------------------- 回车拦截（核心） -------------------------#
function _zai_accept_line() {
  local buf="${BUFFER}"

  # 多行续行（PREBUFFER 非空）→ 原样执行
  if [[ -n "$PREBUFFER" ]]; then
    zle .accept-line
    return
  fi

  buf="${buf#"${buf%%[![:space:]]*}"}"
  if [[ -z "$buf" ]]; then
    zle .accept-line
    return
  fi

  # 强制前缀（如 "ai: 打开浏览器"）→ 直接交给 AI
  if [[ -n "$ZAI_FORCE_PREFIX" && "$buf" == "$ZAI_FORCE_PREFIX"* ]]; then
    buf="${buf:${#ZAI_FORCE_PREFIX}}"
    buf="${buf#"${buf%%[![:space:]]*}"}"
    # 保留 BUFFER（输入行留在屏幕），AI 流程结束后再清空
    _zai_nl_flow "$buf"
    BUFFER=""
    zle -R ""
    zle .accept-line
    return
  fi

  if _zai_is_command_line "$buf"; then
    # 常规命令：原样执行（原有习惯完全不变）
    zle .accept-line
  else
    # 自然语言：保留 BUFFER（输入行留在屏幕），直接进入 AI 流程
    _zai_nl_flow "$buf"
    BUFFER=""
    zle -R ""
    zle .accept-line
  fi
}

if zmodload -e zsh/zle; then
  zle -N accept-line _zai_accept_line
fi
