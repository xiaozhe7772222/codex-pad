#!/usr/bin/env python3
"""Offline integration test for the real Codex app server and the tablet tool bridge.

Run in a private network namespace with just loopback up, e.g. on Linux:
  unshare -n sh -c 'ip link set lo up && python3 scripts/loopback_test.py /path/to/codex'
The default mode uses a mock tool receipt. The --ui variant forwards stdio to
the Flutter client which requires manual approval for a fixed Python calculation.
"""
from __future__ import annotations

import argparse
import json
import os
import queue
import shutil
import subprocess
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

COMMAND = "printf codex-pad"
RECEIPT = "loopback-tool-result-OK"
PARTS = ["平板", "自检通过"]
TOOL = "codexpad_shell"
SPEC = {
    "type": "function",
    "name": TOOL,
    "description": "Run one command after user approval.",
    "inputSchema": {
        "type": "object",
        "properties": {"command": {"type": "string"}},
        "required": ["command"],
        "additionalProperties": False,
    },
}
POLICY = {"approvalPolicy": "on-request", "approvalsReviewer": "user"}


def events(number):
    resp = {"id": f"resp_{number}", "object": "response", "status": "in_progress"}
    yield {"type": "response.created", "response": resp.copy()}
    if number == 1:
        item = {
            "type": "function_call",
            "name": TOOL,
            "call_id": "call_tablet",
            "id": "fc_tablet",
            "arguments": json.dumps({"command": COMMAND}),
        }
        yield {"type": "response.output_item.added", "output_index": 0,
               "item": {**item, "arguments": ""}}
        yield {"type": "response.function_call_arguments.delta", "output_index": 0,
               "item_id": item["id"], "delta": item["arguments"]}
    else:
        item = {"id": "msg_2", "type": "message", "role": "assistant", "content": []}
        yield {"type": "response.output_item.added", "output_index": 0, "item": item}
        for part in PARTS:
            yield {"type": "response.output_text.delta", "output_index": 0,
                   "content_index": 0, "item_id": item["id"], "delta": part}
        item["content"] = [{"type": "output_text", "text": "".join(PARTS)}]
    yield {"type": "response.output_item.done", "output_index": 0, "item": item}
    resp.update(status="completed", output=[item], usage={
        "input_tokens": 12, "output_tokens": 7, "total_tokens": 19,
    })
    yield {"type": "response.completed", "response": resp}


