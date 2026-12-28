"""가짜 Cloudflare 서버로 스크립트를 확인한다. 실행: python3 tests/setup-cloudflare-pages.test.py"""
import json, os, pathlib, subprocess, threading, unittest
from http.server import BaseHTTPRequestHandler, HTTPServer

SCRIPT = pathlib.Path(__file__).resolve().parent.parent / "setup-cloudflare-pages.sh"
ARGS = ["--name", "demo", "--domain", "demo.example.com", "--build", "bun run build", "--output", "dist", "--env", "V=1=2", "--repo", "me/site"]


class Fake(BaseHTTPRequestHandler):
    def reply(self, status, result):
        body = json.dumps({"result": result, "errors": [] if status < 400 else [{"code": status, "message": "없음"}]}).encode()
        self.send_response(status); self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)

    def handle_any(self):
        s, raw = self.server, self.rfile.read(int(self.headers.get("Content-Length") or 0))
        assert self.headers["Authorization"] == "Bearer secret-token"
        path = self.path
        if self.command != "GET":
            s.writes.append((self.command, path, raw.decode()))
        base = "/accounts/acc/pages/projects"
        if path.startswith("/zones?"):
            return self.reply(200, [{"id": "z", "account": {"id": "acc"}}] if path.endswith("=example.com") else [])
        if path.startswith("/zones/z/dns_records"):
            if self.command == "POST": s.dns = [json.loads(raw)]
            return self.reply(200, s.dns)
        if path == base:
            s.project = {**json.loads(raw), "subdomain": "demo-x1.pages.dev"}; return self.reply(200, s.project)
        if path == f"{base}/demo":
            return self.reply(200, s.project) if s.project else self.reply(404, None)
        if path == f"{base}/demo/domains/demo.example.com":
            return self.reply(200, {}) if s.domain else self.reply(404, None)
        if path == f"{base}/demo/domains": s.domain = True
        return self.reply(200, {})

    do_GET = do_POST = do_PATCH = handle_any
    def log_message(self, *a): pass


class Test(unittest.TestCase):
    def setUp(self):
        self.s = s = HTTPServer(("127.0.0.1", 0), Fake)
        s.writes, s.project, s.domain, s.dns = [], None, False, []
        threading.Thread(target=s.serve_forever, daemon=True).start()
        self.addCleanup(s.server_close); self.addCleanup(s.shutdown)

    def run_script(self, args=ARGS):
        env = {**os.environ, "CLOUDFLARE_API_TOKEN": "secret-token", "CLOUDFLARE_API_BASE": f"http://127.0.0.1:{self.s.server_port}"}
        r = subprocess.run(["/bin/bash", str(SCRIPT), *args], capture_output=True, text=True, env=env, timeout=30)
        self.assertNotIn("secret-token", r.stdout + r.stderr)
        return r

    def test_creates_then_only_updates(self):
        r = self.run_script(); self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual([p.rsplit("/", 1)[-1] for _, p, _ in self.s.writes], ["projects", "domains", "dns_records", "deployments"])
        c = self.s.project
        self.assertEqual(c["source"]["config"]["preview_deployment_setting"], "none")
        self.assertEqual((c["source"]["config"]["owner"], c["source"]["config"]["repo_name"]), ("me", "site"))
        self.assertEqual(c["deployment_configs"]["production"]["env_vars"], {"V": {"type": "plain_text", "value": "1=2"}})
        self.assertEqual(self.s.dns[0]["content"], "demo-x1.pages.dev")
        self.s.writes.clear()
        r = self.run_script(); self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual([m for m, _, _ in self.s.writes], ["PATCH"])

    def test_stops_before_writing_on_conflict(self):
        self.s.project = {"subdomain": "demo.pages.dev", "source": {"config": {"owner": "me", "repo_name": "other"}}}
        self.assertIn("다른 저장소", self.run_script().stderr)
        self.s.project, self.s.dns = None, [{"type": "A", "content": "1.2.3.4"}]
        self.assertIn("1.2.3.4", self.run_script().stderr)
        self.assertNotEqual(self.run_script(["--name"]).returncode, 0)
        self.assertEqual(self.s.writes, [])


if __name__ == "__main__":
    unittest.main()
