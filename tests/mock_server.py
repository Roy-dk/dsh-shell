#!/usr/bin/env python3
"""Mock OpenAI-compatible chat/completions server for testing zsh-ai plugin."""
import json
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer

state = {"calls": 0}


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def do_POST(self):
        length = int(self.headers.get("Content-Length", 0))
        body = json.loads(self.rfile.read(length))
        state["calls"] += 1
        n = state["calls"]
        last = body["messages"][-1]

        if last["role"] == "user":
            # Round 1: ask for a command that will FAIL (non-zero exit)
            resp = {
                "choices": [{
                    "message": {
                        "role": "assistant",
                        "content": "我先执行一条命令验证环境。",
                        "tool_calls": [{
                            "id": "call_001",
                            "type": "function",
                            "function": {
                                "name": "run_command",
                                "arguments": json.dumps({"command": "echo mock-hello && exit 3"})
                            }
                        }]
                    },
                    "finish_reason": "tool_calls"
                }]
            }
        else:
            # Round 2: tool result round — verify exit_code and stdout were fed back
            tool_msgs = [m for m in body["messages"] if m["role"] == "tool"]
            content = json.loads(tool_msgs[-1]["content"])
            ok = content.get("exit_code") == 3 and "mock-hello" in content.get("stdout", "")
            summary = (
                f"收到工具结果：exit_code={content.get('exit_code')}，stdout={content.get('stdout')!r}，"
                f"stderr={content.get('stderr')!r}。非零退出码已正确回传（{'YES' if ok else 'NO'}）。任务完成。"
            )
            resp = {
                "choices": [{
                    "message": {"role": "assistant", "content": summary},
                    "finish_reason": "stop"
                }]
            }

        payload = json.dumps(resp).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)


HTTPServer(("127.0.0.1", int(sys.argv[1])), Handler).serve_forever()
