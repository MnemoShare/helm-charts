#!/usr/bin/env bash
# ingress.unloggedPaths: a second Ingress that serves the listed paths like the main one, with access logging off.
set -euo pipefail

chart=${1:-charts/mnemoshare}
base=(
  --set customerId=ci-test
  --set mongodb.external.enabled=true --set mongodb.external.uri=mongodb://t:t@l:27017/t
  --set s3.bucket=b --set s3.accessKey=k --set s3.secretKey=s
  --set-string jwt.ecPrivateKey=ec --set encryption.key=test-encryption-key-exactly-32by
  --set license.key=lk --set appUrl=https://t.example.com --set redis.mode=inCluster --set redis.password=x
  --set network.trustedProxyCIDRs=10.1.0.0/16
)
paths=(--set 'ingress.unloggedPaths={/one,/two/three}')
fail() { echo "ingress-unlogged-paths: $*" >&2; exit 1; }

# check <label> <nginx|edge|none> <extra helm args...>
check() {
  local label=$1 want=$2; shift 2
  local out
  out=$(helm template t "$chart" "${base[@]}" "$@") || fail "$label: helm template failed"
  printf '%s\n' "$out" | python3 -c '
import sys, yaml
want = sys.argv[1]
ing = {d["metadata"]["name"]: d for d in yaml.safe_load_all(sys.stdin) if d and d["kind"] == "Ingress"}
extra = [n for n in ing if n.endswith("-unlogged")]
if want == "none":
    assert not extra, "unexpected Ingress " + str(extra)
    sys.exit()
assert len(extra) == 1, "expected one unlogged Ingress, got " + str(extra)
new, main = ing[extra[0]], ing[extra[0][:-len("-unlogged")]]
off = {"nginx": "nginx.ingress.kubernetes.io/enable-access-log",
       "edge": "traefik.ingress.kubernetes.io/router.observability.accesslogs"}[want]
ann, main_ann = dict(new["metadata"]["annotations"]), main["metadata"].get("annotations") or {}
assert ann.pop(off, None) == "false", "access log is not off"
assert off not in main_ann, "the main Ingress lost its access log"
kept = {k: v for k, v in main_ann.items() if "cert-manager.io/" not in k}
assert ann == kept, "annotations differ: %s != %s" % (ann, kept)
for f in ("ingressClassName", "tls"):
    assert new["spec"].get(f) == main["spec"].get(f), f + " differs"
def rules(d): return [(r["host"], [(p["path"], p["pathType"], p["backend"]) for p in r["http"]["paths"]]) for r in d["spec"]["rules"]]
backend = rules(main)[0][1][0][2]
assert rules(new) == [(h, [(p, "Prefix", backend) for p in ("/one", "/two/three")]) for h, _ in rules(main)], "rules differ"
' "$want" || fail "$label"
}

check "default renders nothing" none
check "ingress disabled" none "${paths[@]}" --set ingress.enabled=false
check "nginx" nginx "${paths[@]}"
check "nginx, extra annotation is kept" nginx "${paths[@]}" --set-string 'ingress.annotations.nginx\.ingress\.kubernetes\.io/whitelist-source-range=10.0.0.0/8'
check "edge" edge "${paths[@]}" --set ingress.controller=edge
check "two hosts" edge "${paths[@]}" --set ingress.controller=edge \
  --set 'ingress.hosts[0].host=a.example.com' --set 'ingress.hosts[0].paths[0].path=/' --set 'ingress.hosts[0].paths[0].pathType=Prefix' \
  --set 'ingress.hosts[1].host=b.example.com' --set 'ingress.hosts[1].paths[0].path=/' --set 'ingress.hosts[1].paths[0].pathType=Prefix'
for bad in / one /one/ '/a b' '/a;b' ''; do
  if out=$(helm template t "$chart" "${base[@]}" --set-string "ingress.unloggedPaths[0]=$bad" 2>&1); then fail "accepted the path '$bad'"; fi
  [[ $out == *"ingress.unloggedPaths entries must be"* ]] || fail "'$bad' failed for another reason: $out"
done
echo "ingress-unlogged-paths: ok"
