#!/usr/bin/env python3
"""Ferry 全局接管实测。前提：Ferry 已经「开始接管」（后台服务在跑）。
做法：在本机起几个测试代理服务端（HTTP/SOCKS5/带密码/Shadowsocks/Trojan/订阅），
把一份测试规则临时推给后台服务，逐项发真实流量核对走向，最后恢复成用户自己的配置。
用法：python3 scripts/tun-test.py
"""
import json, os, subprocess, sys, time, tempfile, urllib.request, urllib.parse, shutil, signal

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN = os.path.join(ROOT, "dist/Ferry.app/Contents/MacOS/Ferry")
CORE = os.path.join(ROOT, "dist/Ferry.app/Contents/Resources/mihomo")
HOME = os.path.expanduser("~/Library/Application Support/Ferry")
EP = json.load(open(os.path.join(HOME, "core.json")))
T = tempfile.mkdtemp(prefix="ferry-tun-")
procs = []
PASS = FAIL = 0
results = []

def ok(name, cond, detail=""):
    global PASS, FAIL
    if cond: PASS += 1
    else: FAIL += 1
    line = ("  ✅ " if cond else "  ❌ ") + name + (f"（{detail}）" if detail else "")
    results.append(line); print(line, flush=True)

def api(method, path, body=None, timeout=30):
    req = urllib.request.Request(f"http://127.0.0.1:{EP['port']}{path}", method=method,
                                 data=json.dumps(body).encode() if body is not None else None,
                                 headers={"Authorization": "Bearer " + EP["secret"], "Content-Type": "application/json"})
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    with opener.open(req, timeout=timeout) as r:
        d = r.read()
        return json.loads(d) if d else None

def gen(profile_path):
    r = subprocess.run([BIN, "--print-config", profile_path], capture_output=True, text=True)
    y = r.stdout.replace('external-controller: "127.0.0.1:39198"', f'external-controller: "127.0.0.1:{EP["port"]}"')
    return y.replace('secret: "selftest"', f'secret: "{EP["secret"]}"'), r.stderr

def push(yaml):
    api("PUT", "/configs?force=true", {"payload": yaml})

def upstream(name, cfg):
    d = os.path.join(T, name); os.makedirs(d, exist_ok=True)
    open(os.path.join(d, "config.yaml"), "w").write(cfg)
    log = open(os.path.join(T, name + ".log"), "w")
    procs.append(subprocess.Popen([CORE, "-d", d, "-f", os.path.join(d, "config.yaml")], stdout=log, stderr=log))

def hits(name):
    """connection lines seen so far by a test upstream"""
    try:
        return sum(1 for l in open(os.path.join(T, name + ".log"), errors="ignore") if "[TCP]" in l or "[UDP]" in l)
    except FileNotFoundError:
        return 0

def udp_hits(name):
    return sum(1 for l in open(os.path.join(T, name + ".log"), errors="ignore") if "[UDP]" in l)

def curl(url, *extra, t=12):
    r = subprocess.run(["curl", "-s", "-o", "/dev/null", "-w", "%{http_code}", "--max-time", str(t), *extra, url],
                       capture_output=True, text=True)
    return r.stdout.strip()

def good(code): return code[:1] in ("2", "3")

def via(name, url, ups, *extra):
    """request must succeed and be seen by every upstream in `ups` (and by no other)"""
    before = {u: hits(u) for u in ALL_UPS}
    code = curl(url, *extra)
    time.sleep(0.6)
    delta = {u: hits(u) - before[u] for u in ALL_UPS}
    used = sorted(u for u, n in delta.items() if n > 0)
    ok(name, good(code) and used == sorted(ups), f"返回 {code}，经过 {used or '无（直连）'}")

def blocked(name, url, *extra):
    before = {u: hits(u) for u in ALL_UPS}
    code = curl(url, *extra, t=6)
    time.sleep(0.3)
    leaked = [u for u in ALL_UPS if hits(u) != before[u]]
    ok(name, not good(code) and not leaked, f"返回 {code}")

ALL_UPS = ["upA", "upB", "upC", "upS"]

def cleanup():
    for p in procs:
        try: p.terminate()
        except Exception: pass

