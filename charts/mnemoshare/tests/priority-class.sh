#!/usr/bin/env bash
# priorityClassName reaches every pod template the chart renders, per-component values win over
# the global one, and nothing renders it when both are empty.
set -euo pipefail

chart=${1:-charts/mnemoshare}
core=(
  --set customerId=ci-test
  --set image.digest=sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
  --set cors.allowedOrigins=https://ci.example.com
  --set mongodb.external.enabled=true --set mongodb.external.uri=mongodb://t:t@localhost:27017/t
  --set s3.bucket=b --set s3.accessKey=k --set s3.secretKey=s
  --set-string jwt.ecPrivateKey=ec --set encryption.key=test-encryption-key-exactly-32by
  --set license.key=lk --set appUrl=https://t.example.com --set ingress.enabled=false
)
quick=(
  "${core[@]}"
  -f "$chart/values-quickstart.yaml" --set quickstart.enabled=true
)
all=(
  "${core[@]}"
  --set sftpGateway.enabled=true --set sftpGateway.hostKey.existingSecret=hk
  --set mcp.enabled=true --set mcp.apiKey.key=mcp_test --set ices.enabled=true
  --set emailGateway.enabled=true --set inboundGateway.enabled=true --set inboundGateway.relayHost=postfix:25
  --set redis.mode=inCluster --set redis.password=x --set clamav.enabled=true --set stepCA.mode=inCluster
  --set richMedia.url=http://rm:8080 --set dlp.tikaUrl=http://tika:9998 --set dlp.presidioUrl=http://pres:3000
  --set workflowWorker.enabled=true
  --set sandbox.enabled=true --set sandbox.runner.replicas=1 --set sandbox.runner.tls.issuerRef.name=issuer
  --set sandbox.runner.egress.kubernetesApiTargets[0].cidr=10.96.0.1/32
  --set sandbox.runner.egress.kubernetesApiTargets[0].port=443
)
fail() { echo "priority-class: $*" >&2; exit 1; }

# check <label> <expected global> <expected override as suffix=name,...> <helm args...>
# Renders with the base array named by $profile (default: all) and fails when a pod template's
# priorityClassName differs from its expectation. An override of "suffix=" expects none.
profile=all
minpods=10
check() {
  local label=$1 want=$2 over=$3; shift 3
  local -n baseargs=$profile
  helm template t "$chart" "${baseargs[@]}" "$@" | python3 -c '
import sys, yaml
want, over = sys.argv[1], dict(p.split("=") for p in sys.argv[2].split(",") if p)
kinds = {"Deployment", "StatefulSet", "DaemonSet", "Job", "CronJob"}
pods = 0
for d in yaml.safe_load_all(sys.stdin):
    if not d or d["kind"] not in kinds:
        continue
    spec = d["spec"]
    if d["kind"] == "CronJob":
        spec = spec["jobTemplate"]["spec"]
    pod = spec["template"]["spec"]
    pods += 1
    name = d["metadata"]["name"]
    expect = next((v for k, v in over.items() if name.endswith(k)), want)
    got = pod.get("priorityClassName")
    assert got == (expect or None), f"{name}: priorityClassName {got!r}, want {expect!r}"
assert pods >= int(sys.argv[3]), f"only {pods} pod templates rendered"
' "$want" "$over" "$minpods" || fail "$label"
}

check "unset renders no priorityClassName" "" ""
check "global reaches every pod template" nonprod-low "" --set priorityClassName=nonprod-low
check "component value wins over global" nonprod-low "-ices=ices-class,-redis=redis-class" \
  --set priorityClassName=nonprod-low --set ices.priorityClassName=ices-class --set redis.priorityClassName=redis-class
check "component value without global" "" "-mcp=mcp-class" --set mcp.priorityClassName=mcp-class
check "sandbox runner and sftp gateway overrides" nonprod-low "-sftp-gateway=sftp-class,-sandbox-runner=runner-class" \
  --set priorityClassName=nonprod-low --set sftpGateway.priorityClassName=sftp-class --set sandbox.runner.priorityClassName=runner-class
check "worker statefulset" nonprod-low "" --set priorityClassName=nonprod-low --set workflowWorker.persistence.enabled=true
check "dash on a component renders none despite the global" nonprod-low "-ices=,-mcp=" \
  --set priorityClassName=nonprod-low --set ices.priorityClassName=- --set mcp.priorityClassName=-

# Every template that declares containers must set the class, or a pod silently escapes it.
# _keyguard.tpl only defines a fragment that other pod templates include; those are covered above.
exempt=(_keyguard.tpl)
for f in "$chart"/templates/*; do
  name=$(basename "$f")
  grep -Eq '^[[:space:]]*containers:' "$f" || continue
  [[ " ${exempt[*]} " == *" $name "* ]] && continue
  grep -q 'include "mnemoshare.priorityClassName"' "$f" || fail "$name declares containers but never sets priorityClassName"
done

profile=quick
minpods=4
check "quickstart pods" nonprod-low "" --set priorityClassName=nonprod-low
check "quickstart pods unset" "" ""
echo "priority-class: ok"
