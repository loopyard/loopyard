# A stand-in for the Messages API (Claude Code) and the Responses API
# (Codex): answers every request with one line of text that says how many
# messages it was sent, and writes what the person's turns said to a log.
#   python3 fake_messages_api.py PORT LOGFILE
import json, sys
from http.server import BaseHTTPRequestHandler, HTTPServer
LOG = sys.argv[2]
class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        self.send_response(200); self.send_header("content-type","application/json"); self.end_headers(); self.wfile.write(b"{}")
    def do_POST(self):
        n = int(self.headers.get("content-length", 0)); body = self.rfile.read(n)
        try: req = json.loads(body)
        except Exception: req = {}
        if self.path.rstrip("/").endswith("/responses"): return self.codex(req)
        msgs = req.get("messages", [])
        def text(m):
            c = m.get("content")
            if isinstance(c, str): return c
            return " ".join(p.get("text", "") for p in c if isinstance(p, dict) and p.get("type") == "text")
        users = [text(m) for m in msgs if m.get("role") == "user"]
        with open(LOG, "a") as f: f.write(json.dumps({"path": self.path, "model": req.get("model"), "n": len(msgs), "users": [u[-200:] for u in users]}) + "\n")
        said = "stub saw %d messages; user turns: %s" % (len(msgs), " | ".join(u[-60:] for u in users))
        if "count_tokens" in self.path:
            out = json.dumps({"input_tokens": 10}).encode()
            self.send_response(200); self.send_header("content-type","application/json"); self.end_headers(); self.wfile.write(out); return
        if not req.get("stream"):
            out = json.dumps({"id":"msg_stub","type":"message","role":"assistant","model":req.get("model","stub"),"content":[{"type":"text","text":said}],"stop_reason":"end_turn","stop_sequence":None,"usage":{"input_tokens":10,"output_tokens":5}}).encode()
            self.send_response(200); self.send_header("content-type","application/json"); self.end_headers(); self.wfile.write(out); return
        self.send_response(200); self.send_header("content-type","text/event-stream"); self.end_headers()
        def ev(name, data): self.wfile.write(("event: %s\ndata: %s\n\n" % (name, json.dumps(data))).encode()); self.wfile.flush()
        ev("message_start", {"type":"message_start","message":{"id":"msg_stub","type":"message","role":"assistant","model":req.get("model","stub"),"content":[],"stop_reason":None,"stop_sequence":None,"usage":{"input_tokens":10,"output_tokens":1}}})
        ev("content_block_start", {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}})
        ev("content_block_delta", {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":said}})
        ev("content_block_stop", {"type":"content_block_stop","index":0})
        ev("message_delta", {"type":"message_delta","delta":{"stop_reason":"end_turn","stop_sequence":None},"usage":{"output_tokens":5}})
        ev("message_stop", {"type":"message_stop"})
    # The Responses API, as Codex speaks it: the same answer, as its events.
    def codex(self, req):
        items = req.get("input", [])
        if isinstance(items, str): items = [{"type": "message", "role": "user", "content": [{"type": "input_text", "text": items}]}]
        def text(m):
            c = m.get("content")
            if isinstance(c, str): return c
            return " ".join(p.get("text", "") for p in (c or []) if isinstance(p, dict) and p.get("type") == "input_text")
        users = [text(m) for m in items if isinstance(m, dict) and m.get("type") == "message" and m.get("role") == "user"]
        with open(LOG, "a") as f: f.write(json.dumps({"path": self.path, "model": req.get("model"), "n": len(items), "users": [u[-200:] for u in users]}) + "\n")
        said = "stub saw %d items; user turns: %d" % (len(items), len(users))
        self.send_response(200); self.send_header("content-type","text/event-stream"); self.end_headers()
        def ev(name, data): data["type"] = name; self.wfile.write(("event: %s\ndata: %s\n\n" % (name, json.dumps(data))).encode()); self.wfile.flush()
        ev("response.created", {"response": {"id": "resp_stub"}})
        ev("response.output_item.done", {"item": {"type": "message", "role": "assistant", "id": "msg_stub", "content": [{"type": "output_text", "text": said}]}})
        ev("response.completed", {"response": {"id": "resp_stub", "usage": {"input_tokens": 10, "input_tokens_details": None, "output_tokens": 5, "output_tokens_details": None, "total_tokens": 15}}})
HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
