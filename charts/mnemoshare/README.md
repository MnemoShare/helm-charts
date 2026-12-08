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

## Configuration

### Format migrations during standalone upgrades

`formatMigrations.mode` controls the standalone chart's pre-install/pre-upgrade format
migration orchestration:

> **Safety requirement:** never run `helm upgrade --atomic` with
> `formatMigrations.mode=automatic`. Helm does not expose the `--atomic` flag to
> templates, so the chart cannot enforce this at render time. A post-migration
> upgrade failure followed by automatic rollback could restart old writers
> against the migrated database. Retry the same target forward instead.

- `automatic` (default) renders a pre-install/pre-upgrade hook using the target application
  image. The plan runs before any disruption. An `ordinary` decision preserves
  the running fleet; a `maintenance` decision removes the API HPA and enabled
  workflow-worker/ICES KEDA controllers, scales only the seven application-plane
  components to zero, waits for their pods to terminate, and then applies and
  verifies the plan. Maintenance is one-way: old controllers are never restored;
  Helm applies the target manifests and recreates their desired replicas and
  autoscalers. Redis, ClamAV, Step-CA, and MinIO remain running.
- `operator` renders no chart-owned migration authority because the operator owns
  the complete lifecycle. The chart emits no migration Job, state or target
  objects, cleanup or mode-fence hooks, RBAC, ServiceAccounts, or migration
  NetworkPolicies, and does not require Kubernetes API targets for them.
- `disabled` renders no migration Job for externally coordinated maintenance.
  Disabled mode retains the chart-owned pre-upgrade fence and pre-delete cleanup
  path that reject unresolved release-owned automatic-migration state. Resolve it
  by retrying the exact frozen automatic target or by an explicit external state
  handoff. Operator mode assumes that state ownership and reconciliation itself.

In automatic mode, the target-image CLI contract is application-owned and
provisional until the corresponding application release lands. The target image
supplies the dedicated executable at this stable path (and `/bin/sh` for the
decision-bound apply dispatch):

```text
/usr/local/bin/mnemoshare-migrate plan --contract embedded --expect-contract-fingerprint FINGERPRINT --result /migration/artifacts/result.json --output /migration/artifacts/plan.json
/usr/local/bin/mnemoshare-migrate apply --contract embedded --expect-contract-fingerprint FINGERPRINT --expect-plan-digest DIGEST --exclusive --bootstrap-policy provision-untracked --status /run/mnemoshare-migration/status/status.json --termination-file /run/mnemoshare-migration/status/termination.json --termination-message-file /run/mnemoshare-migration/termination-message
/usr/local/bin/mnemoshare-migrate verify --contract embedded --expect-contract-fingerprint FINGERPRINT --expect-plan-digest DIGEST
```

The vendored migration-operation v1 bundle is still unreleased and is refreshed
in full from one exact application commit, including its README and schema.
Once v1 is first released, every artifact freezes and grammar changes require
a new contract version.

The result must be exactly a `decision` plus a 64-character lowercase hexadecimal
`planDigest`; extra fields, malformed digests, and unknown decisions fail closed
before any drain. An ordinary plan does not drain, but
still applies without `--exclusive` so safe `initialize-current` ledger
baselines persist. A maintenance plan drains first and applies with
`--exclusive`; the application CLI rejects migration, adoption, and resume
actions without that flag.
After a maintenance drain, failures intentionally leave the application plane
down so a retry can continue forward with the same target image. Failed hook
Jobs are retained for diagnosis.
Apply has no Kubernetes `activeDeadlineSeconds`: the application-owned progress
watchdog must write its canonical terminal status before the container exits.
`migrationOperation.uninstrumentedActiveDeadlineSeconds` separately bounds the
plan and verify Jobs, which do not publish progress snapshots.

Target identity, sticky decision, plan digest, and replica census are captured
in an immutable, target-keyed ConfigMap before the first scale-down. Retries
validate it; maintenance can never downgrade to ordinary and digest drift fails
closed with the plane still down. Controller and autoscaler discovery uses the
release instance/component labels rather than constructed names, so a
`nameOverride` or `fullnameOverride` transition still drains and recovers the
old owners selected by their actual names.

