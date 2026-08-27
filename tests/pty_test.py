#!/usr/bin/env python3
"""PTY test: simulate a real interactive zsh to exercise the accept-line widget."""
import os
import pty
import select
import sys
import time

env = dict(os.environ)
env.update({
    "PATH": "/root/bin:" + env.get("PATH", ""),
    "LD_LIBRARY_PATH": "/root/bin",
    "ZAI_API_KEY": "mock-key",
    "ZAI_BASE_URL": "http://127.0.0.1:18080/v1",
    "ZAI_HISTORY": "0",
})

pid, fd = pty.fork()
if pid == 0:
    os.execvpe("zsh", ["zsh", "-f", "-i"], env)

def drain(timeout=1.0):
    buf = b""
    deadline = time.time() + timeout
    while time.time() < deadline:
        r, _, _ = select.select([fd], [], [], 0.2)
        if r:
            try:
                chunk = os.read(fd, 4096)
            except OSError:
                break
            if not chunk:
                break
            buf += chunk
    return buf

try:
    time.sleep(1.0)
    drain(0.5)

    # 1) 常规命令：应直接执行（不经过 AI）
    os.write(fd, b"echo NORMAL-CMD-OK\n")
    out = drain(2.0)
    assert b"NORMAL-CMD-OK" in out, "常规命令未直接执行: %r" % out

    # 2) 自然语言：应触发 widget → AI 流程
    os.write(fd, "帮我看看当前目录\n".encode())
    out = b""
    deadline = time.time() + 20
    while time.time() < deadline:
        r, _, _ = select.select([fd], [], [], 0.5)
        if r:
            try:
                chunk = os.read(fd, 4096)
            except OSError:
                break
            if not chunk:
                break
            out += chunk
            if "任务完成".encode() in out or b"YES" in out:
                break
    text = out.decode(errors="replace")
    assert "zsh-ai" in text, "AI 流程未触发: %r" % text
    assert "exit_code=3" in text or "退出码 3" in text, "非0退出码未回传: %r" % text

    # 3) 强制前缀：ai: 开头 → 也应走 AI
    os.write(fd, "ai: 再跑一次\n".encode())
    out = b""
    deadline = time.time() + 20
    while time.time() < deadline:
        r, _, _ = select.select([fd], [], [], 0.5)
        if r:
            try:
                chunk = os.read(fd, 4096)
            except OSError:
                break
            if not chunk:
                break
            out += chunk
            if b"YES" in out:
                break
    text2 = out.decode(errors="replace")
    assert "收到工具结果" in text2, "强制前缀未走 AI: %r" % text2

    os.write(fd, b"exit\n")
    drain(1.0)
    print("PTY TEST PASSED")
    print("--- widget 自然语言输出摘录 ---")
    print(text[:800])
finally:
    try:
        os.close(fd)
    except OSError:
        pass
    try:
        os.waitpid(pid, 0)
    except OSError:
        pass
