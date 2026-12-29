# MnemoShare Helm Chart

HIPAA-compliant secure file transfer system with knowledge-based authentication.

## Features

- 🔒 **HIPAA Compliant** - Built for healthcare and financial data
- 🔐 **Knowledge-Based Authentication** - Dynamic questionnaire validation
- 🔑 **Multi-Factor Authentication** - TOTP-based 2FA
- 🔏 **Hardware mTLS** - Enterprise+ hardware key authentication
- 🛡️ **HSM Support** - FIPS 140-2/140-3 compliant key protection (PKCS#11)
- 📊 **Comprehensive Audit Logging** - Track all file access
- 🚀 **Horizontal Scaling** - Auto-scaling with HPA support
- 📦 **S3-Compatible Storage** - AWS S3, MinIO, GCS support
- 🏛️ **External CA Integration** - Vault PKI, EJBCA support

## Prerequisites

- Kubernetes 1.20+
- Helm 3.8+
- MongoDB 6.0+ (external or managed)
- S3-compatible object storage
- Valid MnemoShare license key

## Quick Start

### Add Helm Repository

```bash
helm repo add mnemoshare https://mnemoshare.github.io/helm-charts
helm repo update
```

### Install Chart

```bash
# Create namespace
kubectl create namespace mnemoshare

# Install with minimum required values
helm install mnemoshare mnemoshare/mnemoshare \
  --namespace mnemoshare \
  --set mongodb.external.uri="mongodb://user:pass@host:27017/mnemoshare" \
  --set s3.bucket="your-bucket" \
  --set s3.accessKey="your-access-key" \
  --set s3.secretKey="your-secret-key" \
  --set jwt.ecPrivateKey="$(openssl ecparam -genkey -name prime256v1 -noout 2>/dev/null | openssl ec 2>/dev/null)" \
  --set encryption.key="your-32-byte-encryption-key" \
  --set license.key="your-license-key" \
  --set appUrl="https://mnemoshare.example.com" \
  --set ingress.hosts[0].host="mnemoshare.example.com"
```

### Install with Custom Values File

```bash
# Create values file
cat > my-values.yaml <<EOF
mongodb:
  external:
    enabled: true
    uri: "mongodb://user:pass@mongo.example.com:27017/mnemoshare"

s3:
  endpoint: "https://s3.amazonaws.com"
  region: "us-east-1"
  bucket: "mnemoshare-files"
  accessKey: "AKIA..."
  secretKey: "xxx"

jwt:
  ecPrivateKey: ""  # Leave empty to auto-generate an ECDSA P-256 key for ES256 JWT signing

encryption:
  key: "your-32-byte-encryption-key-here!"

license:
  key: "your-license-key-from-purchase"
  serverUrl: "https://license.mnemoshare.com"

appUrl: "https://mnemoshare.example.com"

ingress:
  enabled: true
  className: "nginx"
  hosts:
    - host: mnemoshare.example.com
      paths:
        - path: /
          pathType: Prefix
  tls:
    - secretName: mnemoshare-tls
      hosts:
        - mnemoshare.example.com

resources:
  requests:
    cpu: 500m
    memory: 1Gi
  limits:
    cpu: 2000m
    memory: 4Gi
EOF

# Install
helm install mnemoshare mnemoshare/mnemoshare \
  --namespace mnemoshare \
  --values my-values.yaml
```

## Quickstart Profile (single node, SQLite)

`values-quickstart.yaml` installs a complete single-node MnemoShare in one namespace for
evaluation and small teams: the API on SQLite (PVC), a Versity S3 gateway with a
bucket created before the API starts, Presidio (PHI/PII), ClamAV (virus scanning) and Tika
(OCR and long-tail document formats). No Redis and no external database or object store.
Scanning is on by default.

```bash
helm install mnemoshare mnemoshare/mnemoshare -n mnemoshare --create-namespace \
  -f values-quickstart.yaml --wait --timeout 15m
kubectl port-forward svc/mnemoshare 8080:80 -n mnemoshare
```

Capacity: 8 GB of RAM in total, for example two 4 GB nodes or one 8 GB node. Measured
idle use: ClamAV about 1 GiB (about double while it reloads signatures), Presidio about 1 GiB,
Tika about 0.6 GiB, API and S3 under 0.15 GiB each. Without Tika (`--set quickstart.tika.enabled=false`)
a single 4 GB node is enough. Disable ClamAV with `--set clamav.enabled=false`; the scanner
URL is then blank in the app rather than pointing at a missing service.

The encryption key (192 bits), JWT key and S3 credentials are generated on first install and
reused on every upgrade; Secret `<fullname>-secrets`, the SQLite PVC `<fullname>-sqlite` and
the object PVC `<fullname>-s3` are kept on `helm uninstall`. (`<fullname>` is the release name,
or `<release>-mnemoshare` when the release name does not contain `mnemoshare`.) Back up all three
together: without the Secret the stored files cannot be decrypted. The profile runs one replica with
`Recreate` rollouts (SQLite has a single writer); it is not an HA configuration. After
install, `helm status` prints how to read the first admin's one-time password and enter the
license key.

The profile refuses to render unless the app image is a release at or above
`quickstart.minAppVersion` (earlier releases lack the Quickstart fixes). For a local or
development image set `quickstart.allowUnreleasedImage=true`.

Backups. Scale the api to zero first so the SQLite file and the objects agree
(`kubectl scale deploy/<fullname> -n <ns> --replicas=0`), then copy both volumes and the Secret:

```bash
# Secret (holds the encryption key): store it apart from the data backups
kubectl get secret <fullname>-secrets -n <ns> -o yaml > secrets-backup.yaml
# Volumes: CSI snapshots of PVCs <fullname>-sqlite and <fullname>-s3, or a tar through a helper pod
kubectl run pvc-backup -n <ns> --restart=Never --image=alpine:3.23 --overrides='{"spec":{"containers":[{"name":"b","image":"alpine:3.23","command":["sleep","3600"],"volumeMounts":[{"name":"d","mountPath":"/d"}]}],"volumes":[{"name":"d","persistentVolumeClaim":{"claimName":"<fullname>-s3"}}]}}'
kubectl exec -n <ns> pvc-backup -- tar czf - -C /d . > s3-data.tgz   # repeat for <fullname>-sqlite
kubectl delete pod pvc-backup -n <ns>
kubectl scale deploy/<fullname> -n <ns> --replicas=1
```

## Configuration

### Required Values

| Parameter | Description | Example |
|-----------|-------------|---------|
| `mongodb.external.uri` | MongoDB connection string | `mongodb://user:pass@host:27017/db` |
| `s3.bucket` | S3 bucket name | `mnemoshare-files` |
| `s3.accessKey` | S3 access key | `AKIA...` |
| `s3.secretKey` | S3 secret key | `xxx` |
| `jwt.ecPrivateKey` | PEM-encoded ECDSA P-256 private key for ES256 JWT signing (generated on first install if empty, then reused from the release Secret on upgrade) | `""` |
| `encryption.key` | File encryption key (32 bytes); if empty, generated on first install and reused from the release Secret on upgrade (not under `helm template`) | `your-key` |
| `license.key` | MnemoShare license key | `your-license` |
| `appUrl` | Application URL | `https://example.com` |

### Optional Values

| Parameter | Description | Default |
|-----------|-------------|---------|
| `replicaCount` | Number of replicas | `2` |
| `image.tag` | Image tag | `latest` |
| `ingress.enabled` | Enable ingress | `true` |
| `ingress.controller` | `nginx` or `edge` (MnemoShare Edge/Traefik: class `ingress.edge.className`, nginx annotations dropped, mTLS as `IngressRouteTCP`) | `nginx` |
| `ingress.unloggedPaths` | Path prefixes kept out of the ingress access log, for addresses that carry a credential; served by a second Ingress | `[]` |
| `ingress.edge.passthrough.proxyProtocol.enabled` | Send PROXY v2 to the pod on the Edge mTLS route (pair with `mtls.passthroughProxyProtocol.mode`) | `false` |
| `mtls.passthroughProxyProtocol.mode` | App `PASSTHROUGH_PROXY_PROTOCOL`: `off`, `optional`, `required` | `off` |
| `networkPolicy.edgeNamespace` | Controller namespace allowed by NetworkPolicies when `ingress.controller=edge` | `mnemoshare-edge` |
| `networkPolicy.extraIngressNamespaces` | Extra namespaces allowed alongside the controller namespace (e.g. `[ingress-nginx]` during an nginx-to-Edge overlap) | `[]` |
| `autoscaling.enabled` | Enable HPA | `false` |
| `sendgrid.apiKey` | SendGrid API key for emails | `""` |
| `platformEmail.transport` | Tiered outbound email transport (`smtp` or `ses`; empty = auto) | `""` |
| `platformEmail.fromAddress` | Tiered outbound email from-address (empty disables) | `""` |
| `platformEmail.ses.region` | AWS SES region for tiered outbound email | `""` |
| `sesAdmin.region` | SESv2 admin region (domain-authenticated sending) | `""` |
| `sesAdmin.roleArn` | IAM role for SESv2 admin calls | `""` |
| `sesEvents.webhookToken` | Token enabling the SES events webhook | `""` |
| `emailGateway.misdirected.checkTimeoutMs` | `MISDIRECTED_CHECK_TIMEOUT_MS`: wait for the API's misdirected-email verdict before sending unchecked (positive integer, ms) | unset (app default `3000`) |
| `emailGateway.misdirected.maxHeldBytes` | `MISDIRECTED_MAX_HELD_BYTES`: cap on raw message bytes held in gateway memory; past it mail is sent, not held. Must be at most half of `emailGateway.resources.limits.memory` | unset (app default `67108864`) |
| `emailGateway.misdirected.syncIntervalSec` | `MISDIRECTED_SYNC_INTERVAL_SEC`: how often held messages are reconciled with the API (positive integer, seconds) | unset (app default `30`) |

See [values.yaml](./values.yaml) for all configuration options.

### Trusted proxies

`network.trustedProxyCIDRs` (comma-separated CIDRs or a list) sets `TRUSTED_PROXY_CIDRS` on the api and mcp pods, the processes that read `X-Forwarded-For`. **It is required whenever `ingress.enabled` or `mcp.ingress.enabled` is true**: the chart fails to render without it (since chart 1.31.0), because the application default (loopback and private ranges) lets any client on the cluster network forge its IP, and network access policies, rate limits and session binding all key on that IP. Set it to the range your ingress controller or load balancer connects from (usually the cluster pod CIDR, for example `10.244.0.0/16` on kubeadm or `10.42.0.0/16` on k3s), never a catch-all (`0.0.0.0/0`, `::/0`, or all of RFC1918). `none` trusts no proxy and is correct only when clients reach the api Service directly. A `TRUSTED_PROXY_CIDRS` entry in `extraEnv` takes precedence and is not rendered twice. Application v0.22.0 makes an unset value trust no proxy.

### Inbound email gateway reachability

With `networkPolicy.enabled`, the inbound gateway's content filter (10025) and socketmap (10070) are closed to other pods. With a `LoadBalancer` or `NodePort` Service (the default), the filter is the public MX: port 10025 admits `inboundGateway.networkPolicy.allowedSourceCIDRs` (empty means any address), and the socketmap stays closed. A restricted list only works when the pod sees the client address: set `inboundGateway.service.externalTrafficPolicy: Local`. With a `ClusterIP` Service behind your own Postfix or proxy, list that peer in `networkPolicy.inboundGatewayFeeders` (NetworkPolicy `from` entries); it gets both ports. Without a feeder, nothing can deliver mail.

## Advanced Configuration

### Using Existing Secrets

Instead of storing sensitive data in values, use existing Kubernetes secrets:

```yaml
existingSecrets:
  mongodb: "my-mongodb-secret"  # Must have 'mongodb-uri' key
  s3: "my-s3-secret"            # Must have 's3-access-key' and 's3-secret-key' keys
  jwt: "my-jwt-secret"          # Must have 'jwt-ec-private-key' key
  encryption: "my-encryption-secret"  # Must have 'encryption-key' key
  license: "my-license-secret"  # Must have 'license-key' key
```

### Enable Auto-Scaling

```yaml
autoscaling:
  enabled: true
  minReplicas: 2
  maxReplicas: 10
  targetCPUUtilizationPercentage: 80
  targetMemoryUtilizationPercentage: 80
```

### Size the workflow worker for bursty triggers

Each worker pod runs `workflowWorker.outboxConsumers` (default 4) outbox
consumers; each claims one dispatch row at a time and starts that triggered
workflow itself, so this is how many upload-triggered workflows a pod starts
in parallel. Steps that wait on external state (a file's virus scan) park and
free their consumer. Claims are atomic, so `replicas` x `outboxConsumers`
never double-process a row.

```yaml
workflowWorker:
  replicas: 2
  outboxConsumers: 8   # OUTBOX_CONSUMER_CONCURRENCY on the worker pods
```

Worker-less tenants (the api pod hosts the engines) use `apiOutboxConsumers`.

### Configure SendGrid for Email Notifications

```yaml
sendgrid:
  apiKey: "SG.xxx"
  fromEmail: "noreply@example.com"
  fromName: "MnemoShare"
```

### Configure Tiered Outbound Email (app v0.17+)

All values optional — leaving them empty disables tiered email. Static AWS
credentials go into the chart-managed secret; prefer IRSA/pod identity and
leave the key fields empty. Existing-secret escape hatches:
`existingSecrets.platformEmailSes`, `existingSecrets.sesAdmin`,
`existingSecrets.sesEvents`.

```yaml
platformEmail:
  transport: "ses"            # "smtp" or "ses"; empty = auto-detect
  fromAddress: "notify@example.com"
  fromName: "MnemoShare"
  ses:
    region: "us-east-1"
    accessKeyId: ""           # prefer IRSA; leave empty
    secretKey: ""

sesAdmin:                     # SESv2 management for domain-authenticated sending
  region: "us-east-1"
  roleArn: "arn:aws:iam::123456789012:role/ses-admin"
  accessKeyId: ""             # prefer IRSA; leave empty
  secretKey: ""

sesEvents:
  webhookToken: "xxx"         # enables /api/v1/webhooks/ses-events
```

### Threat-Intelligence Feeds (abuse.ch)

abuse.ch retired its keyless downloads in October 2026. URLhaus, MalwareBazaar
and ThreatFox now need a free Auth-Key from https://auth.abuse.ch/; without one
those feeds report `disabled_no_key` and are not fetched. Feodo Tracker needs no key.

```bash
kubectl create secret generic mnemoshare-threatfeed \
  --from-literal=threatfeed-abusech-auth-key=<key>
```

```yaml
threatFeed:
  enabled: true
  abusech:
    existingSecret: mnemoshare-threatfeed
  urlhaus:
    enabled: true
  threatFox:
    enabled: true
    url: "https://threatfox-api.abuse.ch/v2/files/exports/{auth_key}/recent.json"
```

### Size the misdirected-email held-message cap

With the misdirected-email gate in hold mode the outbound gateway keeps held
messages in memory until the sender confirms or the hold expires.
`emailGateway.misdirected.maxHeldBytes` (`MISDIRECTED_MAX_HELD_BYTES`) bounds
the **raw RFC 822 bytes** of those messages only; parsed copies, DLP working
memory, in-flight messages and the work queue are not counted. A separate,
fixed limit of 1000 held messages also applies. When either limit is reached,
new messages are **sent rather than held**, so a low cap trades protection for
memory.

The cap is only one consumer of the container's memory (512Mi by default). In
gateway mode every accepted message is queued in memory as raw bytes until a
worker takes it; that queue is bounded by message count
(`emailGateway.queueSize`, default 1000), not bytes, so it can hold far more
than the limit if senders submit large messages faster than the workers drain
them. Each worker also buffers its message (up to 25 MiB times `workerCount`,
100 MiB at the default of 4), and DLP parsing expands attachments. Size
`queueSize`, `workerCount` and the memory limit together; do not read the held
cap as the gateway's memory budget. The application default of 64 MiB (an
eighth of 512Mi) leaves headroom for the workers, so the chart leaves the
variable unset.

The chart refuses to render a cap above half of
`emailGateway.resources.limits.memory`. That check is skipped when the limit is
unset (no limit, no ceiling to compare against). It also refuses anything that
is not a positive integer (a whole number of at least 1, or a decimal string
without leading zeros), which the application would otherwise silently ignore:

```yaml
emailGateway:
  resources:
    limits:
      memory: 1Gi
  misdirected:
    maxHeldBytes: 134217728   # 128 MiB, an eighth of 1Gi
    syncIntervalSec: 30
```

### Custom Resource Limits

```yaml
resources:
  requests:
    cpu: 1000m
    memory: 2Gi
  limits:
    cpu: 4000m
    memory: 8Gi
```

### Disk Buffer Configuration (Large File Uploads)

When processing large file uploads, MnemoShare buffers chunk data during ICAP virus scanning and encryption. For multi-GB files, this can cause memory pressure with concurrent uploads. Enable disk buffering to offload chunk data to disk.

**Behavior:**
- **ICAP enabled**: Always uses disk buffering (ICAP is slow, extends memory pressure)
- **ICAP disabled**: Uses disk buffering only for files exceeding `thresholdMB`

**Important:** Always mount a dedicated volume to avoid filling node ephemeral storage.

#### RAM Disk (Fastest)

```yaml
diskBuffer:
  enabled: true
  thresholdMB: 1536  # Files > 1.5GB use disk buffering
  encrypt: true      # Encrypt temp files at rest
  volume:
    type: "emptyDir"
    emptyDir:
      medium: "Memory"  # tmpfs (uses node RAM)
      sizeLimit: "4Gi"
```

#### NVMe/SSD Ephemeral Volume (Best Balance)

```yaml
diskBuffer:
  enabled: true
  thresholdMB: 1536
  encrypt: true
  volume:
    type: "ephemeral"
    ephemeral:
      storageClassName: "nvme-fast"  # Your fast storage class
      size: "4Gi"  # Handles ~100 concurrent chunks
```

#### Existing PVC (Maximum Capacity)

```yaml
diskBuffer:
  enabled: true
  thresholdMB: 1536
  encrypt: true
  volume:
    type: "existingClaim"
    existingClaim:
      claimName: "mnemoshare-disk-buffer"
```

| Parameter | Description | Default |
|-----------|-------------|---------|
| `diskBuffer.enabled` | Enable disk buffering | `false` |
| `diskBuffer.thresholdMB` | File size threshold for disk buffering (MB) | `1536` |
| `diskBuffer.encrypt` | Encrypt temp files at rest | `true` |
| `diskBuffer.volume.type` | Volume type: emptyDir, ephemeral, existingClaim | `emptyDir` |
| `diskBuffer.volume.emptyDir.medium` | "" for disk, "Memory" for tmpfs | `Memory` |
| `diskBuffer.volume.emptyDir.sizeLimit` | Size limit for emptyDir | `4Gi` |

### KeyGuard — federated AWS credentials (no static keys)

Opt-in pod-attested credential federation: the chart injects a `federation-sidecar`
container into the api pod which mints an AWS-usable JWT (mTLS to your idp-lite
deployment + a projected SA token) and writes it to a shared tmpfs the app
container reads via `AWS_WEB_IDENTITY_TOKEN_FILE`. The AWS SDK then does
`sts:AssumeRoleWithWebIdentity` and uses the resulting temporary credentials for
KMS / S3 / etc. **No AWS access keys live on the pod.**

Default `keyguard.enabled: false` — turn this on only after pre-provisioning:

1. **cert-manager** installed + an Issuer that can mint workload certs with a
   SPIFFE URI SAN. The reference setup is smallstep `step-issuer` fronting a
   Step-CA, but any X.509 CA configured for SPIFFE works.
2. The pod's ServiceAccount registered as a **WorkloadIdentity** in your idp-lite
   realm (admin REST or direct Mongo insert into `workload_identities`).
3. An **AWS IAM role** with a trust policy pinning the pod's SPIFFE id against the
   idp-lite OIDC provider you registered in your AWS account.
4. The idp-lite **server CA** mounted into the cluster as a Secret (default name
   `step-ca-root`, override via `keyguard.cert.caSecretName`).

Minimum values:

```yaml
keyguard:
  enabled: true
  idpEndpoint: https://idp.your-org.example:8443
  roleArn: arn:aws:iam::123456789012:role/mnemoshare-kms
  cert:
    issuerName: step-ca-cluster-issuer    # your cert-manager Issuer
```

Full reference (defaults shown):

| Key | Default | Notes |
|---|---|---|
| `keyguard.enabled` | `false` | Master switch. When false, every keyguard.* resource and pod-spec patch is skipped. |
| `keyguard.idpEndpoint` | `""` | idp-lite federation endpoint base URL. Required. |
| `keyguard.idpRealm` | `master` | Realm slug — URL becomes `<idpEndpoint>/<idpRealm>/federation/sts`. |
| `keyguard.spiffeTrustDomain` | `mnemoshare` | URI SAN authority; produces `spiffe://<trustDomain>/ns/<ns>/sa/<sa>`. |
| `keyguard.saTokenAudience` | (derived) | Projected SA token `aud`. Defaults to host portion of `idpEndpoint`. |
| `keyguard.roleArn` | `""` | AWS IAM role to assume. Required when `identityMode=shared`. |
| `keyguard.identityMode` | `shared` | `shared`: one ServiceAccount/cert/role for api, worker and ices. `perComponent`: a ServiceAccount, SPIFFE id, cert Secret and role per component. |
| `keyguard.components.{api,worker,ices}.roleArn` | `""` | Role ARN per component. Required for each enabled component when `identityMode=perComponent`. |
| `keyguard.awsRegion` | `us-east-1` | AWS SDK region. |
| `keyguard.tokenRefreshLeadSecs` | `60` | Refresh JWT this many seconds before exp. Bounds [5, 3600]. |
| `keyguard.sidecar.image.repository` | `ghcr.io/mnemoshare/federation-sidecar` | Public image. |
| `keyguard.sidecar.image.tag` | `"426e4fe"` | Required. Pinned per chart release; no rolling-tag fallback (credential broker — `required` guard errors at render time if cleared). Bump alongside any sidecar release. |
| `keyguard.cert.issuerKind` | `ClusterIssuer` | cert-manager Issuer kind. |
| `keyguard.cert.issuerName` | `""` | cert-manager Issuer name. Required. |
| `keyguard.cert.issuerGroup` | `cert-manager.io` | Use `certmanager.step.sm` for step-issuer. |
| `keyguard.cert.duration` | `24h` | Workload cert lifetime. |
| `keyguard.cert.renewBefore` | `8h` | cert-manager renew window. |
| `keyguard.cert.caSecretName` | `step-ca-root` | Secret holding the idp-lite server CA. |
| `keyguard.cert.caSecretKey` | `ca.crt` | Key inside that Secret. |

**First-boot startup ordering note.** Pre-K8s 1.29, all containers in a pod start in parallel; the main app container may briefly see `AWS_WEB_IDENTITY_TOKEN_FILE` pointing at a yet-unwritten file on the very first pod boot, which can trigger one restart before the sidecar's initial mint completes. This is the standard K8s sidecar limitation, not a misconfiguration — subsequent pod starts hit no race because the volume is reused mid-pod-lifetime. Native-sidecar pattern (`restartPolicy: Always` on an `initContainers` entry, k8s ≥ 1.29) is the long-term fix and will land in a follow-up that raises the chart's minimum k8s version.

**Scope note (chart 1.20.0):** the api Deployment AND workflow-worker
(both the Deployment and StatefulSet variants — chart picks one based on
`workflowWorker.persistence.enabled`) are wired symmetrically. Turning
`keyguard.enabled=true` injects the federation-sidecar into every
KMS-consuming pod the chart deploys; nothing further is needed to cover
the worker once it's been registered as a WorkloadIdentity in idp-lite
and an IAM role for its SPIFFE id is in place.

### Sandbox runner

Off by default (`sandbox.enabled=false`). When on, workflow scripts and commands run as short-lived,
hardened Jobs in a separate namespace `<release namespace>-sandbox` (`sandbox.namespaceSuffix`), created
and supervised by one extra workload, the `sandbox-runner`. The runner is the only pod with Kubernetes API
access, through a Role that exists only in the sandbox namespace (Jobs, NetworkPolicies, pods get/list,
pods/log get; no `pods/exec`, no secrets). No Role or ClusterRole is created in the release namespace.

```bash
# Recommended: pre-create the namespace so it survives `helm uninstall`
kubectl create namespace <release-namespace>-sandbox
kubectl label namespace <release-namespace>-sandbox pod-security.kubernetes.io/enforce=restricted

helm install mnemoshare mnemoshare/mnemoshare ... \
  --set sandbox.enabled=true \
  --set sandbox.runner.tls.issuerRef.name=<cert-manager issuer> \
  --set sandbox.runner.egress.kubernetesApiTargets[0].cidr=<API server IP>/32 \
  --set sandbox.runner.egress.kubernetesApiTargets[0].port=443
```

- `sandbox.createNamespace=true` makes the release create the namespace (with the pod security labels) and
  delete it, with every sandbox Job, on uninstall.
- The runner serves TLS from a cert-manager Certificate (`sandbox.runner.tls.issuerRef`, defaulting to
  `keyguard.cert.*`) or an existing Secret (`tls.secretName`). `tls.enabled=false` also requires
  `tls.allowPlaintext=true` and is for development only. Requests are authenticated with a shared secret
  (`sandbox.runner.secretName`, key `secret`; generated and kept across upgrades when empty).
- `replicas` defaults to 2 (a PodDisruptionBudget is added above 1); use 1 on single-node clusters.
- With `networkPolicy.enabled=true` the runner may be called only by the pods hosting the engine (workers
  when `workflowWorker.enabled`, otherwise the API) and may reach only DNS and the Kubernetes API server.
  `sandbox.runner.egress.kubernetesApiTargets` (API server `cidr` and `port`) is required while
  `networkPolicy.enabled`: the render fails when it is empty, there is no any-destination fallback.
- Input staging and output collection (`sandbox.runner.staging.enabled`) need Kubernetes 1.29+ in the cluster that runs the Jobs and a
  digest-pinned runner image (`sandbox.runner.image.digest`) while `sandbox.policy.requireImageDigest` is true; without a digest
  they are skipped and the install NOTES say so.
- `sandbox.policy.egressAllowedCIDRs` is empty by default: sandboxed code has no network egress.
- `run_command` and `run_script` run in the script runtime image `sandbox.policy.defaultImage`
  (`repository` plus `digest`). The digest is empty until a release publishes the image; while it is empty
  the runner has no default image, `run_command` is refused and the install NOTES warn. `run_script` can
  still run an author image, but only from `sandbox.policy.allowedRegistries` (empty means only the
  default image runs), pinned by digest while `requireImageDigest` is true.
- `sandbox.policy.commandAllow` / `commandDeny` are executable lists the runner applies to every command
  (full path or base name, deny wins). Both empty by default: anything may run inside the sandbox.
- With TLS on, the engine pods verify the runner with `ca.crt` of the runner TLS secret
  (`SANDBOX_RUNNER_CA_FILE`, `SANDBOX_RUNNER_SERVER_NAME`); with `tls.secretName` the secret must carry
  `ca.crt`. No engine client certificate is provisioned.
- Needs an application image that contains `/usr/local/bin/sandbox-runner`: `sandbox.minAppVersion` (default `0.23.0`) is the
  first 0.x release that ships it. With `sandbox.enabled` the render fails when the effective image tag (runner tag, `image.tag`,
  else `appVersion`) is a semver below it, rather than crash-looping an `--atomic` install. The check is skipped when an image digest
  is set or the tag is not semver (for example `demo-<sha>`); set `sandbox.minAppVersion=""` to disable it.
- `sandbox.policy.egressAllowedCIDRs` entries of `0.0.0.0/0`, `::/0` or private ranges raise a warning in the install NOTES.

## Certificate Authority Configuration

MnemoShare supports hardware mTLS authentication (Enterprise+ tier) using certificate authorities. Choose from the built-in Step-CA or integrate with external CA providers.

### Step-CA (Built-in)

Enable the built-in Smallstep CA for mTLS certificate management:

```yaml
stepCA:
  enabled: true
  ca:
    name: "MnemoShare CA"
    dns: "step-ca"
  provisioner:
    name: "mnemoshare"
    password: "your-provisioner-password"
  persistence:
    enabled: true
    size: 1Gi
```

### Step-CA with HSM (FIPS 140-2/140-3 Compliant)

For organizations requiring FIPS-compliant key protection, Step-CA can store CA signing keys in a Hardware Security Module (HSM) using PKCS#11.

**Requirements:**
- Node with HSM access (USB passthrough or network HSM)
- Vendor-specific PKCS#11 library
- Pre-initialized HSM with appropriate slots/tokens

**Supported HSMs:**
- YubiKey 5 series (PIV mode)
- Thales Luna Network HSM
- AWS CloudHSM
- Azure Dedicated HSM
- Google Cloud HSM
- SafeNet/Gemalto HSMs
- SoftHSM2 (for testing only)

#### YubiKey HSM Example

```yaml
stepCA:
  enabled: true
  ca:
    name: "MnemoShare CA"
  hsm:
    enabled: true
    image:
      repository: smallstep/step-ca-hsm
      tag: "0.27.5"
    pkcs11:
      modulePath: "/usr/lib/libykcs11.so"
      uri: "pkcs11:token=YubiKey%20PIV;slot-id=0"
      pin: "123456"  # Use existingPinSecret in production
    hostMounts:
      pkcs11Lib:
        enabled: true
        hostPath: "/usr/lib/libykcs11.so"
        mountPath: "/usr/lib/libykcs11.so"
      usbDevice:
        enabled: true
        hostPath: "/dev/bus/usb"
    pcscd:
      enabled: true
      image:
        repository: pcscd
        tag: "latest"
    securityContext:
      runAsRoot: true
    nodeAffinity:
      enabled: true
      requiredNodeLabels:
        hsm-attached: "true"
        hsm-type: "yubikey"
```

#### AWS CloudHSM Example

```yaml
stepCA:
  enabled: true
  hsm:
    enabled: true
    pkcs11:
      modulePath: "/opt/cloudhsm/lib/libcloudhsm_pkcs11.so"
      uri: "pkcs11:token=cavium;object=ca-key;type=private"
      existingPinSecret: "cloudhsm-credentials"  # Contains 'pin' key
    hostMounts:
      extraMounts:
        - name: cloudhsm-config
          hostPath: /opt/cloudhsm
          mountPath: /opt/cloudhsm
          readOnly: true
    nodeAffinity:
      enabled: true
      requiredNodeLabels:
        cloudhsm-attached: "true"
```

#### SoftHSM2 (Testing Only)

For development/testing environments:

```yaml
stepCA:
  enabled: true
  hsm:
    enabled: true
    pkcs11:
      modulePath: "/usr/lib/softhsm/libsofthsm2.so"
      uri: "pkcs11:module-path=/usr/lib/softhsm/libsofthsm2.so;token=step-ca"
      pin: "1234"
```

**Node Preparation for USB HSMs:**

```bash
# Label HSM-attached nodes
kubectl label node <node-name> hsm-attached=true hsm-type=yubikey

# Verify USB device is accessible
kubectl debug node/<node-name> -it --image=alpine -- ls /dev/bus/usb/
```

### HashiCorp Vault PKI (External Integration)

Integrate with an existing HashiCorp Vault deployment for certificate management.

> **Note:** MnemoShare does NOT deploy Vault. You must have an existing Vault installation.

```yaml
vaultPKI:
  enabled: true
  address: "https://vault.example.com:8200"
  mountPath: "pki"
  roleName: "mnemoshare"
  auth:
    method: "kubernetes"
    kubernetes:
      role: "mnemoshare"
      mountPath: "auth/kubernetes"
```

#### Vault Enterprise with Managed Keys (HSM-backed)

> **Warning:** Managed Keys require **Vault Enterprise** license.

For HSM-backed keys in Vault Enterprise:

```yaml
vaultPKI:
  enabled: true
  address: "https://vault.example.com:8200"
  mountPath: "pki"
  roleName: "mnemoshare"
  auth:
    method: "kubernetes"
    kubernetes:
      role: "mnemoshare"
  managedKeys:
    enabled: true
    keyName: "hsm-ca-key"  # Configured in Vault
```

HSM/KMS configuration is done in Vault, not in this chart. See [Vault Managed Keys documentation](https://developer.hashicorp.com/vault/docs/enterprise/managed-keys).

### EJBCA (External Integration)

Integrate with an existing EJBCA installation.

> **Important:** MnemoShare does **NOT** deploy or manage EJBCA. You must have an existing EJBCA installation.

```yaml
ejbca:
  enabled: true
  apiUrl: "https://ejbca.example.com/ejbca/ejbca-rest-api"
  certificateProfile: "mnemoshare"
  endEntityProfile: "mnemoshare"
  caName: "MnemoShareCA"
  auth:
    clientCert:
      existingSecret: "ejbca-client-cert"
      certKey: "tls.crt"
      keyKey: "tls.key"
```

EJBCA supports PKCS#11-backed CA keys natively. Configure HSM integration in EJBCA directly. See [EJBCA Crypto Tokens documentation](https://doc.primekey.com/ejbca/ejbca-operations/ejbca-ca-concept-guide/crypto-tokens).

## Upgrading

```bash
# Update repository
helm repo update

# Upgrade release
helm upgrade mnemoshare mnemoshare/mnemoshare \
  --namespace mnemoshare \
  --values my-values.yaml
```

### Upgrade note: shell-free probes and init containers (chart 1.27.2)

Probes and init containers no longer use `/bin/sh`, `pgrep` or `wget`. They call
`<binary> healthcheck` and `mnemoshare-api wait-for`, so this chart version
**requires an app image that contains those subcommands** (the release that includes
app PR #4081, MNS-1549). Older images fail the probes (worker/ICES restart loops) and
the MCP init container. Worker and ICES now expose a `health` container port (8082,
`/healthz` and `/readyz`). Deploy the new app image first.

### Upgrade note (chart 1.37.0)

New `priorityClassName` value (default empty). When set, every pod the chart renders (all Deployments, the workflow worker StatefulSet) carries `priorityClassName: <value>`. A component's own `priorityClassName` (`clamav`, `stepCA`, `redis`, `workflowWorker`, `ices`, `emailGateway`, `inboundGateway`, `mcp`, `sftpGateway`, `sandbox.runner`) overrides it, and the value `-` on a component renders no `priorityClassName` there even when the global one is set. The global value must not be `-`; the render fails if it is. The PriorityClass must already exist in the cluster; the chart does not create one, and empty values render the same pods as before.

- The MinIO subchart takes `minio.priorityClassName`; its bucket-setup Job takes none, so the global value does not reach it.
- SaaS tenants render from the operator's vendored copy of the chart, so they are unaffected until it is re-vendored.

### Upgrade note (chart 1.36.6)

With `clamav.mode=external` (or the legacy `clamav.external.enabled=true`) and a non-empty `clamav.external.url`, the email gateway and the inbound gateway now get that scanner as `ICAP_URL`, with `ICAP_SERVICE` set to `clamav.external.service`, unless `emailGateway.icap.url` (or `inboundGateway.icap.url`) is set. An explicit value wins and keeps its own `required`.

- Before: with no gateway `icap.url` and external mode, the email gateway passed attachments unscanned (or, with its own `icap.required: true`, did not start), and the inbound gateway scanned only when a scanner URL was saved in Settings. The inbound gateway still honours the scanner being switched off in Settings.
- `ICAP_REQUIRED` is the string the API renders from `clamav.external.required`. An install that leaves it unset renders `"false"`: the gateways scan, and mail passes when the scanner is down. A gateway's own `emailGateway.icap.required` / `inboundGateway.icap.required` is kept when it is anything other than `false`, `0` or empty.
- As of app 0.23.9, with `ICAP_REQUIRED` on and the scanner unreachable, each gateway refuses all new mail with a temporary 451 error, and senders retry.
- The ICAP request uses the host and service name only; a path in the URL is ignored.
- With `clamav.external.url` empty or only whitespace, the gateways render exactly what they did before (no `ICAP_URL`, own `required` and service), whatever `clamav.external.required` is.
- In-cluster and disabled ClamAV render the same gateway Deployments as before.

### Upgrade note (chart 1.36.1)

With `mtls.caProvider.existingSecret`, the `provisioner-pass` key is now optional (`secretKeyRef.optional: true` on `CA_SMALLSTEP_PROVISIONER_PASS`); `provisioner-key` stays required. Secrets that carry both keys render the same as before.

- Leaving `provisioner-pass` out is only useful with a plain private JWK in `provisioner-key`, which needs an app release that carries BUG-5112. On app 0.23.4 and earlier (this chart's appVersion) the password is still required, and an encrypted key always needs it.

### Upgrade note (chart 1.36.0)

With `ices.enabled=true` the engine-hosting pod (the worker, or the API when `workflowWorker.enabled=false`) now receives `GOOGLE_WEBHOOK_URL` and `MICROSOFT_WEBHOOK_URL`. Before, it received neither, so no Drive subscription was created and cloud-drive scans did not run.

One rule: the two URLs render when `mailMonitoring.enabled` or the new `cloudDlp.webhooks.enabled` (default `false`) is true, on every engine-hosting pod and, only with `mailMonitoring.enabled`, on the ices pod. Their values are unchanged: `mailMonitoring.googleWebhookUrl` and `mailMonitoring.microsoftWebhookUrl` if set (they render even when `appUrl` is empty), otherwise `<appUrl>/api/v1/integrations/cloud/webhook/google` and `.../microsoft`. `cloudDlp.webhooks.enabled=true` with an empty `appUrl` and neither explicit URL set now fails the render, naming those three keys.

What changes:

- Installs with `ices.enabled=true` and `mailMonitoring.enabled=true`: the engine-hosting pod gains the URLs (both when `appUrl` is set; with an empty `appUrl`, only those set explicitly). The mail-only settings (`GOOGLE_MAIL_ENROLLMENT_INTERVAL_SEC`, `GOOGLE_INTERNAL_MAIL_WATCH_INTERVAL_SEC`, `ARC_*`) stay on the ices pod only, and `ICES_STANDALONE=true` stays on the engine-hosting pod.
- Installs that set `cloudDlp.webhooks.enabled=true`: the engine-hosting pod gains the URLs, on the same terms, and no mail-only settings. With `mailMonitoring.enabled=false` the ices pod is unchanged.
- For the ices pod, and for `ices.enabled=false` installs that do not set `cloudDlp.webhooks.enabled`, the rendered env is unchanged. With chart defaults no pod gets a URL.

What to expect after upgrading:

- On an install that gains the URLs, the engine-hosting pod creates Drive subscriptions at its first start after the upgrade, and the Microsoft engine starts on it.
- Cloud-drive scans begin. They are capped at alert by the default of `CLOUD_DLP_ENFORCEMENT`.
- The engine host's leader key changes when it gains an engine, so leader-only scheduled work can run twice while old and new pods run side by side. That happens when the engine-hosting workload rolls with both present: a worker Deployment at any replica count (no `strategy` is set, so it rolls with the default RollingUpdate), a worker StatefulSet with more than one replica, and the API Deployment when there is no worker, unless it uses the `Recreate` strategy (persistent SQLite). A worker StatefulSet with one replica has no overlap. To avoid the overlap, scale the engine host to 0 before the upgrade and back up after it; background processing is stopped for that time. If the workload is autoscaled (KEDA), pause autoscaling first, or it is scaled back up at once. Otherwise accept the brief overlap.

If you worked around the missing URLs by setting `GOOGLE_WEBHOOK_URL` or `MICROSOFT_WEBHOOK_URL` in `workflowWorker.extraEnv` or `extraEnv`, remove those entries in the same upgrade as this chart version. The pod now gets the name twice, from the chart and then from your entry, and the later entry wins at runtime. If you remove the entry in a later upgrade, Helm's merge of the earlier release drops every entry with that name, and the chart's URL goes with it.

### Upgrade note (chart 1.35.3)

The email gateway Deployment now receives `OLD_ENCRYPTION_KEY` (same Secret reference as the API) while `encryption.oldKey` is set, in every `emailGateway.mode`, so data sealed under the previous key still opens after a rotation. Without `encryption.oldKey` nothing changes and the gateway does not restart; with it set, the gateway pod rolls once on upgrade.

- On app 0.22.5 (this chart's appVersion) only the relay-mode DKIM key re-encryption reads the variable. The outbound spool and the relay queues read it from the first app release that carries the object spool.
- Keep `encryption.oldKey` set for at least 72 hours after every email gateway pod is running the new `ENCRYPTION_KEY` (the gateway rollout has finished), plus any time the gateway was down during those 72 hours. Gateway pods still running the old key keep sealing data under it, and spooled entries can live 72 hours.
- With `emailGateway.mode=relay` and a relay database (`emailGateway.relay.db.uri` or `emailGateway.relay.db.existingSecret`), also keep `encryption.oldKey` until a relay start logs `relay DKIM key rotation sweep complete` with no warning in the same start containing `row left on old key` or `persist re-encrypted relay DKIM key failed`. The sweep logs the completion line even when it skipped rows.
- On app 0.22.5 the relay and inbound-relay file queues have no old-key fallback. Drain the relay queue before rotating on that version.
- `encryption.oldKey` is the previous `encryption.key` value, copied exactly; never generate a new value for it. On 0.22.5 neither the API nor the gateway refuses to start on a malformed value; the API logs an error and does not start file re-encryption. From the first app release that carries the object spool, a malformed value stops the API and the gateway from starting: it must be exactly 32 bytes, or `base64:` (standard padded base64) or `hex:` followed by a value that decodes to exactly 32 bytes.

### Upgrade note (chart 1.35.0)

In `gateway` mode the outbound gateway no longer has a spool volume. The `emailGateway.spool.*` values, the `<fullname>-gateway-spool` claim template, the `Recreate` strategy, `fsGroupChangePolicy` injection and `GATEWAY_SPOOL_DIR` are gone; the Deployment uses the default rolling update and `emailGateway.replicas` may be greater than 1 (default 1). It now renders `OUTBOUND_SPOOL_BACKEND=object` plus the same database (`DB_DRIVER`, `MONGODB_URI`/`MONGODB_DATABASE` or `POSTGRES_DSN`) and object storage (`S3_*`) environment as the inbound gateway, and its NetworkPolicy gains database and storage egress. `relay` and `inbound-relay` modes are unchanged (relay keeps its own spool PVC and gets none of the new environment).

- On app versions up to 0.22.5 the new settings are not read, so nothing changes at runtime. Object mode takes effect with the first app release that carries it; that release also needs the gateway to reach the database and object storage.
- No mail was ever written to the spool volume on those versions, so the claim kept by 1.34.0 can be deleted after the upgrade: `kubectl -n <namespace> delete pvc <release-fullname>-gateway-spool` (for a release named `mnemoshare`, `mnemoshare-gateway-spool`). A claim you supplied through `emailGateway.spool.persistence.existingClaim` is yours to remove.
- The chart refuses to render the outbound gateway in `gateway` mode with `database.driver=sqlite`, which includes the Quickstart profile: a separate gateway pod cannot open the API pod's SQLite file.
- The chart refuses `emailGateway.maxRecipients` above 100 in `gateway` mode.
- The outbound gateway pod now receives the database connection string and the object-storage credentials in its environment. On app versions up to 0.22.5 it does not use them yet.
- For a `database.driver` other than `mongodb` or `postgres` the chart does not wire a connection string. Supply the driver's DSN variable through `emailGateway.extraEnv` (as for the API); otherwise the gateway will refuse to start on the first app release with the object spool.
- An existing Quickstart (SQLite) install that has the outbound gateway enabled in `gateway` mode must disable it before upgrading: the chart now refuses that combination at render.
- `mongodb.external.database` must be non-empty and `emailGateway.maxRecipients` must be 1 to 100 in `gateway` mode; the chart refuses other values.
- Leftover `emailGateway.spool` keys in your values are ignored.

### Upgrade note: email gateway deferral spool (chart 1.34.0)

In `gateway` mode the outbound gateway now keeps an encrypted deferral spool: a ReadWriteOnce PVC (`emailGateway.spool.persistence.*`, default 5Gi, or `existingClaim`) mounted at `/var/spool/mnemo-gateway` and exported as `GATEWAY_SPOOL_DIR`. The gateway answers `250` before it scans, so without the spool a transient Quick Share, Tika, Presidio or ICAP failure bounces the message to its sender; with it the message is retried (bounded by `OUTBOUND_DEFER_MAX_AGE_SEC`) and replay is at-least-once. Entries are sealed with AES-256-GCM under `ENCRYPTION_KEY`, which must not be the public default key (the gateway refuses to enable the spool with it). The root filesystem stays read-only; the mount is the only writable path. Unreadable entries move to `quarantine/` and expire after `OUTBOUND_SPOOL_QUARANTINE_RETENTION_DAYS`.

Before you upgrade:

- The PVC needs a StorageClass (the cluster default, or `emailGateway.spool.persistence.storageClass`). An encrypted class is recommended. With none, set `emailGateway.spool.enabled=false` to keep the previous behaviour (reject at the first failure; unscanned mail is never relayed either way).
- While the spool is enabled the Deployment uses the `Recreate` strategy and the chart fails to render unless `emailGateway.replicas` is exactly 1. A deploy briefly drops the SMTP listener; sending MTAs queue and retry, so mail is delayed, not lost. A value of `replicas: 2` or `0` in your values must be changed, or the spool disabled.
- The PVC carries `helm.sh/resource-policy: keep`, so `helm uninstall` leaves it. Delete it yourself when you retire the install.
- Do not disable the spool or roll back to an application version without deferral while it holds entries; they are not replayed. Re-enable it and let it drain first, or accept that what is left is rejected.
- The pod needs `podSecurityContext.fsGroup` (default 1000) to write the volume; the chart fails to render without it while the spool is on, and sets `fsGroupChangePolicy: OnRootMismatch` unless you set one.
- `helm upgrade --reuse-values` from a release without `emailGateway.spool` renders the defaults above (spool on).
- The key names match 2.x (`spool.dir`, `spool.persistence.*`), which has no `spool.enabled` and always spools; `spool.enabled` is a 0.x opt-out and does nothing on 2.x. `dir` and `persistence.enabled=false` without `existingClaim` are rejected as on 2.x.
- `relay` and `inbound-relay` modes are unchanged (relay keeps its own spool PVC).

### Upgrade note: inbound gateway ingress (chart 1.31.2)

The inbound gateway NetworkPolicy no longer opens 10025 and 10070 to every pod. If your inbound gateway Service is `ClusterIP` and something in the cluster (a Postfix, a proxy) feeds the content filter, set `networkPolicy.inboundGatewayFeeders` before upgrading, or inbound mail stops.

### Upgrade note: relay source allowlist (chart 1.31.3)

With `emailGateway.mode` set to `relay` or `inbound-relay`, the gateway now refuses to start without an allowlist of submitting sources, and the chart fails to render without `emailGateway.relay.allowedSourceCIDRs`. That value takes IPs or CIDRs, as a list or a comma-separated string. Anything not listed gets 550 at connect. Catch-alls and prefixes wider than /8 (IPv4) or /32 (IPv6) are refused. Through a ClusterIP Service the relay sees pod IPs, so list the submitting pods' CIDR; through a LoadBalancer or NodePort it sees node IPs unless `externalTrafficPolicy` is `Local`. `gateway` mode (the default) is unaffected.

### Upgrade note: email gateway low ports (chart 1.32.4)

The email gateway pod now sets the safe sysctl `net.ipv4.ip_unprivileged_port_start=0` when any `emailGateway.listenPorts` entry is below 1024, so the non-root, capability-dropped container can bind port 25 (before, it logged `listen tcp :25: bind: permission denied`). Operator-provided `podSecurityContext.sysctls` are kept, and other pods are unchanged. When a TLS secret is configured (`emailGateway.tls.existingSecret` or `mtls.tls.existingSecret`), the chart now validates `emailGateway.listenPorts` and fails to render if an entry is not `<port>` or `<port>:plain|starttls|tls`, a port is outside 1-65535 or has a leading zero, a port repeats, or port 25 is missing (the Service targets the fixed `smtp` container port 25). Empty entries from stray commas are ignored. Without a TLS secret the gateway listens on `25:plain` and `listenPorts` is ignored, so nothing is validated. Without a TLS secret the listener is `25:plain`, so the sysctl is always set. An operator-set `net.ipv4.ip_unprivileged_port_start` in `podSecurityContext.sysctls` must be a plain integer (the chart fails otherwise); on the gateway pod a value at or below the lowest listener port is kept, and a higher value is replaced with `0`, because the sysctl is per pod and would stop the gateway binding port 25. Other pods keep your value. Your cluster must allow that safe sysctl (it is allowed by default on Kubernetes 1.22+ with a kernel of 4.11+).

### Upgrade note: email gateway traffic policy (chart 1.32.5)

`emailGateway.service.externalTrafficPolicy` (`Cluster` or `Local`; empty keeps the Kubernetes default `Cluster` and renders nothing) and `emailGateway.service.loadBalancerSourceRanges` are new. The field is rendered only for `LoadBalancer` and `NodePort` Services, and any other value fails the render. The gateway's source-IP allowlist needs the real client IP: under `Cluster`, kube-proxy rewrites the source to a node IP and the allowlist refuses everything. Set `Local`, or use a PROXY-protocol-capable load balancer together with `emailGateway.proxyProtocol` and `PROXY_PROTOCOL_TRUSTED_CIDRS`. A DigitalOcean `REGIONAL_NETWORK` load balancer preserves the client IP but sends no PROXY header, so the PROXY-protocol settings do nothing there and it needs `Local`. `loadBalancerSourceRanges` is valid only on a `LoadBalancer` Service; with another type and a non-empty list the render fails. `Local` has a cost: only nodes running a gateway pod receive traffic, and the load balancer health check moves to the Service's `healthCheckNodePort`. With `emailGateway.replicas: 1`, every reschedule or deploy leaves a short window of refused connections until the health check flips (sending servers retry). A `preStop` sleep on the gateway container or more than one replica shrinks that window. Existing installs render unchanged until you set a value.

## Uninstalling

```bash
helm uninstall mnemoshare --namespace mnemoshare
```

## Troubleshooting

### Check Pod Status

```bash
kubectl get pods -n mnemoshare
kubectl logs -n mnemoshare deployment/mnemoshare
```

### Verify License

```bash
kubectl exec -n mnemoshare deployment/mnemoshare -- mnemocli --version
```

### Test Connection

```bash
kubectl port-forward -n mnemoshare svc/mnemoshare 8080:80
curl http://localhost:8080/health
```

## Support

- Documentation: https://mnemoshare.com/docs
- Email: support@mnemoshare.com
- Issues: https://github.com/mnemoshare/helm-charts/issues

## License

Commercial - License required to run. Get a license at https://mnemoshare.com/pricing
