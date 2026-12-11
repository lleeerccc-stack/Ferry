#!/bin/bash
# Ferry 开发自检：编译打包，再用 mihomo 内核做不需要管理员权限的实测。
# 用法：cd ~/Documents/Ferry && ./scripts/dev-test.sh
# 结果同时写到 test/report.txt
cd "$(dirname "$0")/.."
mkdir -p test
exec > >(tee test/report.txt) 2>&1

PASS=0; FAIL=0
ok()  { echo "  ✅ $*"; PASS=$((PASS+1)); }
bad() { echo "  ❌ $*"; FAIL=$((FAIL+1)); }

echo "== 环境"
sw_vers; uname -m; date
if ! xcrun --find swift >/dev/null 2>&1; then
  echo "缺少 Swift 编译器：请先在终端运行  xcode-select --install  ，装好后再运行本脚本。"
  exit 1
fi
swift --version 2>&1 | head -1

echo; echo "== 编译打包"
if ! bash scripts/build.sh; then echo "BUILD FAILED"; exit 1; fi
BIN="$PWD/dist/Ferry.app/Contents/MacOS/Ferry"
CORE="$PWD/dist/Ferry.app/Contents/Resources/mihomo"
"$CORE" -v

T=$(mktemp -d /tmp/ferry-test.XXXX)
cleanup() { [ -n "${FE:-}" ] && kill $FE 2>/dev/null; [ -n "${UP:-}" ] && kill $UP 2>/dev/null; [ -n "${UP2:-}" ] && kill $UP2 2>/dev/null; }
trap cleanup EXIT

echo; echo "== 测试 1：内核校验示例配置（TUN、订阅、三跳代理链、组合规则）"
"$BIN" --print-config test/sample-profile.json > "$T/sample.yaml" 2> "$T/warn.txt"
sed 's/^/  /' "$T/warn.txt"
if "$CORE" -t -d "$T/t1" -f "$T/sample.yaml" > "$T/t1.log" 2>&1; then ok "示例配置被内核接受"
else bad "示例配置被内核拒绝："; sed 's/^/     /' "$T/t1.log" | tail -5; fi

echo; echo "== 测试 2：热加载 + 按进程分流 + 代理链（本地端口模式，不需要管理员权限）"
# 上游测试代理：普通 mihomo，全部直连，用来充当代理链的两跳
mkdir -p "$T/up"
cat > "$T/up/config.yaml" <<EOF
mixed-port: 17893
log-level: info
mode: rule
rules:
  - MATCH,DIRECT
EOF
"$CORE" -d "$T/up" -f "$T/up/config.yaml" > "$T/up.log" 2>&1 & UP=$!
# 第二跳必须是另一个独立的代理：两跳指向同一个进程时，它会自己连自己，被内核的防回环保护拒绝
mkdir -p "$T/up2"
sed 's/17893/17894/' "$T/up/config.yaml" > "$T/up2/config.yaml"
"$CORE" -d "$T/up2" -f "$T/up2/config.yaml" > "$T/up2.log" 2>&1 & UP2=$!
# Ferry 核心：先用“停止状态”的空闲配置启动，再用和 App 相同的代码热加载规则
mkdir -p "$T/fe"
"$BIN" --print-idle-config > "$T/fe/config.yaml"
"$CORE" -d "$T/fe" -f "$T/fe/config.yaml" > "$T/fe.log" 2>&1 & FE=$!
sleep 2
if "$BIN" --apply test/live-profile.json; then ok "热加载配置成功"; else bad "热加载配置失败"; fi
sleep 1
MP=$(curl -s --noproxy '*' -H "Authorization: Bearer selftest" http://127.0.0.1:39198/configs | python3 -c 'import json,sys;print(json.load(sys.stdin).get("mixed-port"))' 2>/dev/null)
[ "$MP" = "17891" ] && ok "核心已切换到运行配置（端口 17891）" || bad "核心端口不对：$MP"

c() { curl -s -o /dev/null -w "%{http_code}" --max-time 15 -x http://127.0.0.1:17891 "$1"; }
r=$(c https://example.com);   [[ ! "$r" =~ ^[23] ]] && ok "curl → example.com 被规则屏蔽（$r）" || bad "curl → example.com 没被屏蔽（$r）"
r=$(c https://example.org);   [[ "$r" =~ ^[23] ]] && ok "curl → example.org 走默认直连（$r）" || bad "curl → example.org 失败（$r）"
r=$(c https://www.apple.com); [[ "$r" =~ ^[23] ]] && ok "curl → apple.com 没有误中 Safari 的规则（$r）" || bad "curl → apple.com 失败（$r）"
r=$(c https://example.net);   [[ "$r" =~ ^[23] ]] && ok "curl → example.net 通过代理链访问成功（$r）" || bad "curl → example.net 失败（$r）"
sleep 1

echo; echo "  -- Ferry 核心日志（命中情况）"
grep -E "example\.(com|org|net)|apple\.com" "$T/fe.log" | sed -E 's/^.*level=[a-z]+ msg=//' | sed 's/^/     /' | head -12
grep -q "(curl)" "$T/fe.log" && ok "核心识别出了进程名 curl" || bad "核心没有识别出进程名"
grep -E "example\.net" "$T/fe.log" | grep -q "测试链" && ok "example.net 命中了代理链规则" || bad "example.net 没有命中代理链规则"
grep -q "127.0.0.1:17894" "$T/up.log" && ok "第一跳收到了去往第二跳的连接" || bad "第一跳没有收到连接"
grep -q "example.net" "$T/up2.log" && ok "第二跳收到了 example.net 的请求（整条链路生效）" || bad "第二跳没有收到 example.net 的请求"

echo; echo "== 结果：通过 $PASS 项，失败 $FAIL 项"
echo "临时文件：$T"
echo; echo "== 打开 Ferry 看界面（不会请求密码，除非点「开始接管」）"
[ -n "${FERRY_NO_OPEN:-}" ] || open dist/Ferry.app
[ "$FAIL" -eq 0 ]   # 有失败项时脚本以非 0 退出
