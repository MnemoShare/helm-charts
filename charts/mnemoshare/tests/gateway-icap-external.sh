#!/usr/bin/env bash
# The mail gateways are the only antivirus point for mail: with an external ClamAV they must
# take its URL and the API's ICAP_REQUIRED unless their own icap values are set.
set -euo pipefail

chart=${1:-charts/mnemoshare}
base=(
  --set customerId=ci-test
  --set mongodb.external.uri=mongodb://t:t@l:27017/t
  --set s3.bucket=b --set s3.accessKey=k --set s3.secretKey=s
  --set-string jwt.ecPrivateKey=ec --set encryption.key=test-encryption-key-exactly-32by
  --set license.key=lk --set appUrl=https://t.example.com
  --set network.trustedProxyCIDRs=10.0.0.0/8
  --set redis.mode=inCluster --set redis.password=x
  --set emailGateway.enabled=true --set inboundGateway.enabled=true --set inboundGateway.relayHost=p:25
)
fail() { echo "gateway-icap-external: $*" >&2; exit 1; }

# check <label> <expected-json> <helm args...>: expected is {"email":{..},"inbound":{..}}
# holding the ICAP_* env each gateway must render ({} = none); "api" is the API's ICAP_REQUIRED.
check() {
  local label=$1 want=$2; shift 2
  helm template t "$chart" "${base[@]}" "$@" | python3 -c '
import sys, yaml, json
want = json.loads(sys.argv[1])
docs = [d for d in yaml.safe_load_all(sys.stdin) if d]
def env(suffix):
    for d in docs:
        if d["kind"] == "Deployment" and d["metadata"]["name"].endswith(suffix):
            c = d["spec"]["template"]["spec"]["containers"][0]
            return {e["name"]: e.get("value") for e in c["env"] if e["name"].startswith("ICAP_")}
    raise SystemExit("no deployment " + suffix)
got = {"email": env("-email-gateway"), "inbound": env("-inbound-gateway")}
api = env("-mnemoshare").get("ICAP_REQUIRED")
for k, v in want.items():
    if v.get("ICAP_REQUIRED") == "@api":
        v["ICAP_REQUIRED"] = api
    for name, val in v.items():
        if val is None:
            assert name not in got[k], k + " renders " + name
            continue
        assert got[k].get(name) == val, f"{k} {name}: got {got[k].get(name)!r}, want {val!r}"
    if not v:
        assert "ICAP_URL" not in got[k], k + " renders ICAP_URL"
' "$want" || fail "$label"
}

ext='icap://av.example.com:1344'
fb="{\"ICAP_URL\":\"$ext\",\"ICAP_SERVICE\":\"avscan\",\"ICAP_REQUIRED\":\"@api\"}"
check "external fallback, required unset" "{\"email\":$fb,\"inbound\":$fb}" \
  --set clamav.mode=external --set clamav.external.url=$ext
check "external fallback follows API required=true" \
  "{\"email\":{\"ICAP_URL\":\"$ext\",\"ICAP_REQUIRED\":\"true\"},\"inbound\":{\"ICAP_URL\":\"$ext\",\"ICAP_REQUIRED\":\"true\"}}" \
  --set clamav.mode=external --set clamav.external.url=$ext --set clamav.external.required=true
check "external fallback uses external service name" \
  "{\"email\":{\"ICAP_SERVICE\":\"custom\"},\"inbound\":{\"ICAP_SERVICE\":\"custom\"}}" \
  --set clamav.mode=external --set clamav.external.url=$ext --set clamav.external.service=custom
check "external fallback emits the API's required string verbatim" \
  "{\"email\":{\"ICAP_REQUIRED\":\"yes\"},\"inbound\":{\"ICAP_REQUIRED\":\"yes\"}}" \
  --set clamav.mode=external --set clamav.external.url=$ext --set-string clamav.external.required=yes
check "gateway's own required=true wins over the API's false" \
  "{\"email\":{\"ICAP_URL\":\"$ext\",\"ICAP_REQUIRED\":\"true\"},\"inbound\":{\"ICAP_REQUIRED\":\"false\"}}" \
  --set clamav.mode=external --set clamav.external.url=$ext --set emailGateway.icap.required=true
check "inbound gateway's own required=true wins over the API's false" \
  "{\"email\":{\"ICAP_REQUIRED\":\"false\"},\"inbound\":{\"ICAP_URL\":\"$ext\",\"ICAP_REQUIRED\":\"true\"}}" \
  --set clamav.mode=external --set clamav.external.url=$ext --set inboundGateway.icap.required=true
