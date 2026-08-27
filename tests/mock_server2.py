#!/usr/bin/env python3
"""Multi-scenario mock for zsh-ai: A=2 tool calls, B=API error."""
import json
import os
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer

SCENARIO = os.environ.get("MOCK_SCENARIO", "A")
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

        if SCENARIO == "B":
            self.send_response(400)
            payload = json.dumps({"error": {"message": "mock invalid api key error"}}).encode()
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)
            return

        if last["role"] == "user":
            if n == 1:
                resp = {
                    "choices": [{
                        "message": {
                            "role": "assistant",
                            "content": None,
                            "tool_calls": [
                                {"id": "c1", "type": "function", "function": {
                                    "name": "run_command",
                                    "arguments": json.dumps({"command": "echo first && exit 7"})}},
                                {"id": "c2", "type": "function", "function": {
                                    "name": "run_command",
                                    "arguments": json.dumps({"command": "pwd"})}},
                            ]
                        },
                        "finish_reason": "tool_calls"
                    }]
                }
            else:
                resp = {
                    "choices": [{
                        "message": {"role": "assistant", "content": "已收到全部工具结果。", "finish_reason": "stop"}
                    }]
                }
        else:
            tool_msgs = [m for m in body["messages"] if m["role"] == "tool"]
            codes = [json.loads(m["content"]).get("exit_code") for m in tool_msgs]
            resp = {
                "choices": [{
                    "message": {
                        "role": "assistant",
                        "content": f"本轮共回传 {len(tool_msgs)} 个工具结果，exit_codes={codes}",
                        "finish_reason": "stop"
                    }
                }]
            }

        payload = json.dumps(resp).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)


HTTPServer(("127.0.0.1", int(sys.argv[1])), Handler).serve_forever()
