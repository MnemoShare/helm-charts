#!/usr/bin/env bash
# The mail-evaluating components (api, workflow-worker, ices, inbound-gateway) keep an egress rule to
# the public internet on TCP 443 (RDAP domain lookups: data.iana.org and registry servers; see EGRESS.md).
set -euo pipefail

chart=${1:-charts/mnemoshare}
base=(
  --set customerId=ci-test
  --set mongodb.external.enabled=true --set mongodb.external.uri=mongodb://t:t@l:27017/t
  --set s3.bucket=b --set s3.accessKey=k --set s3.secretKey=s
  --set-string jwt.ecPrivateKey=ec --set encryption.key=test-encryption-key-exactly-32by
  --set license.key=lk --set appUrl=https://t.example.com --set ingress.enabled=false
  --set redis.mode=inCluster --set redis.password=x
  --set workflowWorker.enabled=true --set ices.enabled=true
  --set inboundGateway.enabled=true --set inboundGateway.relayHost=postfix:25
)
# Pinning the S3 and license-server CIDRs and turning off OAuth removes the other public 443 rules, so what remains
# is the customer-egress rule (and ices' Gmail/Pub-Sub rule).
isolated=(--set networkPolicy.s3.cidr=203.0.113.0/24 --set networkPolicy.licenseServer.cidr=203.0.113.0/24 --set networkPolicy.oauth.enabled=false)
fail() { echo "public-443-egress: $*" >&2; exit 1; }

# check <label> <components that must have public 443> <extra helm args...>
check() {
  local label=$1 want=$2; shift 2
  local out
  out=$(helm template t "$chart" "${base[@]}" "$@") || fail "$label: helm template failed"
  printf '%s\n' "$out" | python3 -c '
import sys, yaml
want = sys.argv[1].split(",")
public = set()
for d in yaml.safe_load_all(sys.stdin):
    if not d or d["kind"] != "NetworkPolicy":
        continue
    comp = d["spec"]["podSelector"].get("matchLabels", {}).get("app.kubernetes.io/component")
    for r in d["spec"].get("egress") or []:
        tcp443 = any(p.get("port") == 443 and p.get("protocol", "TCP") == "TCP" for p in r.get("ports") or [])
        anywhere = any(t.get("ipBlock", {}).get("cidr") == "0.0.0.0/0" for t in r.get("to") or [])
        if tcp443 and anywhere:
            public.add(comp)
missing = [c for c in want if c not in public]
assert not missing, "no public TCP 443 egress rule for: " + ", ".join(missing)
' "$want" || fail "$label"
}
all=api,workflow-worker,ices,inbound-gateway
check "defaults" "$all"
check "s3 and license server pinned, oauth off" "$all" "${isolated[@]}"
echo "public-443-egress: ok"