def main():
    # ---- test servers -------------------------------------------------------------------------
    plain = "mixed-port: {port}\nbind-address: 127.0.0.1\nlog-level: info\nmode: rule\nrules:\n  - MATCH,DIRECT\n"
    upstream("upA", plain.format(port=17893))
    upstream("upC", plain.format(port=17897))
    upstream("upB", plain.format(port=17894) + 'authentication:\n  - "u1:p1"\nskip-auth-prefixes:\n  - 192.0.2.0/24\n')
    os.makedirs(os.path.join(T, "upS"))
    subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "2", "-subj", "/CN=ferry.test",
                    "-keyout", os.path.join(T, "upS", "k.pem"), "-out", os.path.join(T, "upS", "c.pem")], capture_output=True)
    upstream("upS", f"""log-level: info
mode: rule
listeners:
  - name: ss-in
    type: shadowsocks
    listen: 127.0.0.1
    port: 17895
    cipher: aes-128-gcm
    password: sspass
    udp: true
  - name: tj-in
    type: trojan
    listen: 127.0.0.1
    port: 17896
    users:
      - username: u
        password: tjpass
    certificate: ./c.pem
    private-key: ./k.pem
rules:
  - MATCH,DIRECT
""")
    subdir = os.path.join(T, "sub"); os.makedirs(subdir)
    open(os.path.join(subdir, "sub.yaml"), "w").write(
        "proxies:\n  - {name: 节点A, type: http, server: 127.0.0.1, port: 17893}\n  - {name: 节点C, type: http, server: 127.0.0.1, port: 17897}\n")
    procs.append(subprocess.Popen([sys.executable, "-m", "http.server", "17899", "--bind", "127.0.0.1", "-d", subdir],
                                  stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL))
    time.sleep(2)

    # ---- test profile -------------------------------------------------------------------------
    def uid(n): return f"00000000-0000-0000-0000-{n:012d}"
    P = dict(httpA=uid(1), socksAuth=uid(2), socksBad=uid(3), ss=uid(4), tj=uid(5), httpC=uid(6), socksA=uid(7),
             subManual=uid(20), subAuto=uid(21), subDead=uid(22), chain=uid(30))
    def proc(name): return {"id": uid(900 + hash(name) % 90), "kind": "process", "value": name, "display": name}
    def rule(name, target, apps=None, hosts="", ports="", enabled=True):
        kind, ref = target if isinstance(target, tuple) else (target, None)
        t = {"kind": kind}
        if ref: t["ref"] = ref
        return {"name": name, "apps": apps or [], "hosts": hosts, "ports": ports, "target": t, "enabled": enabled}
    C = [proc("curl")]
    chrome = [{"id": uid(800), "kind": "bundle", "value": "/Applications/Google Chrome.app", "display": "Google Chrome"}]
    profile = {
        "proxies": [
            {"id": P["httpA"], "name": "HTTP-A", "kind": "http", "host": "127.0.0.1", "port": 17893},
            {"id": P["socksA"], "name": "SOCKS-A", "kind": "socks5", "host": "127.0.0.1", "port": 17893, "udp": True},
            {"id": P["socksAuth"], "name": "SOCKS-密码对", "kind": "socks5", "host": "127.0.0.1", "port": 17894, "username": "u1", "password": "p1"},
            {"id": P["socksBad"], "name": "SOCKS-密码错", "kind": "socks5", "host": "127.0.0.1", "port": 17894, "username": "u1", "password": "wrong"},
            {"id": P["ss"], "name": "SS", "kind": "shadowsocks", "host": "127.0.0.1", "port": 17895, "cipher": "aes-128-gcm", "password": "sspass"},
            {"id": P["tj"], "name": "Trojan", "kind": "trojan", "host": "127.0.0.1", "port": 17896, "password": "tjpass", "sni": "ferry.test", "skipCertVerify": True},
            {"id": P["httpC"], "name": "HTTP-C", "kind": "http", "host": "127.0.0.1", "port": 17897},
        ],
        "subscriptions": [
            {"id": P["subManual"], "name": "手动订阅", "url": "http://127.0.0.1:17899/sub.yaml", "autoSelect": False},
            {"id": P["subAuto"], "name": "自动订阅", "url": "http://127.0.0.1:17899/sub.yaml", "autoSelect": True},
            {"id": P["subDead"], "name": "拉不到的订阅", "url": "http://127.0.0.1:17898/none.yaml", "autoSelect": True},
        ],
        "chains": [{"id": P["chain"], "name": "两跳", "hops": [{"kind": "proxy", "ref": P["socksAuth"]}, {"kind": "proxy", "ref": P["httpC"]}]}],
        "rules": [
            rule("认不出来的网址", "block", C, "host!!"),
            rule("停用的规则", "block", C, "baidu.com", enabled=False),
            rule("拉不到的订阅", ("subscription", P["subDead"]), C, "wikimedia.org"),
            rule("名字带括号的程序", "block", [proc("my tool (beta), v2")], "example.org"),
            rule("单个 HTTP 代理", ("proxy", P["httpA"]), C, "example.org"),
            rule("带密码 SOCKS5", ("proxy", P["socksAuth"]), C, "example.net"),
            rule("密码错的 SOCKS5", ("proxy", P["socksBad"]), C, "example.edu"),
            rule("Shadowsocks", ("proxy", P["ss"]), C, "iana.org"),
            rule("Trojan", ("proxy", P["tj"]), C, "wikipedia.org"),
            rule("手动订阅", ("subscription", P["subManual"]), C, "cloudflare.com"),
            rule("自动订阅", ("subscription", P["subAuto"]), C, "bing.com"),
            rule("代理链+端口", ("chain", P["chain"]), C, "microsoft.com", "443"),
            rule("通配域名", "block", C, "*.github.com"),
            rule("IP 段", "block", C, "9.9.9.9/32"),
            rule("端口范围", "block", C, "portquiz.net", "8000-9000"),
            rule("不限应用的域名规则", "block", [], "example.com"),
            rule("Chrome 屏蔽", "block", chrome, "example.net"),
            rule("Chrome 走代理", ("proxy", P["httpC"]), chrome, "example.org"),
            rule("UDP 走 SOCKS5", ("proxy", P["socksA"]), [proc("dig")], "208.67.222.222"),
            rule("UDP 遇到 HTTP 代理", ("proxy", P["httpA"]), [proc("nslookup")]),
        ],
        "settings": {"mode": "tun", "mixedPort": 17890, "logLevel": "info", "defaultTarget": {"kind": "direct"}},
    }
    pp = os.path.join(T, "profile.json"); json.dump(profile, open(pp, "w"), ensure_ascii=False)
    yaml, warns = gen(pp)
    if warns.strip(): print("  生成配置时的提醒：\n    " + warns.strip().replace("\n", "\n    "))
    user_profile = os.path.join(HOME, "profile.json")
    if not os.path.exists(user_profile):
        user_profile = os.path.join(T, "empty.json"); open(user_profile, "w").write("{}")
    restore_yaml, _ = gen(user_profile)

    print("== 推送测试规则到后台服务")
    try:
        push(yaml); ok("后台服务接受了测试配置", True)
    except Exception as e:
        body = e.read().decode() if hasattr(e, "read") else str(e)
        ok("后台服务接受了测试配置", False, body[:300]); return
    try:
        time.sleep(4)
        run_cases(P, yaml)
    finally:
        push(restore_yaml)
        time.sleep(2)
        print("== 已恢复成你自己的配置")
        ok("恢复后上网正常", good(curl("https://example.com")))

