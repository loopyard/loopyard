#!/usr/bin/env python3
"""A stand-in for Anthropic's Messages API and OpenAI's Responses API, on
loopback, so the REAL Claude Code and Codex can be run under Loopyard with
no account: `docs/testing-machine-links.md`, J.

    python3 test/support/fake_inference_api.py PORT [LOG [DUMP_DIR]]

It answers every request, and decides a turn by the words of the person's
last message:

    use confirm ...   call Loopyard's confirm tool (a card on the mothership)
    use ports ...     call Loopyard's list_ports tool
    use bash ...      call the shell with `sw_vers` (Claude Code asks first)
    use agent N ...   start a sub-agent in the background that says nothing
                      for N seconds, then answers (Claude Code only)
    slow N ...        say nothing for N seconds, then answer (a turn to interrupt)
    anything else     "echo: <the message>"

Told after an update that a sub-agent can go on (Loopyard names its agent
id and SendMessage), it calls SendMessage to that id, as a model would.

After a tool's result it answers "tool said: <the result>". The tool is
looked for by name in the request's own tool list, so nothing here depends
on how a client names an MCP tool. The log says one line a request and
never a header: no token is written anywhere.
"""
import json
import re
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

LOG = sys.argv[2] if len(sys.argv) > 2 else None
# A folder to keep the last request's body in (never its headers), to see
# what a client really sends.
DUMP = sys.argv[3] if len(sys.argv) > 3 else None


def log(line):
    if LOG:
        with open(LOG, "a") as f:
            f.write(time.strftime("%H:%M:%S ") + line + "\n")


def decide(text, tools, find):
    """What to answer to the person's `text`: ("text", str), ("tool", name, args) or ("slow", n, str)."""
    words = text.strip()
    low = words.lower()
    if "use confirm" in low:
        name = find(tools, "confirm")
        if name:
            return ("tool", name, {"what": "Fake deploy", "why": "A check of the Loopyard tools"})
    if "use ports" in low:
        name = find(tools, "list_ports")
        if name:
            return ("tool", name, {})
    if "use bash" in low:
        name = find(tools, "Bash") or find(tools, "shell")
        if name:
            return ("tool", name, None)
    if low.startswith("use agent"):
        name = find(tools, "Agent") or find(tools, "Task")
        parts = low.split()
        n = parts[2] if len(parts) > 2 and parts[2].isdigit() else "600"
        if name:
            return ("tool", name, {"description": "Look around", "prompt": "slow " + n,
                                   "subagent_type": "general-purpose", "run_in_background": True})
    again = re.search(r"\(agent id ([^)\s]+)\)", words)
    if again and "SendMessage" in words:
        name = find(tools, "SendMessage")
        if name:
            return ("tool", name, {"to": again.group(1), "summary": "Carry on",
                                   "message": "Check where you were and carry on."})
    if low.startswith("slow"):
        parts = low.split()
        n = int(parts[1]) if len(parts) > 1 and parts[1].isdigit() else 600
        return ("slow", n, "echo: " + words[:200])
    return ("text", "echo: " + words[:200])


# --- Anthropic ---


def claude_find(tools, wanted):
    for tool in tools or []:
        name = tool.get("name", "")
        if name == wanted or name.endswith("__" + wanted):
            return name
    return None


def claude_last(messages):
    """The person's last words, or ("result", text) after a tool."""
    for message in reversed(messages or []):
        if message.get("role") != "user":
            continue
        content = message.get("content")
        if isinstance(content, str):
            return ("text", content)
        texts = []
        for block in content or []:
            if block.get("type") == "tool_result":
                inner = block.get("content")
                if isinstance(inner, list):
                    inner = " ".join(b.get("text", "") for b in inner if isinstance(b, dict))
                return ("result", str(inner or ""))
            if block.get("type") == "text":
                t = block.get("text", "")
                if not t.lstrip().startswith("<system-reminder>"):
                    texts.append(t)
        return ("text", texts[-1] if texts else "")
    return ("text", "")


def sse(handler, event, data):
    handler.wfile.write(("event: %s\ndata: %s\n\n" % (event, json.dumps(data))).encode())
    handler.wfile.flush()