class Stub(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        if self.path != "/v1/responses":
            self.send_error(404)
            return
        data = self.rfile.read(int(self.headers["Content-Length"]))
        if self.headers.get("Content-Encoding") == "zstd":
            from compression import zstd
            data = zstd.decompress(data)
        req = json.loads(data)
        self.server.requests.append(req)
        number = len(self.server.requests)
        if number > 2:
            self.send_error(400)
            return
        if number == 2 and not any(
            i.get("type") == "function_call_output" and i.get("call_id") == "call_tablet" and
            RECEIPT in json.dumps(i.get("output", ""))
            for i in req.get("input", []) if isinstance(i, dict)
        ):
            self.send_error(400, "Tool declined or unexpected output")
            return
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()
        for event in events(number):
            message = "data: " + json.dumps(event, ensure_ascii=False) + "\n\n"
            self.wfile.write(message.encode())
            self.wfile.flush()


def exercise(child, cwd, server, bridge=None):
    inbox = queue.Queue()

    def reader():
        for line in child.stdout:
            inbox.put(json.loads(line))
        inbox.put(None)

    threading.Thread(target=reader, daemon=True).start()
    deadline = time.monotonic() + 24

    def send(msg):
        print(json.dumps(msg), file=child.stdin, flush=True)

    def receive():
        try:
            msg = inbox.get(timeout=max(0, deadline - time.monotonic()))
        except queue.Empty:
            raise TimeoutError(f"No progress after {len(server.requests)} stub requests")
        assert msg is not None, "unexpected EOF"
        if "error" in msg or msg.get("method") == "error":
            raise AssertionError(msg)
        if msg.get("method") == "configWarning":
            print("CLI warning:", msg["params"]["summary"])
        return msg

    def rpc(n, method, params):
        print("RPC:", method, flush=True)
        send({"method": method, "id": n, "params": params})
        while True:
            msg = receive()
            if msg.get("id") == n and "result" in msg:
                return msg["result"]

    init = rpc(1, "initialize", {
        "clientInfo": {"name": "codex_pad", "title": "Codex Pad", "version": "0.1.0"},
        "capabilities": {"experimentalApi": True, "requestAttestation": False,
                         "requiredHumanApproval": True},
    })
    if bridge: assert Path(init["codexHome"]).parent == cwd.parent / ".codex-pad"
    else: assert init["codexHome"] == str(cwd.parent / "codex_home")
    print("server:", init["userAgent"])
    send({"method": "initialized"})
    account = rpc(2, "account/read", {"refreshToken": False})
    assert account["account"] is None
    thread = rpc(3, "thread/start", {
        **POLICY, "sandbox": "read-only", "developerInstructions": "Use codexpad_shell for project access.", "cwd": str(cwd),
        "dynamicTools": [SPEC],
    })["thread"]["id"]
    turn = rpc(4, "turn/start", {
        **POLICY, "cwd": str(cwd), "threadId": thread,
        "clientUserMessageId": "pad-loopback-1",
        "input": [{"type": "text", "text": "Run the offline check.", "text_elements": []}],
    })["turn"]["id"]
    calls = 0
    text = ""
    while True:
        msg = receive()
        method = msg.get("method")
        p = msg.get("params", {})
        if method == "item/tool/call":
            assert p["threadId"] == thread and p["turnId"] == turn
            assert p["tool"] == TOOL and p["arguments"] == {"command": COMMAND}, p
            calls += 1
            # This tests the RPC contract. Never execute the supplied command.
            send({"id": msg["id"], "result": {
                "success": True,
                "contentItems": [{"type": "inputText", "text": RECEIPT}],
            }})
        elif method == "item/agentMessage/delta":
            assert p["turnId"] == turn and p["threadId"] == thread
            text += p["delta"]
        elif method == "turn/completed":
            assert p["turn"]["id"] == turn and p["turn"]["status"] == "completed", p
            break
        elif "id" in msg:
            raise AssertionError(msg)
    assert calls == 1 and text == "".join(PARTS), (calls, text)
    first, second = server.requests
    assert TOOL in json.dumps(first["tools"])
    assert bridge == "chat" or any(i.get("type") == "function_call_output" and
               i.get("call_id") == "call_tablet" and RECEIPT in json.dumps(i["output"])
               for i in second["input"]), "App Server did not deliver the tool receipt"
    models = rpc(5, "model/list", {"limit": 100})
    assert isinstance(models["data"], list)
    history = rpc(6, "thread/list", {"limit": 100, "archived": False, "sortKey": "updated_at"})
    assert any(t["id"] == thread for t in history["data"])
    resumed = rpc(7, "thread/resume", {
        **POLICY, "threadId": thread, "sandbox": "read-only", "developerInstructions": "Use codexpad_shell for project access.",
    })["thread"]
    assert resumed["id"] == thread and any(
        item.get("type") == "agentMessage" and item.get("text") == text
        for record in resumed["turns"] if record["id"] == turn
        for item in record["items"]
    ), "round-trip message missing from resumed thread"
    print("PASS: real Codex stdio, two fake Responses requests, one simulated tool, "
          "streamed text, completed turn and resumed thread.")


def main():
    global COMMAND, RECEIPT, PARTS
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("codex", nargs="?", default=shutil.which("codex") or
                        "buildcache/base/opt/openai/bin/codex")
    parser.add_argument("--ui", action="store_true")
    args = parser.parse_args()
    if args.ui:
        COMMAND = 'python3 -I -c "print(6 * 7)"'
        RECEIPT = "42"
        PARTS = ["工具回执为 42，", "自检通过"]
    if not __debug__:
        raise SystemExit("This test requires Python assertions. Remove -O.")
    v4 = Path("/proc/net/route").read_text().splitlines()[1:]
    v6 = Path("/proc/net/ipv6_route")
    if v4 or (v6.exists() and any(row.split()[-1] != "lo"
                                 for row in v6.read_text().splitlines())):
        raise SystemExit("Run in a private network namespace with only loopback enabled.")
    binary = str(Path(args.codex).resolve(strict=True))
    with tempfile.TemporaryDirectory(prefix="pad-check-") as folder, \
            HTTPServer(("127.0.0.1", 0), Stub) as server:
        root = Path(folder).resolve()
        home = root / "codex_home"
        cwd = root / "workspace"
        home.mkdir()
        cwd.mkdir()
        (root / "tmp").mkdir()
        (home / "config.toml").write_text(f"""
model = "gpt-5.4"
model_provider = "pad_test"
check_for_update_on_startup = false
[model_providers.pad_test]
name = "Codex Pad offline test"
base_url = "http://127.0.0.1:{server.server_port}/v1"
wire_api = "responses"
requires_openai_auth = false
supports_websockets = false
request_max_retries = 0
stream_max_retries = 0
[analytics]
enabled = false
""")
        env = {
            "HOME": str(root), "CODEX_HOME": str(home), "TMPDIR": str(root / "tmp"),
            "PATH": "/usr/local/bin:/usr/bin:/bin", "LANG": "C.UTF-8",
            "NO_PROXY": "127.0.0.1", "RUST_LOG": "error",
        }
        server.requests = []
        threading.Thread(target=server.serve_forever, daemon=True).start()
        if args.ui:
            try:
                return subprocess.run([binary, "app-server", "--listen", "stdio://"],
                                      cwd="/workspace", env=env, check=True)
            finally:
                server.shutdown()
        with subprocess.Popen([binary, "app-server", "--listen", "stdio://"],
                              cwd=cwd, env=env, stdin=subprocess.PIPE,
                              stdout=subprocess.PIPE, text=True) as child:
            try:
                exercise(child, cwd, server)
            finally:
                child.stdin.close()
                try:
                    child.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    child.kill()
                server.shutdown()


if __name__ == "__main__":
    main()