Automatic mode requires `image.digest` in exact lowercase
`sha256:<64 hex>` form. The API, workflow/background/cloud worker, email and
inbound gateways, SFTP gateway, ICES, MCP, and all three migration commands are
rendered from the same `image.repository@image.digest` reference. MCP and SFTP
are application peers with `persistence=none`, so they are excluded from the
writer replica census and scale-down set; they are still included in the
post-drain pod-termination fence before migration begins. Divergent legacy MCP
or SFTP image, command, transport, port, or logging values fail explicitly.

The chart vendors deployment contract v1 from application commit
`fbe8a553d041855f6763b19bf7c618e85e5c6402`. Because chart `appVersion` 0.18.11
predates that commit, enabling MCP or SFTP requires the exact `sourceCommit`,
vendored `contractFingerprint`, and an explicit `imageDigest` equal to global
`image.digest`. MCP/SFTP always render that repository@digest, even outside
automatic migration mode. This verifies the declared immutable identities and
their equality; it cannot prove that an image was built from the declared
source without an external signed build-provenance attestation.

The hook reads inline MongoDB/PostgreSQL settings from a pre-upgrade target
snapshot Secret, so it never accidentally consumes the old release's generated
Secret. A target `existingSecrets.mongodb` or `existingSecrets.postgres`
reference is copied to a target-keyed immutable Secret before planning and must
therefore exist before `helm upgrade`.
Automatic mode rejects SQLite because the hook cannot share the API container's
local filesystem, and currently rejects every driver other than MongoDB and
PostgreSQL because no target connection environment is wired for them. Use
operator/disabled mode to coordinate those migrations externally. The hook pod
inherits the chart's global `dnsConfig`, `nodeSelector`, `affinity`, and
`tolerations`, so it reaches the database from the same scheduled environment
as the application workloads.

The Kubernetes orchestrator runs from the shell-capable `alpine/k8s:1.31.0`
toolbox at its multi-architecture digest (rather than the distroless upstream
kubectl image). The default digest is pinned in `values.yaml`; changing it is an
explicit supply-chain decision. Resource probes use
`kubectl get --ignore-not-found -o name`: a genuine absence is skipped, while
authorization, discovery, and transport failures still fail the hook.
When chart-level NetworkPolicy is enabled, the hook pods participate in the
same default-deny selector and receive dedicated hook-scoped egress policies.
Set `formatMigrations.networkPolicy.databaseCIDRs` and
`kubernetesApiTargets` to the exact destinations observed by your CNI; the
database port defaults to 27017 for MongoDB or 5432 for PostgreSQL and can be
overridden with `databasePort`. The migration policy permits only DNS, those
database targets, and those API targets; cleanup has no database access.

With `networkPolicy.enabled=true`, an unset destination CIDR (database, external
Redis, email relay database, hook database, Kubernetes API) falls back to the
port only, to any destination; `helm install/upgrade` NOTES list each fallback in
effect. Set `networkPolicy.strict=true` (recommended for regulated installs) to
turn every fallback into a render failure naming the value to set.

The pre-install hook requires a fresh database to plan ordinary, then applies and
verifies its current-format baseline before any writer boots; a maintenance
decision on a fresh install fails closed. If plan fails, no workloads were touched. If an
ordinary apply/verify fails, the old fleet remains running. If maintenance
apply/verify fails after drain, inspect the retained hook Job and retry the same
target chart/image forward; do not roll back across a possibly applied format
migration. The retry replaces hook support resources and resumes from the
persisted ledger state.
If the pre-install hook completed but Helm later failed while applying ordinary
release resources, retrying the exact target with `helm upgrade --install`
reuses that retained ordinary plan. An install-origin state is never reused for
a maintenance decision.