def claude_messages(handler, body):
    model = body.get("model", "fake")
    tools = body.get("tools") or []
    kind, text = claude_last(body.get("messages"))
    # A side request (a title, a summary) has no tools: answered in a word.
    if not tools:
        answer = ("text", "ok")
    elif kind == "result":
        answer = ("text", "tool said: " + text[:300])
    else:
        answer = decide(text, tools, claude_find)
    log("messages model=%s tools=%d %s -> %s" % (model, len(tools), kind, answer[0] + ":" + str(answer[1])[:60]))

    mid = "msg_fake_%d" % int(time.time() * 1000)
    usage = {"input_tokens": 12, "output_tokens": 6, "cache_read_input_tokens": 0, "cache_creation_input_tokens": 0}

    if answer[0] == "tool":
        name, args = answer[1], answer[2]
        if args is None:
            args = {"command": "sw_vers", "description": "Say which macOS this is"}
        block = {"type": "tool_use", "id": "toolu_fake_%d" % int(time.time() * 1000), "name": name, "input": args}
        stop = "tool_use"
    else:
        block = {"type": "text", "text": answer[-1]}
        stop = "end_turn"

    if not body.get("stream"):
        out = {"id": mid, "type": "message", "role": "assistant", "model": model, "content": [block],
               "stop_reason": stop, "stop_sequence": None, "usage": usage}
        return handler.json(out)

    handler.send_response(200)
    handler.send_header("content-type", "text/event-stream")
    handler.send_header("cache-control", "no-cache")
    handler.end_headers()
    sse(handler, "message_start", {"type": "message_start", "message": {
        "id": mid, "type": "message", "role": "assistant", "model": model, "content": [],
        "stop_reason": None, "stop_sequence": None, "usage": usage}})
    if answer[0] == "slow":
        for _ in range(answer[1]):
            time.sleep(1)
            sse(handler, "ping", {"type": "ping"})
    if block["type"] == "tool_use":
        sse(handler, "content_block_start", {"type": "content_block_start", "index": 0,
            "content_block": {"type": "tool_use", "id": block["id"], "name": block["name"], "input": {}}})
        sse(handler, "content_block_delta", {"type": "content_block_delta", "index": 0,
            "delta": {"type": "input_json_delta", "partial_json": json.dumps(block["input"])}})
    else:
        sse(handler, "content_block_start", {"type": "content_block_start", "index": 0,
            "content_block": {"type": "text", "text": ""}})
        sse(handler, "content_block_delta", {"type": "content_block_delta", "index": 0,
            "delta": {"type": "text_delta", "text": block["text"]}})
    sse(handler, "content_block_stop", {"type": "content_block_stop", "index": 0})
    sse(handler, "message_delta", {"type": "message_delta",
        "delta": {"stop_reason": stop, "stop_sequence": None}, "usage": {"output_tokens": 6}})
    sse(handler, "message_stop", {"type": "message_stop"})


# --- OpenAI (Responses) ---


def codex_find(tools, wanted):
    for tool in tools or []:
        name = tool.get("name") or (tool.get("function") or {}).get("name") or ""
        if name == wanted or name.endswith("__" + wanted) or name.endswith("_" + wanted):
            return name
    if wanted in ("Bash", "shell"):
        for tool in tools or []:
            name = tool.get("name") or ""
            if name in ("shell", "local_shell", "exec_command", "shell_command"):
                return name
    return None


def codex_last(items):
    for item in reversed(items or []):
        kind = item.get("type")
        if kind in ("function_call_output", "custom_tool_call_output", "mcp_tool_call_output"):
            out = item.get("output")
            if isinstance(out, dict):
                out = out.get("content") or json.dumps(out)
            if isinstance(out, list):
                out = " ".join(str(b.get("text", "")) for b in out if isinstance(b, dict))
            return ("result", str(out or ""))
        if kind == "message" and item.get("role") == "user":
            texts = [b.get("text", "") for b in item.get("content") or [] if b.get("type") == "input_text"]
            texts = [t for t in texts if not t.lstrip().startswith("<")]
            if texts:
                return ("text", texts[-1])
    return ("text", "")


def codex_tools(body):
    """The request's tools: its own list, and those a newer Codex sends as an
    `additional_tools` item, namespaces opened up."""
    found = list(body.get("tools") or [])
    for item in body.get("input") or []:
        if isinstance(item, dict) and item.get("type") == "additional_tools":
            for tool in item.get("tools") or []:
                found.extend(tool.get("tools") or [tool])
    return found


# Codex's code mode: MCP tools are not in the list; one `exec` tool runs
# JavaScript that calls them as `tools.mcp__<server>__<tool>`.
CODE_MODE = {
    "confirm": 'const r = await tools.mcp__loopyard__confirm(%s); text(JSON.stringify(r));',
    "list_ports": 'const r = await tools.mcp__loopyard__list_ports({}); text(JSON.stringify(r));',
    "Bash": 'const r = await tools.exec_command({cmd: "sw_vers"}); text(JSON.stringify(r));',
}