nourl='{"email":{"ICAP_URL":null,"ICAP_SERVICE":"avscan","ICAP_REQUIRED":"false"},"inbound":{"ICAP_URL":null,"ICAP_SERVICE":null,"ICAP_REQUIRED":"false"}}'
check "external, required=true, no url: gateway env as before" "$nourl" \
  --set clamav.mode=external --set clamav.external.required=true
check "legacy toggle, required=true, no url: gateway env as before" "$nourl" \
  --set clamav.external.enabled=true --set clamav.external.required=true --set clamav.external.service=custom
check "whitespace-only external url is no url" "$nourl" \
  --set clamav.mode=external --set-string clamav.external.url=' ' --set clamav.external.required=true
check "gateway's own truthy required is kept" \
  "{\"email\":{\"ICAP_URL\":\"$ext\",\"ICAP_REQUIRED\":\"1\"},\"inbound\":{\"ICAP_URL\":\"$ext\",\"ICAP_REQUIRED\":\"yes\"}}" \
  --set clamav.mode=external --set clamav.external.url=$ext --set emailGateway.icap.required=1 --set-string inboundGateway.icap.required=yes
falsy="{\"email\":{\"ICAP_REQUIRED\":\"true\"},\"inbound\":{\"ICAP_REQUIRED\":\"true\"}}"
check "gateway's own 0 / False takes the API's required" "$falsy" \
  --set clamav.mode=external --set clamav.external.url=$ext --set clamav.external.required=true \
  --set emailGateway.icap.required=0 --set-string inboundGateway.icap.required=' False'
check "gateway's own empty / null required takes the API's required" "$falsy" \
  --set clamav.mode=external --set clamav.external.url=$ext --set clamav.external.required=true \
  --set-string emailGateway.icap.required= --set inboundGateway.icap.required=null
check "falsy own required, gateways swapped" "$falsy" \
  --set clamav.mode=external --set clamav.external.url=$ext --set clamav.external.required=true \
  --set inboundGateway.icap.required=0 --set-string emailGateway.icap.required=' False'
check "empty / null own required, gateways swapped" "$falsy" \
  --set clamav.mode=external --set clamav.external.url=$ext --set clamav.external.required=true \
  --set-string inboundGateway.icap.required= --set emailGateway.icap.required=null
check "legacy external.enabled toggle" "{\"email\":$fb,\"inbound\":$fb}" \
  --set clamav.external.enabled=true --set clamav.external.url=$ext
check "explicit gateway urls win" \
  '{"email":{"ICAP_URL":"icap://e:1344/s","ICAP_REQUIRED":"false"},"inbound":{"ICAP_URL":"icap://i:1344/s","ICAP_REQUIRED":"false"}}' \
  --set clamav.mode=external --set clamav.external.url=$ext --set clamav.external.required=true \
  --set emailGateway.icap.url=icap://e:1344/s --set inboundGateway.icap.url=icap://i:1344/s
check "explicit email url wins in inCluster mode" \
  '{"email":{"ICAP_URL":"icap://e:1344/s"},"inbound":{"ICAP_URL":"icap://e:1344/s"}}' \
  --set clamav.mode=inCluster --set emailGateway.icap.url=icap://e:1344/s
check "email gateway's own service is kept outside the fallback" \
  '{"email":{"ICAP_SERVICE":"x"},"inbound":{"ICAP_SERVICE":null}}' \
  --set clamav.mode=inCluster --set emailGateway.icap.service=x
check "inCluster keeps the chart scanner" \
  '{"email":{"ICAP_URL":"icap://t-mnemoshare-clamav:1344/avscan"},"inbound":{"ICAP_URL":"icap://t-mnemoshare-clamav:1344/avscan"}}' \
  --set clamav.mode=inCluster
check "disabled renders no ICAP_URL" '{"email":{},"inbound":{}}'

# gateways off: no gateway workload and no ICAP_URL anywhere
out=$(helm template t "$chart" "${base[@]}" --set clamav.mode=external --set clamav.external.url=$ext \
  --set emailGateway.enabled=false --set inboundGateway.enabled=false)
! grep -q 'name: ICAP_URL' <<<"$out" || fail "gateways disabled still render ICAP_URL"
echo "gateway-icap-external: ok"
