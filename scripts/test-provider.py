"""A disposable OpenAI-compatible endpoint bound exclusively to IPv4 loopback."""

import json
import subprocess
import sys
import threading
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path


class Endpoint(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_POST(self):
        self.server.count += 1
        index = self.server.count
        assert self.client_address[0] == "127.0.0.1"
        assert self.path == "/v1/chat/completions"
        assert self.headers["Content-Type"] == "application/json"
        assert self.headers.get_all("User-Agent") == ["HTTPClient/1.0"]
        assert self.headers.get_all("Accept-Language") == ["*"]
        assert not any(h in self.headers for h in ("Authorization", "Cookie", "HTTP-Referer", "X-Title"))
        size = int(self.headers["Content-Length"])
        assert 0 < size < 32_768
        body = json.loads(self.rfile.read(size))
        assert set(body) == {
            "messages", "model", "stream",
            "temperature", "top_p", "presence_penalty", "frequency_penalty", "max_tokens",
        }
        assert body["temperature"] == 0 and body["top_p"] == 1
        assert body["presence_penalty"] == 0 and body["frequency_penalty"] == 0
        assert body["max_tokens"] >= 128
        assert body["model"] == "synthetic-proofreader" and body["stream"] is (index >= 7)
        system, user = body["messages"]
        assert set(system) == {"role", "content"} and system["role"] == "system"
        inputs = ("  teh otter 🦦\n", "ask Zorila about teh otter.", "ask Zorila and Agrima",
                  "ask zorila", "ask zorila and Melira", "redirect check", "teh otter 🦦", "plain json", "stream redirect")
        expected_user = "<text>" + inputs[index - 1] + "</text>"
        if index in (2, 3, 4):
            expected_user = "Known words: Zorila\n\n" + expected_user
        assert user == {"role": "user", "content": expected_user}
        assert ("<names>" in system["content"]) == (index in (3, 7))
        assert "Known words:" not in system["content"]
        assert "Zorila" not in system["content"]
        assert "Agrima" not in user["content"] or index == 3
        assert "Melira" not in user["content"] or index == 5
        if index in (6, 9):
            self.send_response(307)
            self.send_header("Location", f"http://127.0.0.1:{self.server.server_port}/must-not-follow")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        if index == 7:
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.end_headers()
            for fragment, reason in (("The ", None), ("otter 🦦\n<names></names>", "stop")):
                delta = {"choices": [{"delta": {"content": fragment}, "finish_reason": reason}]}
                self.wfile.write(("data: " + json.dumps(delta, ensure_ascii=False) + "\r\n\r\n").encode())
                self.wfile.flush()
            self.wfile.write(b"data: [DONE]\r\n\r\n")
            return
        outputs = ("the otter 🦦", "Ask Zorila about the otter.",
                   "Ask Zorila and Agrima\n<names>Zorila, Agrima</names>", "Ask Zorila", "Ask zorila and Melira")
        text = "Plain JSON" if index == 8 else outputs[index - 1]
        data = json.dumps({"choices": [{"finish_reason": "stop", "message": {"content": text}}]}).encode()
        self.send_response(200)
        self.send_header("Set-Cookie", "fixture=must-not-return; Path=/")
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)


client = Path(sys.argv[1]).resolve()
env = {"HOME": str(client.parent), "TMPDIR": str(client.parent), "NO_PROXY": "*", "no_proxy": "*"}
with HTTPServer(("127.0.0.1", 0), Endpoint) as server:
    server.count = 0
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        subprocess.run([client, str(server.server_port)], env=env, check=True, timeout=25)
        assert server.count == 9
    finally:
        server.shutdown()
        thread.join()
print("PASS  Loopback provider, SSE and JSON, dictionary modes, cookie isolation, single requests and blocked redirects")