The narrowly scoped ServiceAccount, Role, RoleBinding, NetworkPolicy, and target snapshot use
`before-hook-creation` cleanup and therefore persist until the next automatic
upgrade attempt replaces them. This is intentional: Helm executes weighted
hooks serially and considers these non-Job resources successful immediately;
adding `hook-succeeded` would delete them before the later migration Job could
use them. The orchestrator attaches only replaceable RBAC and policy support to
its own Job UID. The immutable target credential snapshot is deliberately not
Job-owned: deleting a failed Job is asynchronous, and cascading that Secret
could race the next retry after it validated the snapshot. It remains alongside
the target-keyed state until successful post-upgrade cleanup. A failed Job,
desired-replica ConfigMap, credential snapshot, and prerequisites remain for diagnosis.
A separate cleanup hook runs only after a successful automatic install/upgrade,
or on uninstall. Failed active evidence is not removed merely by switching modes.
The cleanup removes superseded state and credential snapshots, then deletes the narrowly scoped support objects; its own
support is likewise Job-owned and garbage-collected. Because pre-delete hooks
come from the installed chart, deployments predating this cleanup path should
upgrade to this chart before uninstalling.

### Required Values

| Parameter | Description | Example |
|-----------|-------------|---------|
| `mongodb.external.uri` | MongoDB connection string | `mongodb://user:pass@host:27017/db` |
| `s3.bucket` | S3 bucket name | `mnemoshare-files` |
| `s3.accessKey` | S3 access key | `AKIA...` |
| `s3.secretKey` | S3 secret key | `xxx` |
| `jwt.ecPrivateKey` | PEM-encoded ECDSA P-256 private key for ES256 JWT signing (generated on first install if empty, then reused from the release Secret on upgrade; a release that never reached `deployed`, such as a failed first install, still counts as a first install, so `helm upgrade --install` retries it until Helm's history limit (10 revisions) prunes revision 1; then `helm uninstall` and install again, or set the key explicitly) | `""` |
| `encryption.key` | File encryption key (32 bytes); if empty, generated on first install and reused from the release Secret on upgrade (not under `helm template`) | `your-key` |
| `license.key` | MnemoShare license key | `your-license` |
| `appUrl` | Application URL | `https://example.com` |

### Optional Values

| Parameter | Description | Default |
|-----------|-------------|---------|
| `replicaCount` | Number of replicas | `2` |
| `image.tag` | Image tag | `latest` |
| `image.digest` | Immutable application/writer digest required by automatic format migrations | Pinned for the chart `appVersion` |
| `ingress.enabled` | Enable ingress | `true` |
| `ingress.controller` | `nginx` or `edge` (MnemoShare Edge/Traefik: class `ingress.edge.className`, nginx annotations dropped, mTLS as `IngressRouteTCP`) | `nginx` |
| `ingress.edge.passthrough.proxyProtocol.enabled` | Send PROXY v2 to the pod on the Edge mTLS route (pair with `mtls.passthroughProxyProtocol.mode`) | `false` |
| `mtls.passthroughProxyProtocol.mode` | App `PASSTHROUGH_PROXY_PROTOCOL`: `off`, `optional`, `required` | `off` |
| `networkPolicy.edgeNamespace` | Controller namespace allowed by NetworkPolicies when `ingress.controller=edge` | `mnemoshare-edge` |
| `networkPolicy.extraIngressNamespaces` | Extra namespaces allowed alongside the controller namespace (e.g. `[ingress-nginx]` during an nginx-to-Edge overlap) | `[]` |
| `autoscaling.enabled` | Enable HPA | `false` |
| `api.embeddedWorkers` | API pod also runs the background, cloud and workflow workers. Set `false` to run the API alone when other workloads host them (see [API-only pods](#api-only-pods)) | `true` |
| `workflowWorker.command` | Dedicated worker command: `run-workers` (all three workers) or `run-core-workers` (background + workflow, with cloud-worker in the [pool](#cloud-worker-pool)) | `workflow-worker` alone |
| `ices.enabled` | Render the cloud-worker pool (see [Cloud-worker pool](#cloud-worker-pool)) | `false` |
| `ices.metrics.enabled` / `workflowWorker.metrics.enabled` | Serve Prometheus metrics (claimable outbox backlog) from the pool / worker pods | `false` |
| `ices.autoscaling.prometheus.serverAddress` / `workflowWorker.autoscaling.prometheus.serverAddress` | Prometheus server for the KEDA backlog trigger (empty keeps the legacy triggers) | `""` |
| `sendgrid.apiKey` | SendGrid API key for emails | `""` |
| `platformEmail.transport` | Tiered outbound email transport (`smtp` or `ses`; empty = auto) | `""` |
| `platformEmail.fromAddress` | Tiered outbound email from-address (empty disables) | `""` |
| `platformEmail.ses.region` | AWS SES region for tiered outbound email | `""` |
| `sesAdmin.region` | SESv2 admin region (domain-authenticated sending) | `""` |
| `sesAdmin.roleArn` | IAM role for SESv2 admin calls | `""` |
| `sesEvents.webhookToken` | Token enabling the SES events webhook | `""` |

See [values.yaml](./values.yaml) for all configuration options.

### Trusted proxies

`network.trustedProxyCIDRs` (comma-separated CIDRs or a list) sets `TRUSTED_PROXY_CIDRS` on the api and mcp pods, the processes that read `X-Forwarded-For`. **It is required whenever `ingress.enabled` or `mcp.ingress.enabled` is true**: the chart fails to render without it (since chart 2.11.0). Empty trusts no proxy: `X-Forwarded-For` is ignored and the TCP peer is the client, so behind an ingress controller or load balancer every client would be recorded as the proxy, sessions would bind to it and network access policies would evaluate it. Set it to the range those pods connect from (usually the cluster pod CIDR, for example `10.244.0.0/16` on kubeadm or `10.42.0.0/16` on k3s); `none` is correct only when clients reach the api Service directly. Never use a catch-all (`0.0.0.0/0`, `::/0`, or all of RFC1918). The api's set must also cover the mcp pod range: mcp-admin forwards the end user's IP to the api, which honours it only from a trusted peer. A `TRUSTED_PROXY_CIDRS` entry in the api's `extraEnv` takes precedence on the api pod, is not rendered twice and satisfies the requirement for the api only; the mcp pod does not read `extraEnv`, so with `mcp.ingress.enabled` you must still set `network.trustedProxyCIDRs`.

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

### API-only pods

By default every API replica runs the image's `run-api-worker` supervisor: the
API plus `background-worker`, `cloud-worker` and `workflow-worker`. An install
that also enables the dedicated worker (`workflowWorker.enabled`) with the
`run-workers` supervisor then runs the workers once per API replica and once
more per worker replica.

To run the workers only in the dedicated worker:

```yaml
api:
  embeddedWorkers: false
workflowWorker:
  enabled: true
  command: ["/usr/local/bin/run-workers"]
```

The API container then runs `/usr/local/bin/mnemoshare-api` directly. The
render fails unless every one of `background-worker`, `cloud-worker` and
`workflow-worker` keeps a resident host (an enabled workload with
`replicas >= 1`, or KEDA `minReplicas >= 1`): the dedicated worker with a
supervisor that hosts them, and/or the [cloud-worker pool](#cloud-worker-pool).
The default worker command (`workflow-worker` alone) is refused because the
background and cloud workers would have no host. Which processes a command
hosts is read from the vendored deployment contract, never guessed.

In this mode the dedicated worker receives the `richMedia`, `dlp` and `kms`
integration env, and `PRESIDIO_ENABLED`, `PRESIDIO_API_KEY` and
`DLP_AI_ENABLED` are rendered on the worker instead of the API pod. Values
supplied through the API's `extraEnv` are not copied: repeat any the workers
need under `workflowWorker.extraEnv`. Size the worker for the whole background
load, since the API replicas no longer share it.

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
  --set sandbox.runner.egress.kubernetesApiTargets[0].cidr=<API server endpoint IP>/32 \
  --set sandbox.runner.egress.kubernetesApiTargets[0].port=<endpoint port>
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
  `networkPolicy.enabled`: the render fails when it is empty, there is no any-destination fallback. Set it to the exact
  destinations observed by your CNI: Calico and Cilium match `ipBlock` after DNAT, so use the endpoints
  (`kubectl get endpointslice -n default -l kubernetes.io/service-name=kubernetes`), not the Service ClusterIP.
  The install NOTES warn on a target with a prefix shorter than `/16` (IPv6: `/64`).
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
  first release that ships it, on the 0.x train and so on every 1.x release. With `sandbox.enabled` the render fails when the
  selected image is a semver below it, rather than crash-looping an `--atomic` install: the effective tag (runner tag,
  `image.tag`, else `appVersion`) when `formatMigrations.mode` is `operator` or `disabled`; under `automatic` (the default) the
  the release the chart's default `image.digest` was pinned from (0.18.11, recorded in the chart, not the chart `appVersion`) while `image.digest` is still that default. A digest you set yourself is trusted: the
  chart cannot tell what it contains, so pin one from a release that ships the runner. The check is skipped when the tag is not
  semver (for example `demo-<sha>`); set `sandbox.minAppVersion=""` to disable it.
- `sandbox.policy.egressAllowedCIDRs` entries raise a warning in the install NOTES when the prefix is `/8` or shorter (IPv6, any
  entry containing `:`: `/32` or shorter), or the entry starts with a private, CGNAT, link-local or unique-local prefix (`10.`,
  `100.64-127.`, `172.16-31.`, `192.168.`, `169.254.`, `fc`/`fd`, `fe80:`). Other wide ranges (for example a public `/9`) are not
  detected. `kubernetesApiTargets` entries warn below `/16` (IPv6: below `/64`).

### Cloud-worker pool

The `ices` workload is the cloud-worker pool: a stateless Deployment of the
application's `cloud-worker` executable (Google and Microsoft mail engines —
Pub/Sub receiver, mailbox and integration polls, remediation, sweepers — plus
the shared messaging engine). Replicas share work through `messaging_outbox`
claims, per-mailbox leases and one Redis leader lock, so the pool scales
horizontally. The engine set is fixed in the binary; nothing in the chart
selects it.

To run `cloud-worker` only in the pool, with background and workflow work on
the StatefulSet:

```yaml
api:
  embeddedWorkers: false
workflowWorker:
  enabled: true
  command: ["/usr/local/bin/run-core-workers"]   # background-worker + workflow-worker
ices:
  enabled: true
  replicas: 2
```

The render refuses to leave any worker process without a host: with
`run-core-workers`, `ices.enabled=false` (or a pool with no resident replica)
fails naming `cloud-worker`. `run-workers` remains valid with or without the
pool; the pool then adds cloud-worker capacity beside the worker's own.

Mail-monitoring settings (`mailMonitoring.*`: `GOOGLE_WEBHOOK_URL`,
`MICROSOFT_WEBHOOK_URL`, `GOOGLE_INTERNAL_MAIL_INTERVAL_SEC`) are rendered on
every container whose command hosts `cloud-worker` — the API pod while
`api.embeddedWorkers` is on, a worker running `run-workers`, the pool — and
on no other container, because the application contract check refuses env a
container's executable does not own. `GOOGLE_INTERNAL_MAIL_WATCH_INTERVAL_SEC`
and `GOOGLE_MAIL_ENROLLMENT_INTERVAL_SEC` are no longer rendered: no
executable in the vendored contract reads them.

#### Autoscaling the pool on outbox backlog

Every pool replica's Pub/Sub receiver drains its subscription into
`messaging_outbox` rows almost immediately, so the Pub/Sub subscription size
under-reports the mail work waiting for the pool. The worker binaries expose
the real signal when their metrics listener is on:

- `mnemoshare_dispatch_backlog_rows{process,engine,kind}` — claimable rows
  (pending, due, unclaimed or past the claim lease) per wire type the process
  handles;
- `mnemoshare_dispatch_backlog_oldest_age_seconds{process,engine}` — age of
  the oldest such row.

```yaml
ices:
  metrics:
    enabled: true            # CLOUD_WORKER_METRICS_ADDR=:9091 + prometheus.io/* annotations
  autoscaling:
    enabled: true
    minReplicas: 2
    prometheus:
      serverAddress: http://prometheus.monitoring.svc:9090
      threshold: "20"        # claimable rows per replica
    subscriptionName: ""     # optional secondary gcp-pubsub trigger
```

The default query is
`sum(mnemoshare_dispatch_backlog_rows{namespace="<release namespace>",process="cloud-worker",engine=~"google|microsoft"})`;
override `prometheus.query` when your Prometheus labels pods differently or
to narrow it to specific wire types. Without `prometheus.serverAddress` the
chart keeps the Pub/Sub trigger alone (today's behaviour). `minReplicas` must
stay >= 1 and defaults to 2 so a rollout never leaves the pool without a
receiver and leader. Load behaviour of the backlog trigger has not been
measured; tune `threshold` against your own traffic.

The same metric drives the dedicated worker through
`workflowWorker.metrics.enabled` and
`workflowWorker.autoscaling.prometheus.serverAddress` (default query
`process="workflow-worker"`). Without it the worker keeps its legacy Redis
list triggers, which on this application line never measure backlog: Redis
carries only Asynq doorbells (one task per outbox row, consumed as soon as a
worker listens) on keyspaced `<customerId>:dispatch-default` /
`-high` queues, not the `asynq:{default,critical,low}:pending` lists the
triggers watch.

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
| `keyguard.roleArn` | `""` | AWS IAM role to assume. Required. |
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

### Upgrade note (chart 2.13.0)

With `sandbox.enabled` and `networkPolicy.enabled`, the render now fails unless `sandbox.runner.egress.kubernetesApiTargets` lists the Kubernetes API server (`cidr` and `port` on every entry). The runner no longer gets ports 443/6443 to any destination when the list is empty. `sandbox.minAppVersion` also fails a render whose selected application image is a semver below the first release that ships the runner (the tag with `formatMigrations.mode` `operator` or `disabled`; the release of the chart's default `image.digest`, 0.18.11, while `image.digest` is that default).

### Upgrade note (chart 2.12.0)

New `priorityClassName` value (default empty). When set, every pod the chart renders (all Deployments, the workflow worker StatefulSet, and the migration Jobs) carries `priorityClassName: <value>`. A component's own `priorityClassName` (`clamav`, `stepCA`, `redis`, `workflowWorker`, `ices`, `emailGateway`, `inboundGateway`, `mcp`, `sftpGateway`, `sandbox.runner`, `formatMigrations`, `migrationOperation`) overrides it, and the value `-` on a component renders no `priorityClassName` there even when the global one is set. The global value must not be `-`; the render fails if it is. The PriorityClass must already exist in the cluster; the chart does not create one, and empty values render the same pods as before.

- The MinIO subchart takes `minio.priorityClassName`; its bucket-setup Job takes none, so the global value does not reach it.
- The pre-upgrade format-migration hook Jobs follow the global value. If the PriorityClass can leave them unschedulable on a full cluster, set `formatMigrations.priorityClassName: "-"` (and `migrationOperation.priorityClassName: "-"` for the operation Job).
- The format-migration target digest (and so the `format-db` Secret name) hashes the whole rendered values, so it changes on this upgrade because of the new keys, as it does for any values change.
- SaaS tenants render from the operator's vendored copy of the chart, so they are unaffected until it is re-vendored.

### Upgrade note: shell-free probes and init containers (chart 2.4.2)

Worker/ICES probes and the MCP init container no longer use `/bin/sh`, `pgrep` or `wget`.
They call `<executable> healthcheck` and `<api executable> wait-for`, so this chart
version **requires an app image whose binaries contain those subcommands** (MNS-1549,
app PR #4081 and its 1.x port). Older images fail the probes (restart loops) and the MCP
init container. Worker and ICES now expose a `health` container port (8082, `/healthz`
and `/readyz`). The format-migration and migration-operation Jobs still use a shell.

### Upgrade note: email gateway low ports and traffic policy (chart 2.11.4)

The email gateway pod now sets the safe sysctl `net.ipv4.ip_unprivileged_port_start=0`, so the non-root, capability-dropped container can bind port 25 (before, it logged `listen tcp :25: bind: permission denied`). The gateway always listens on port 25 (the Service targets it, and without a TLS secret the listener is `25:plain`), so the sysctl is always set. A null `podSecurityContext` now renders. An operator-set `net.ipv4.ip_unprivileged_port_start` in `podSecurityContext.sysctls` is never duplicated and must be a plain integer (the chart fails otherwise); on the gateway pod a value at or below the lowest listener port is kept and a higher value is replaced with `0`, because the sysctl is per pod and would stop the gateway binding port 25. Other pods keep your value. Your cluster must allow that safe sysctl (default on Kubernetes 1.22+ with a kernel of 4.11+).

`emailGateway.listenPorts` is now validated only when a TLS secret is configured (`emailGateway.tls.existingSecret` or `mtls.tls.existingSecret`); without one the gateway listens on `25:plain` and the value is ignored. Entries may be `<port>` or `<port>:plain|starttls|tls`, empty entries from stray commas are skipped, and port 25 is required because the Service targets the fixed `smtp` container port 25. Unlike the operator's `release/0.x` embedded chart used for SaaS tenants (containerPort follows the first `listenPorts` entry, no-TLS default `2525:plain`, ports below 1024 refused), this chart keeps containerPort 25 and binds low ports through the sysctl.

`emailGateway.service.externalTrafficPolicy` (`Cluster` or `Local`; empty renders nothing) and `emailGateway.service.loadBalancerSourceRanges` are new. `externalTrafficPolicy` is rendered only for `LoadBalancer` and `NodePort` Services and any other value fails the render; `loadBalancerSourceRanges` is valid only on a `LoadBalancer` Service. The gateway's source-IP allowlist needs the real client IP: under `Cluster`, kube-proxy rewrites the source to a node IP and the allowlist refuses everything. Set `Local`, or use a PROXY-protocol-capable load balancer together with `emailGateway.proxyProtocol` and `PROXY_PROTOCOL_TRUSTED_CIDRS`. A DigitalOcean `REGIONAL_NETWORK` load balancer sends no PROXY header and needs `Local`. `Local` has a cost: only nodes running a gateway pod receive traffic, and the load balancer health check moves to the Service's `healthCheckNodePort`. With `emailGateway.replicas: 1`, every reschedule or deploy leaves a short window of refused connections until the health check flips (sending servers retry); a `preStop` sleep or more than one replica shrinks it. Existing installs render unchanged until you set a value.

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

### Email gateway deployment contract v1

Enabling `emailGateway` requires `deploymentContract.sourceCommit`,
`deploymentContract.contractFingerprint`, and an explicit
`deploymentContract.imageDigest` equal to the global `image.digest`. The
chart checks the declared source and vendored contract identities and renders
the gateway from that immutable image. It cannot prove that an image was built
from the declared source without an external build-provenance attestation.

Relay and inbound-relay profiles require a persistent spool PVC, created by the
chart or supplied through `emailGateway.relay.persistence.existingClaim`, and a
spool rotation key supplied inline or through
`emailGateway.relay.existingSpoolKeySecret`. Relay SMTP authentication uses
`RELAY_SMTP_AUTH_REQUIRED`; with the default `smtpAuthRequired=true`, relay mode
also requires its MongoDB configuration and selects the token-bearing profile.
When that profile owns the `email-relay-mongo` universe, automatic migrations
plan it before drain and apply it exclusively in the existing migration hook.

When the vendored contract declares the `gateway-spool` durable resource for the
`gateway` profile, gateway mode also gets an encrypted file spool: a
ReadWriteOnce PVC (`emailGateway.spool.persistence.*`, or
`emailGateway.spool.persistence.existingClaim`) mounted at
`emailGateway.spool.dir` (must equal the contract path,
`/var/spool/mnemo-gateway`) and exported as `GATEWAY_SPOOL_DIR`. The
Deployment uses the `Recreate` strategy and rendering fails unless
`emailGateway.replicas` is exactly 1. The root filesystem stays read-only; the
mount is the only writable path. Master-key rotation census participation is
optional in gateway mode: set `emailGateway.relay.existingSpoolKeySecret` (or
`spoolSharedKey`) and `emailGateway.relay.existingAdminKeySecret` (or
`adminKey`), and add `RELAY_SPOOL_REGISTRY_URL` via `emailGateway.extraEnv`.
