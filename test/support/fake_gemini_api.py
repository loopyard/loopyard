"""A stand-in for Gemini's API, for the real Antigravity CLI: words, or one
command when the message says RUNTOOL. Refuses the key "refused...". Writes
its port to the file it is given. Nothing leaves this machine."""
import json
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

USAGE = {"promptTokenCount": 1200, "cachedContentTokenCount": 200, "candidatesTokenCount": 30,
         "thoughtsTokenCount": 10, "totalTokenCount": 1240}


class Gemini(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def answer(self, status, value):
        body = json.dumps(value).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if (self.headers.get("x-goog-api-key") or "").startswith("refused"):
            return self.answer(400, {"error": {"details": [{"reason": "API_KEY_INVALID"}]}})
        self.answer(200, {"models": []})

    def do_POST(self):
        asked = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))) or "{}")
        last = json.dumps(asked.get("contents", [])[-1:])
        if "functionResponse" in last:
            parts = [{"text": "Done: "}, {"text": "the tool ran."}]
        elif "RUNTOOL" in last and "stream" in self.path:
            parts = [{"text": "I will run it."}, {"functionCall": {"name": "run_command", "args": {
                "CommandLine": "echo hello > made.txt; echo said", "WaitMsBeforeAsync": 3000,
                "toolSummary": "Make file"}}}]
        else:
            parts = [{"text": "Hello "}, {"text": "there."}]
        if "stream" not in self.path:
            return self.answer(200, {"candidates": [{"content": {"role": "model", "parts": parts},
                                                     "finishReason": "STOP"}], "usageMetadata": USAGE})
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()
        for i, part in enumerate(parts):
            piece = {"content": {"role": "model", "parts": [part]}, "index": 0}
            if i == len(parts) - 1:
                piece["finishReason"] = "STOP"
            line = json.dumps({"candidates": [piece], "usageMetadata": USAGE})
            self.wfile.write(f"data: {line}\n\n".encode())
            self.wfile.flush()


server = ThreadingHTTPServer(("127.0.0.1", 0), Gemini)
with open(sys.argv[1], "w") as f:
    f.write(str(server.server_address[1]))
server.serve_forever()