def codex_responses(handler, body):
    schema = ((body.get("text") or {}).get("format") or {}).get("schema")
    if DUMP:
        with open(DUMP + ("/responses-schema.json" if schema else "/responses.json"), "w") as f:
            json.dump(body, f, indent=1)
    tools = codex_tools(body)
    kind, text = codex_last(body.get("input"))
    props = (schema or {}).get("properties") or {}
    if "outcome" in props:
        # Codex's own review of a tool call before it runs: a real model
        # answers in this shape; the stand-in allows it.
        answer = ("text", json.dumps({"risk_level": "low", "user_authorization": "high",
                                      "outcome": "allow", "rationale": "A stand-in for the reviewer allows it."}))
    elif kind == "result":
        answer = ("text", "tool said: " + text[:300])
    else:
        answer = decide(text, tools, codex_find)
        if answer[0] == "text" and any(t.get("name") == "exec" for t in tools):
            low = text.lower()
            for words, wanted in (("use confirm", "confirm"), ("use ports", "list_ports"), ("use bash", "Bash")):
                if words in low:
                    source = CODE_MODE[wanted]
                    if "%s" in source:
                        source = source % json.dumps({"what": "Fake deploy", "why": "A check of the Loopyard tools"})
                    answer = ("code", "exec", source)
    log("responses model=%s tools=%d %s -> %s" % (body.get("model"), len(tools), kind, answer[0] + ":" + str(answer[1])[:60]))
    if not tools:
        log("  no tools; the request has: " + ", ".join(sorted(body.keys())))
    else:
        log("  tools: " + ", ".join(str(t.get("name") or t.get("type")) for t in tools)[:600])

    rid = "resp_fake_%d" % int(time.time() * 1000)
    handler.send_response(200)
    handler.send_header("content-type", "text/event-stream")
    handler.end_headers()
    sse(handler, "response.created", {"type": "response.created", "response": {"id": rid}})
    if answer[0] == "slow":
        for _ in range(answer[1]):
            time.sleep(1)
            handler.wfile.write(b": waiting\n\n")
            handler.wfile.flush()
    if answer[0] == "tool":
        name, args = answer[1], answer[2]
        if args is None:
            args = {"command": ["sw_vers"]} if name in ("shell", "local_shell") else {"cmd": "sw_vers", "command": "sw_vers"}
        item = {"type": "function_call", "id": "fc_" + rid, "call_id": "call_" + rid, "name": name,
                "arguments": json.dumps(args)}
    elif answer[0] == "code":
        item = {"type": "custom_tool_call", "id": "ctc_" + rid, "call_id": "call_" + rid,
                "name": answer[1], "input": answer[2]}
    else:
        item = {"type": "message", "id": "msg_" + rid, "role": "assistant",
                "content": [{"type": "output_text", "text": answer[-1]}]}
    sse(handler, "response.output_item.done", {"type": "response.output_item.done", "item": item})
    sse(handler, "response.completed", {"type": "response.completed", "response": {
        "id": rid, "usage": {"input_tokens": 12, "input_tokens_details": {"cached_tokens": 0},
                             "output_tokens": 6, "output_tokens_details": {"reasoning_tokens": 0},
                             "total_tokens": 18}}})


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.0"

    def log_message(self, *_):
        pass

    def json(self, out, status=200):
        data = json.dumps(out).encode()
        self.send_response(status)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        log("GET " + self.path.split("?")[0])
        if self.path.split("?")[0].endswith("/models"):
            return self.json({"data": [], "object": "list", "models": []})
        self.json({})

    def do_POST(self):
        size = int(self.headers.get("content-length") or 0)
        raw = self.rfile.read(size) if size else b""
        if self.headers.get("content-encoding") == "zstd":
            log("POST %s (zstd body, not read)" % self.path)
            return self.json({})
        try:
            body = json.loads(raw or b"{}")
        except ValueError:
            body = {}
        path = self.path.split("?")[0]
        try:
            if path.endswith("/messages/count_tokens"):
                return self.json({"input_tokens": 12})
            if path.endswith("/messages"):
                return claude_messages(self, body)
            if path.endswith("/responses"):
                return codex_responses(self, body)
            log("POST " + path)
            self.json({})
        except (BrokenPipeError, ConnectionResetError):
            log("the client went away mid-answer (an interrupt)")


if __name__ == "__main__":
    port = int(sys.argv[1])
    ThreadingHTTPServer(("127.0.0.1", port), Handler).serve_forever()
