"""An in-memory fake of the ServiceNow Table API, enough to run platforms/servicenow/setup.sh and
teardown.sh against it (see run.sh). It models only what those scripts use; it is not ServiceNow.

Supports GET with the encoded-query subset the scripts use (=, !=, STARTSWITH, LIKE, NOT LIKE, IN,
ISEMPTY, ISNOTEMPTY, ^OR, ORDERBY), dot-walked reference fields, paging, POST, PATCH and DELETE.
Control endpoints (no auth):
  POST /_state            replace the whole state with the JSON body {table: [records]}
  GET  /_state            the whole state
  POST /_fail             {"method": "PATCH", "table": "sys_cs_channel", "count": 1}: fail the next
                          matching requests with HTTP 500; or {"nth": 3}: fail the third write
                          (POST, PATCH or DELETE) since the last POST /_state
  GET  /_log              every request since the last POST /_state, as "METHOD table"
"""
import json
import re
import secrets
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

REFS = {
    ("sys_user_has_role", "user"): "sys_user",
    ("sys_user_has_role", "role"): "sys_user_role",
    ("sys_user_role_contains", "role"): "sys_user_role",
    ("sys_user_role_contains", "contains"): "sys_user_role",
    ("sys_cs_provider_application", "message_auth"): "message_auth",
    ("message_auth", "inbound_message_verification"): "token_verification",
    ("provider_user_map", "user"): "sys_user",
    ("oauth_entity", "user"): "sys_user",
    ("sys_cs_channel_user_profile", "user_document"): "sys_user",
}

STATE = {}
FAILS = []
LOG = []
WRITES = [0]
COND_RE = re.compile(r"^([a-z0-9_.]+?)(ISNOTEMPTY|ISEMPTY|NOT LIKE|STARTSWITH|LIKE|IN|!=|=)(.*)$", re.S)


def field(table, rec, name):
    parts = name.split(".")
    cur_table, cur = table, rec
    for i, p in enumerate(parts):
        if cur is None:
            return ""
        v = cur.get(p, "")
        if i == len(parts) - 1:
            return v
        target = REFS.get((cur_table, p))
        if not target:
            return ""
        cur = next((r for r in STATE.get(target, []) if r["sys_id"] == v), None)
        cur_table = target
    return ""


def match_cond(table, rec, cond):
    m = COND_RE.match(cond)
    if not m:
        raise ValueError("cannot parse condition: " + cond)
    f, op, val = m.groups()
    v = field(table, rec, f)
    if op == "=":
        return v == val
    if op == "!=":
        return v != val
    if op == "STARTSWITH":
        return v.lower().startswith(val.lower())
    if op == "LIKE":
        return val.lower() in v.lower()
    if op == "NOT LIKE":
        return val.lower() not in v.lower()
    if op == "IN":
        return v in val.split(",")
    if op == "ISEMPTY":
        return v == ""
    if op == "ISNOTEMPTY":
        return v != ""
    raise ValueError(op)


def query(table, q):
    rows = list(STATE.get(table, []))
    order = None
    groups = []  # AND of OR-groups
    for tok in [t for t in q.split("^") if t] if q else []:
        if tok.startswith("ORDERBY"):
            order = tok[len("ORDERBY"):]
            continue
        if tok.startswith("OR") and groups:
            groups[-1].append(tok[2:])
        else:
            groups.append([tok])
    out = [r for r in rows if all(any(match_cond(table, r, c) for c in g) for g in groups)]
    if order:
        out.sort(key=lambda r: field(table, r, order))
    return out


def encrypt(table, rec, qs):
    """An encrypted field written without sysparm_input_display_value=true is stored unusable."""
    if table == "sys_generative_ai_custom_header_api_key_credentials" and "api_key" in rec:
        if qs.get("sysparm_input_display_value") != "true":
            rec["api_key"] = "unusable"


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def send(self, code, body=None, headers=None):
        data = b"" if body is None else json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        for k, v in (headers or {}).items():
            self.send_header(k, str(v))
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def body(self):
        n = int(self.headers.get("Content-Length") or 0)
        return json.loads(self.rfile.read(n) or b"{}") if n else {}

    def route(self, method):
        u = urlparse(self.path)
        qs = {k: v[0] for k, v in parse_qs(u.query, keep_blank_values=True).items()}
        if u.path == "/_state":
            global STATE, LOG
            if method == "POST":
                STATE = self.body()
                LOG = []
                WRITES[0] = 0
                FAILS.clear()
                return self.send(200, {})
            return self.send(200, STATE)
        if u.path == "/_fail":
            FAILS.append(self.body())
            return self.send(200, {})
        if u.path == "/_log":
            return self.send(200, LOG)
        m = re.match(r"^/api/now/table/([a-z0-9_]+)(?:/([0-9a-f]{32}))?$", u.path)
        if not m:
            return self.send(404, {"error": {"message": "no such path " + u.path}})
        table, sid = m.groups()
        LOG.append(f"{method} {table}")
        if method != "GET":
            WRITES[0] += 1
        for f in FAILS:
            if "nth" in f:
                if method != "GET" and WRITES[0] == f["nth"]:
                    return self.send(500, {"error": {"message": "injected failure"}})
                continue
            if f["method"] == method and f["table"] == table and f.get("count", 1) > 0:
                f["count"] = f.get("count", 1) - 1
                return self.send(500, {"error": {"message": "injected failure"}})
        if table in STATE.get("_no_table", []):
            return self.send(400, {"error": {"message": "Invalid table " + table}})
        recs = STATE.setdefault(table, [])
        if method == "GET":
            rows = query(table, qs.get("sysparm_query", ""))
            off = int(qs.get("sysparm_offset", "0") or 0)
            lim = int(qs.get("sysparm_limit", "10000") or 10000)
            page = rows[off:off + lim]
            fields = [f for f in qs.get("sysparm_fields", "").split(",") if f]
            res = [{f: field(table, r, f) for f in fields} if fields else dict(r) for r in page]
            return self.send(200, {"result": res}, {"X-Total-Count": len(rows)})
        if method == "POST":
            rec = {k: str(v) for k, v in self.body().items()}
            rec["sys_id"] = secrets.token_hex(16)
            if table == "oauth_entity":
                rec.setdefault("client_id", secrets.token_hex(16))
            if table == "sys_user_has_role":
                rec.setdefault("inherited", "false")  # as ServiceNow stores a direct grant
            if table == "sysauto_script":
                # The job's log lines are the test's: _job_lines, each after the marker its script sets.
                mark = re.search(r'STRK_MARK = "(\w+)"', rec.get("script", ""))
                STATE.setdefault("syslog", []).extend(
                    {"sys_id": secrets.token_hex(16), "message": f"{mark.group(1)}|{line}"}
                    for line in STATE.get("_job_lines", []) if mark)
            encrypt(table, rec, qs)
            recs.append(rec)
            return self.send(201, {"result": {"sys_id": rec["sys_id"]}})
        rec = next((r for r in recs if r["sys_id"] == sid), None)
        if rec is None:
            return self.send(404, {"error": {"message": "No Record found"}})
        if method == "PATCH":
            new = {k: str(v) for k, v in self.body().items()}
            encrypt(table, new, qs)
            rec.update(new)
            return self.send(200, {"result": {"sys_id": sid}})
        if method == "DELETE":
            recs.remove(rec)
            return self.send(204)
        return self.send(405, {})

    def do_GET(self):
        self.route("GET")

    def do_POST(self):
        self.route("POST")

    def do_PATCH(self):
        self.route("PATCH")

    def do_DELETE(self):
        self.route("DELETE")


if __name__ == "__main__":
    ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