def group_name(yaml, sub_name):
    for l in yaml.splitlines():
        s = l.strip()
        if s.startswith("- name:") and sub_name in s: return s.split(":", 1)[1].strip().strip('"')

def run_cases(P, yaml):
    print("== 线路类型")
    via("默认直连，不经过任何代理", "https://www.apple.com", [])
    via("单个 HTTP 代理", "https://example.org", ["upA"])
    via("带用户名密码的 SOCKS5", "https://example.net", ["upB"])
    c = curl("https://example.edu", t=6); ok("密码错的 SOCKS5 连不上（没有偷偷直连）", not good(c), f"返回 {c}")
    via("Shadowsocks", "https://www.iana.org", ["upS"])
    via("Trojan", "https://www.wikipedia.org", ["upS"])
    via("代理链（带密码 SOCKS5 → HTTP）", "https://www.microsoft.com", ["upB", "upC"])

    print("== 订阅")
    gm, ga = group_name(yaml, "手动订阅"), group_name(yaml, "自动订阅")
    info = None
    for _ in range(10):
        try:
            info = api("GET", "/proxies/" + urllib.parse.quote(gm))
            if info and len([n for n in info.get("all", []) if n.startswith("节点")]) == 2: break
        except Exception: pass
        time.sleep(1)
    nodes = (info or {}).get("all", [])
    ok("订阅里的节点被导入", sorted(n for n in nodes if n.startswith("节点")) == ["节点A", "节点C"], f"{nodes}")
    api("PUT", "/proxies/" + urllib.parse.quote(gm), {"name": "节点C"})
    via("手动选节点 C，流量走 C", "https://www.cloudflare.com", ["upC"])
    api("PUT", "/proxies/" + urllib.parse.quote(gm), {"name": "节点A"})
    via("改选节点 A，流量走 A", "https://www.cloudflare.com", ["upA"])
    before = {u: hits(u) for u in ("upA", "upC")}
    c = curl("https://www.bing.com"); time.sleep(0.6)
    used = [u for u in before if hits(u) > before[u]]
    ok("自动选节点的订阅能用", good(c) and len(used) >= 1, f"返回 {c}，经过 {used}")

    c = curl("https://www.wikimedia.org", t=6)
    ok("订阅一个节点都没拉到时，流量被挡住而不是漏成直连", not good(c), f"返回 {c}")

    print("== 细粒度规则")
    via("网址填错的规则整条不生效，没有被放大成屏蔽整个 curl", "https://www.apple.com", [])
    odd = os.path.join(T, "my tool (beta), v2")
    subprocess.run(["cc", "-o", odd, os.path.join(ROOT, "test/httpget.c")], check=True)
    ok("名字里带括号和逗号的程序，规则照样命中", subprocess.run([odd, "example.org"]).returncode != 0)
    ok("同一个程序访问别的网站不受影响", subprocess.run([odd, "www.apple.com"]).returncode == 0)
    blocked("通配域名 *.github.com：子域名被屏蔽", "https://api.github.com")
    blocked("通配域名 *.github.com：github.com 本身也算在内", "https://github.com")
    via("通配域名之外的网站不受影响", "https://gitlab.com", [])
    blocked("IP 段 9.9.9.9/32 被屏蔽", "https://9.9.9.9", "-k")
    via("IP 段之外的地址不受影响", "https://1.1.1.1", [], "-k")
    blocked("端口范围 8000-9000：8080 被屏蔽", "http://portquiz.net:8080")
    via("端口范围之外：80 不受影响", "http://portquiz.net", [])
    via("只限 443 端口的规则：80 端口不走代理链", "http://www.microsoft.com", [])
    blocked("不限应用的域名规则：curl 被屏蔽", "https://example.com")
    r = subprocess.run([sys.executable, "-c",
                        "import urllib.request;urllib.request.urlopen('https://example.com',timeout=6)"], capture_output=True)
    ok("不限应用的域名规则：换个程序（python）也被屏蔽", r.returncode != 0)
    via("停用的规则不生效", "https://www.baidu.com", [])

    print("== 按 .app 分流（Chrome，联网的是它的子进程）")
    chrome = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
    if os.path.exists(chrome):
        def dom(url):
            d = tempfile.mkdtemp(prefix="ferry-chrome-")
            try:
                r = subprocess.run([chrome, "--headless=new", "--disable-gpu", "--no-first-run", "--disable-quic",
                                    f"--user-data-dir={d}", "--dump-dom", url], capture_output=True, text=True, timeout=40)
                return r.stdout
            except subprocess.TimeoutExpired:
                return ""
            finally:
                shutil.rmtree(d, ignore_errors=True)
        b = hits("upC"); html = dom("https://example.org"); time.sleep(0.6)
        ok("Chrome 访问 example.org 走了给它指定的代理", "Example Domain" in html and hits("upC") > b, f"代理 C 新增 {hits('upC') - b} 条连接")
        html = dom("https://example.net")
        ok("Chrome 访问 example.net 被屏蔽", "Example Domain" not in html)
        via("同一时间 curl 访问 example.org 仍走它自己的线路", "https://example.org", ["upA"])
    else:
        print("  （没装 Chrome，跳过）")

    print("== UDP")
    # 5353 端口的 DNS 不会被 Ferry 的 DNS 接管拦下，是一条普通的 UDP 往返
    b = udp_hits("upA")
    r = subprocess.run(["dig", "+short", "+time=4", "+tries=2", "example.com", "@208.67.222.222", "-p", "5353"], capture_output=True, text=True)
    time.sleep(0.6)
    out = r.stdout.strip()
    ok("UDP 经 SOCKS5 代理转发，并收到回包", udp_hits("upA") > b and out[:1].isdigit(), out.replace("\n", " ")[:50])
    b = {u: hits(u) for u in ALL_UPS}
    r = subprocess.run(["nslookup", "-port=5353", "-timeout=3", "-retry=0", "example.com", "208.67.222.222"], capture_output=True, text=True)
    ok("线路带不了 UDP（HTTP 代理）时，UDP 被挡住而不是漏成直连", "Name:" not in r.stdout, (r.stdout.strip().splitlines() or [""])[-1][:60])
    r = subprocess.run(["dig", "+short", "+time=3", "+tries=1", "example.com", "@8.8.4.4"], capture_output=True, text=True)
    ok("发往外部 DNS 的查询被 Ferry 接住并回答", r.returncode == 0 and r.stdout.strip() != "", r.stdout.strip().replace("\n", " ")[:40])

if __name__ == "__main__":
    crashed = False
    try:
        main()
    except BaseException:
        crashed = True
        raise
    finally:
        cleanup()
        print(f"\n== 结果：通过 {PASS} 项，失败 {FAIL} 项    临时文件：{T}")
        if not crashed:
            sys.exit(1 if FAIL else 0)
