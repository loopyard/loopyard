"""A stand-in for Gemini's API, for the real Antigravity CLI: words, or the
tool a message asks for by a word in capitals (`CALLS`). Refuses the key "refused...". Writes
its port to the file it is given. Nothing leaves this machine."""
import json
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

USAGE = {"promptTokenCount": 1200, "cachedContentTokenCount": 200, "candidatesTokenCount": 30,
         "thoughtsTokenCount": 10, "totalTokenCount": 1240}

CALLS = {
    "RUNTOOL": ("run_command", {"CommandLine": "echo hello > made.txt; echo said",
                                "WaitMsBeforeAsync": 3000, "toolSummary": "Make file"}),
    "KEEPSTEPS": ("update_steps", {"steps": [{"title": "Read the notes", "status": "done"},
                                             {"title": "Write the page", "status": "in_progress"},
                                             {"title": "Check it", "status": "pending"}]}),
    "ASKME": ("ask_question", {"questions": [
        {"question": "Which colours?", "options": ["Red", "Blue", "Green"], "is_multi_select": True},
        {"question": "Which size?", "options": ["Small", "Large"]}]}),
    "BACKGROUND": ("run_command", {"CommandLine": "sleep 7; echo finished", "WaitMsBeforeAsync": 500,
                                   "toolSummary": "Long check"}),
    "HELPER": ("invoke_subagent", {"TypeName": "research", "Role": "Page reader",
                                   "Prompt": "SLOWLY read the page"}),
    "LISTPORTS": ("call_mcp_tool", {"ServerName": "loopyard", "ToolName": "list_ports", "Arguments": {}}),
    "CONFIRM": ("call_mcp_tool", {"ServerName": "loopyard", "ToolName": "confirm",
                                  "Arguments": {"what": "Push the page"}}),
}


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
        if "SLOWLY" in last and "functionResponse" not in last:
            time.sleep(5)
        if "call_mcp_tool" in last and "functionResponse" in last:
            given = asked["contents"][-1]["parts"][0]["functionResponse"]["response"]
            parts = [{"text": "The tool said: "}, {"text": json.dumps(given)[:300]}]
        elif "functionResponse" in last:
            parts = [{"text": "Done: "}, {"text": "the tool ran."}]
        elif "RECALL" in last:
            told = json.dumps(asked.get("contents", []))
            parts = [{"text": "The word was "}, {"text": "heliotrope." if "heliotrope" in told else "not said."}]
        elif "stream" in self.path and (call := next((c for w, c in CALLS.items() if w in last), None)):
            parts = [{"text": "I will do it."}, {"functionCall": {"name": call[0], "args": call[1]}}]
        elif "ALSOTHIS" in last:
            parts = [{"text": "Heard the second one."}]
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
