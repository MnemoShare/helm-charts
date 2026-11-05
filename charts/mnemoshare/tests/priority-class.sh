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
contract="$chart/tests/contracts/migration-operation/v1/contract.json"
digest=sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
operation=(
  "${core[@]}"
  --set formatMigrations.mode=operator --set network.trustedProxyCIDRs=none
  --set migrationOperation.enabled=true --set migrationOperation.phase=plan
  --set migrationOperation.contractFingerprint="$(jq -er .fingerprint "$contract")"
  --set migrationOperation.operationId=ci-op
  --set migrationOperation.targetImage.repository=mnemoshare/mnemoshare
  --set migrationOperation.targetImage.digest="$digest"
  --set migrationOperation.transport.existingClaim=ci-migration
  --set migrationOperation.planDigest=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
  --set migrationOperation.verifiedPlanDigest=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
)
all=(
  "${core[@]}"
  --set sftpGateway.enabled=true --set sftpGateway.hostKey.existingSecret=hk
  --set mcp.enabled=true --set mcp.apiKey.key=mcp_test --set ices.enabled=true
  --set emailGateway.enabled=true --set inboundGateway.enabled=true --set inboundGateway.relayHost=postfix:25
  --set redis.mode=inCluster --set redis.password=x --set clamav.enabled=true --set stepCA.mode=inCluster
  --set richMedia.url=http://rm:8080 --set dlp.tikaUrl=http://tika:9998 --set dlp.presidioUrl=http://pres:3000
  --set workflowWorker.enabled=true
  --set image.tag=0.23.0 --set sandbox.enabled=true --set sandbox.runner.replicas=1 --set sandbox.runner.tls.issuerRef.name=issuer
  --set sandbox.runner.egress.kubernetesApiTargets[0].cidr=10.96.0.1/32
  --set sandbox.runner.egress.kubernetesApiTargets[0].port=443
)
fail() { echo "priority-class: $*" >&2; exit 1; }

# check <label> <expected global> <expected override as suffix=name,...> <helm args...>
# Renders with the base array named by $profile (default: all) and fails when a pod template's
# priorityClassName differs from its expectation. An override of "suffix=" expects none; a trailing * matches anywhere in the name.
profile=all
minpods=10
check() {
  local label=$1 want=$2 over=$3; shift 3
  local baseargs
  eval "baseargs=(\"\${$profile[@]}\")"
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
    expect = next((v for k, v in over.items() if (k[:-1] in name if k.endswith("*") else name.endswith(k))), want)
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
check "format migration hook jobs (mode disabled renders the fence job)" nonprod-low "" \
  --set priorityClassName=nonprod-low --set formatMigrations.mode=disabled
check "dash on a component renders none despite the global" nonprod-low "-ices=,-mcp=" \
  --set priorityClassName=nonprod-low --set ices.priorityClassName=- --set mcp.priorityClassName=-

# Every template that declares containers must set the class, or a pod silently escapes it.
# Comments are stripped first so a commented-out call cannot satisfy the guard.
# _keyguard.tpl only defines a fragment that other pod templates include; those are covered above.
exempt=(_keyguard.tpl)
guard=$(cat <<'PY'
import re, sys
s = open(sys.argv[1]).read()
s = re.sub(r"\{\{-?\s*/\*.*?\*/\s*-?\}\}", "", s, flags=re.S)
s = "\n".join(l for l in s.split("\n") if not l.lstrip().startswith("#"))
if re.search(r"^\s*containers:", s, re.M) and 'include "mnemoshare.priorityClassName"' not in s:
    sys.exit(1)
PY
)
for f in "$chart"/templates/*; do
  name=$(basename "$f")
  [[ " ${exempt[*]} " == *" $name "* ]] && continue
  python3 -c "$guard" "$f" || fail "$name declares containers but never sets priorityClassName"
done

helm template t "$chart" "${all[@]}" --set priorityClassName=- >/dev/null 2>"${TMPDIR:-/tmp}/pc-global-dash.$$" && fail "global '-' rendered"
grep -Fq "priorityClassName: '-' is only valid on a component; leave the global empty for no class" "${TMPDIR:-/tmp}/pc-global-dash.$$" \
  || { cat "${TMPDIR:-/tmp}/pc-global-dash.$$" >&2; rm -f "${TMPDIR:-/tmp}/pc-global-dash.$$"; fail "global '-' error message"; }
rm -f "${TMPDIR:-/tmp}/pc-global-dash.$$"

# Each component's own value reaches its own pods (the global one goes to the API pod only).
own=(
  --set priorityClassName=global-class
  --set clamav.priorityClassName=clamav-class --set stepCA.priorityClassName=stepca-class
  --set redis.priorityClassName=redis-class --set emailGateway.priorityClassName=email-class
  --set inboundGateway.priorityClassName=inbound-class --set ices.priorityClassName=ices-class
  --set mcp.priorityClassName=mcp-class --set sftpGateway.priorityClassName=sftp-class
  --set sandbox.runner.priorityClassName=runner-class --set workflowWorker.priorityClassName=worker-class
)
ownwant="-clamav=clamav-class,-step-ca=stepca-class,-redis=redis-class,-email-gateway=email-class,-inbound-gateway=inbound-class,-ices=ices-class,-mcp=mcp-class,-sftp-gateway=sftp-class,-sandbox-runner=runner-class,-worker=worker-class"
own+=(--set formatMigrations.priorityClassName=fm-class)
ownwant="$ownwant,-format-migration=fm-class,-format-migration-cleanup=fm-class"
check "every component's own value (worker Deployment)" global-class "$ownwant" "${own[@]}"
check "every component's own value (worker StatefulSet)" global-class "$ownwant" "${own[@]}" --set workflowWorker.persistence.enabled=true

schema_rejects() {
  local out
  out=$(helm template t "$chart" "${core[@]}" --set "$1=5" 2>&1 || true)
  grep -Fq 'priorityClassName: Invalid type. Expected: string, given: integer' <<<"$out" || fail "schema accepts a non-string $1"
}
for key in priorityClassName workflowWorker.priorityClassName ices.priorityClassName sftpGateway.priorityClassName mcp.priorityClassName \
  emailGateway.priorityClassName clamav.priorityClassName stepCA.priorityClassName redis.priorityClassName inboundGateway.priorityClassName \
  formatMigrations.priorityClassName migrationOperation.priorityClassName sandbox.runner.priorityClassName; do
  schema_rejects "$key"
done

check "format migration jobs opt out with a dash" nonprod-low "-format-migration=,-format-migration-cleanup=" \
  --set priorityClassName=nonprod-low --set formatMigrations.priorityClassName=-
check "format migration jobs own class" nonprod-low "-format-migration=fm-class,-format-migration-cleanup=fm-class" \
  --set priorityClassName=nonprod-low --set formatMigrations.priorityClassName=fm-class
check "mode fence job opts out with a dash" nonprod-low "-mode-fence=,-format-migration-cleanup=" \
  --set priorityClassName=nonprod-low --set formatMigrations.mode=disabled --set formatMigrations.priorityClassName=-

profile=operation
minpods=2
check "migration operation job" nonprod-low "" --set priorityClassName=nonprod-low
check "migration operation job own value" global-class "-migration-plan*=op-class" \
  --set priorityClassName=global-class --set migrationOperation.priorityClassName=op-class
check "migration operation job opts out with a dash" nonprod-low "-migration-plan*=" \
  --set priorityClassName=nonprod-low --set migrationOperation.priorityClassName=-
echo "priority-class: ok"
