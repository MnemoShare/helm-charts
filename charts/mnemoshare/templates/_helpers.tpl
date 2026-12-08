{{/*
Expand the name of the chart.
*/}}
{{- define "mnemoshare.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Create a default fully qualified app name.
*/}}
{{- define "mnemoshare.fullname" -}}
{{- if .Values.fullnameOverride }}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- $name := default .Chart.Name .Values.nameOverride }}
{{- if contains $name .Release.Name }}
{{- .Release.Name | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" }}
{{- end }}
{{- end }}
{{- end }}

{{/*
Create chart name and version as used by the chart label.
*/}}
{{- define "mnemoshare.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Common labels.

Emits the standard k8s recommended labels plus any user-supplied
.Values.commonLabels entries. commonLabels are deliberately NOT included
in selectorLabels: spec.selector.matchLabels is immutable on Deployment/
StatefulSet, so injecting extra labels there would break in-place upgrades
for any chart consumer (especially tenants being migrated from the
operator's old mnemoshare-saas chart).
*/}}
{{- define "mnemoshare.labels" -}}
helm.sh/chart: {{ include "mnemoshare.chart" . }}
{{ include "mnemoshare.selectorLabels" . }}
{{- if .Chart.AppVersion }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- with .Values.commonLabels }}
{{ toYaml . }}
{{- end }}
{{- end }}

{{/*
Selector labels — DO NOT add fields here without a migration plan.
Selector labels land in spec.selector.matchLabels which is immutable.
*/}}
{{- define "mnemoshare.selectorLabels" -}}
app.kubernetes.io/name: {{ include "mnemoshare.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{/*
Deployment-mode helpers for optional in-cluster dependencies.

Each helper resolves the effective mode for a dependency from either the
explicit .Values.<dep>.mode field (preferred) or the legacy .enabled /
.external.enabled flags (backwards compatibility). Three possible outputs:

  inCluster — chart should render the dependency's workload templates
  external  — chart should NOT render workloads; consumer reads .external.url
  disabled  — dependency is not configured at all

Default values produce identical gate decisions to the pre-1.20 chart:
  redis.enabled=true             → inCluster      (was: rendered)
  redis.external.enabled=true    → external       (was: not rendered)
  neither                        → disabled       (was: not rendered)
  clamav.enabled=true            → inCluster
  clamav.external.enabled=true   → external
  neither                        → disabled
  stepCA.enabled=true            → inCluster
  stepCA.enabled=false           → disabled

So existing consumers see byte-identical renders. New consumers (and the
operator) should set .Values.<dep>.mode explicitly.
*/}}
{{/*
Validates that a deployment-mode string is one of the three accepted values.
Bail loudly at install/template time if not — silently mis-typed modes
(e.g. "incluster" / "in-cluster" / "InCluster") would otherwise cause
every gate to evaluate false, no workloads to render, and no error.

`inCluster` being camelCase while `external` / `disabled` are lowercase
makes this error-prone, so the validator is strict on exact match.

Usage: pass a dict {mode: <string>, field: <values-path>} for the error message.
*/}}
{{- define "mnemoshare.validateMode" -}}
{{- $mode := .mode -}}
{{- $field := .field -}}
{{- if and $mode (not (has $mode (list "inCluster" "external" "disabled"))) -}}
{{- fail (printf "%s must be one of: inCluster, external, disabled (got %q). Note: inCluster is camelCase; external and disabled are lowercase." $field $mode) -}}
{{- end -}}
{{- end }}

{{- define "mnemoshare.redisMode" -}}
{{- include "mnemoshare.validateMode" (dict "mode" .Values.redis.mode "field" "redis.mode") -}}
{{- if .Values.redis.mode -}}
{{- .Values.redis.mode -}}
{{- else if .Values.redis.enabled -}}
inCluster
{{- else if and .Values.redis.external .Values.redis.external.enabled -}}
external
{{- else -}}
disabled
{{- end -}}
{{- end }}

{{- define "mnemoshare.icapMode" -}}
{{- include "mnemoshare.validateMode" (dict "mode" .Values.clamav.mode "field" "clamav.mode") -}}
{{- if .Values.clamav.mode -}}
{{- .Values.clamav.mode -}}
{{- else if .Values.clamav.enabled -}}
inCluster
{{- else if and .Values.clamav.external .Values.clamav.external.enabled -}}
external
{{- else -}}
disabled
{{- end -}}
{{- end }}

{{/* ICAP_REQUIRED for external ClamAV: shared by the api, worker, ICES and mail gateways. */}}
{{- define "mnemoshare.icapExternalRequired" -}}
{{- .Values.clamav.external.required | default false -}}
{{- end }}

{{/* Trimmed like the app trims ICAP_URL: a whitespace-only value is no scanner. */}}
{{- define "mnemoshare.icapExternalURL" -}}
{{- .Values.clamav.external.url | default "" | toString | trim -}}
{{- end }}

{{- define "mnemoshare.stepCAMode" -}}
{{- include "mnemoshare.validateMode" (dict "mode" .Values.stepCA.mode "field" "stepCA.mode") -}}
{{- if .Values.stepCA.mode -}}
{{- .Values.stepCA.mode -}}
{{- else if .Values.stepCA.enabled -}}
inCluster
{{- else -}}
disabled
{{- end -}}
{{- end }}

{{/*
Create the name of the service account to use
*/}}
{{- define "mnemoshare.serviceAccountName" -}}
{{- if .Values.serviceAccount.create }}
{{- default (include "mnemoshare.fullname" .) .Values.serviceAccount.name }}
{{- else }}
{{- default "default" .Values.serviceAccount.name }}
{{- end }}
{{- end }}

{{/*
Resolve a chart-generated secret value: explicit value, else the value already
in the release Secret, else generate. lookup is empty without cluster access:
install renders then generate, upgrade renders fail rather than rotate the key.
Argo CD renders as an install and cannot be detected here. Memoized per render
because generators are not deterministic across includes.
Args: root, name (memo key), explicit, secretKey, generator ("alnum32"|"base64key32"|"ecdsa"), impact.
base64key32 is 32 base64 characters from 24 random bytes (192 bits); alnum32 carries about 190.
*/}}
{{- define "mnemoshare.stableSecretValue" -}}
{{- $root := .root -}}
{{- if .explicit -}}
{{- .explicit -}}
{{- else -}}
{{- if not (hasKey $root.Values "_generatedSecrets") -}}
{{- $_ := set $root.Values "_generatedSecrets" (dict) -}}
{{- end -}}
{{- $memo := index $root.Values "_generatedSecrets" -}}
{{- if not (hasKey $memo .name) -}}
{{- $existing := lookup "v1" "Secret" $root.Release.Namespace (printf "%s-secrets" (include "mnemoshare.fullname" $root)) -}}
{{- if and $existing $existing.data (index $existing.data .secretKey) -}}
{{- $_ := set $memo .name (index $existing.data .secretKey | b64dec) -}}
{{- else if $root.Release.IsUpgrade -}}
{{- if lookup "v1" "Secret" $root.Release.Namespace "" -}}
{{- fail (printf "refusing to generate a new %s on upgrade: the previous value was not found in Secret %s-secrets and %s. Set encryption.key / jwt.ecPrivateKey or existingSecrets.encryption / existingSecrets.jwt." .secretKey (include "mnemoshare.fullname" $root) .impact) -}}
{{- else -}}
{{- fail (printf "cannot resolve %s: this is an upgrade render without cluster access (helm template --is-upgrade, helm upgrade --dry-run=client, helm diff without server dry-run), so the existing Secret %s-secrets cannot be read and a new key would make this render differ from the live one (%s). Render with --dry-run=server, or set encryption.key / jwt.ecPrivateKey or existingSecrets.encryption / existingSecrets.jwt." .secretKey (include "mnemoshare.fullname" $root) .impact) -}}
{{- end -}}
{{- else if eq .generator "ecdsa" -}}
{{- $_ := set $memo .name (genPrivateKey "ecdsa") -}}
{{- else if eq .generator "base64key32" -}}
{{- $_ := set $memo .name (randBytes 24) -}}
{{- else -}}
{{- $_ := set $memo .name (randAlphaNum 32) -}}
{{- end -}}
{{- end -}}
{{- index $memo .name -}}
{{- end -}}
{{- end }}

{{/*
JWT EC private key (ECDSA P-256) - provided, existing in the release Secret, or generated
*/}}
{{- define "mnemoshare.jwtECKey" -}}
{{- include "mnemoshare.stableSecretValue" (dict "root" . "name" "jwt" "explicit" .Values.jwt.ecPrivateKey "secretKey" "jwt-ec-private-key" "generator" "ecdsa" "impact" "existing sessions and tokens would be invalidated") -}}
{{- end }}

{{/*
Encryption key (exactly 32 bytes) - provided, existing in the release Secret, or generated
*/}}
{{- define "mnemoshare.encryptionKey" -}}
{{- include "mnemoshare.stableSecretValue" (dict "root" . "name" "encryption" "explicit" .Values.encryption.key "secretKey" "encryption-key" "generator" (ternary "base64key32" "alnum32" (.Values.quickstart.enabled | default false)) "impact" "existing files would become unreadable") -}}
{{- end }}

{{/*
Quickstart profile (quickstart.enabled): single-namespace SQLite install with
bundled Versity S3, Presidio and Tika. These helpers are the only place the
in-namespace service wiring is derived; with quickstart.enabled=false they
return the plain values.
*/}}
{{- define "mnemoshare.s3SecretName" -}}
{{- if .Values.existingSecrets.s3 }}{{ .Values.existingSecrets.s3 }}{{ else }}{{ include "mnemoshare.fullname" . }}-secrets{{ end -}}
{{- end }}

{{- define "mnemoshare.s3AccessKey" -}}
{{- if .Values.quickstart.enabled -}}
{{- include "mnemoshare.stableSecretValue" (dict "root" . "name" "s3access" "explicit" .Values.s3.accessKey "secretKey" "s3-access-key" "generator" "alnum32" "impact" "the bundled S3 store would reject its own credentials") -}}
{{- else -}}
{{- .Values.s3.accessKey -}}
{{- end -}}
{{- end }}

{{- define "mnemoshare.s3SecretKey" -}}
{{- if .Values.quickstart.enabled -}}
{{- include "mnemoshare.stableSecretValue" (dict "root" . "name" "s3secret" "explicit" .Values.s3.secretKey "secretKey" "s3-secret-key" "generator" "base64key32" "impact" "the bundled S3 store would reject its own credentials") -}}
{{- else -}}
{{- .Values.s3.secretKey -}}
{{- end -}}
{{- end }}

{{- define "mnemoshare.tikaUrl" -}}
{{- if .Values.dlp.tikaUrl -}}
{{- .Values.dlp.tikaUrl -}}
{{- else if and .Values.quickstart.enabled .Values.quickstart.tika.enabled -}}
http://{{ include "mnemoshare.fullname" . }}-tika:9998
{{- end -}}
{{- end }}

{{- define "mnemoshare.presidioUrl" -}}
{{- if .Values.dlp.presidioUrl -}}
{{- .Values.dlp.presidioUrl -}}
{{- else if .Values.quickstart.enabled -}}
http://{{ include "mnemoshare.fullname" . }}-presidio:3000
{{- end -}}
{{- end }}

{{- define "mnemoshare.sqlitePersistent" -}}
{{- if and (eq (.Values.database.driver | default "mongodb") "sqlite") .Values.database.sqlite.persistence.enabled -}}true{{- end -}}
{{- end }}

{{/*
Public MCP server URL used for OAuth callback construction and frontend
callback-host validation. Resolution order:
  1. mcp.externalUrl (explicit override)
  2. https://<first mcp.ingress.hosts[].host> if ingress is enabled
  3. empty (OAuth handler will not be registered — same as pre-OAuth behavior)
*/}}
{{- define "mnemoshare.mcpExternalUrl" -}}
{{- if .Values.mcp.externalUrl -}}
{{- .Values.mcp.externalUrl | trimSuffix "/" -}}
{{- else if and .Values.mcp.ingress.enabled .Values.mcp.ingress.hosts -}}
{{- $first := index .Values.mcp.ingress.hosts 0 -}}
{{- if $first.host -}}
{{- printf "https://%s" $first.host -}}
{{- end -}}
{{- end -}}
{{- end }}

{{/*
mnemoshare.integrationEnv emits env vars for the cross-service integration
surface that cmd/api AND cmd/worker (background engine) both need: rich-media
thumbnails, Apache Tika text extraction, Presidio NER, AI-powered DLP, and
the KMS envelope flag. ICAP is handled separately in each consumer because
the api Deployment has historically rendered DEFAULT_ICAP_* from the chart's
ClamAV block; this helper only emits the integrations that are net-new to
the worker post-MNI-27.

Usage:
  env:
    {{- include "mnemoshare.integrationEnv" . | nindent 8 }}

Values consumed (all optional — only emitted when set):
  - .Values.richMedia.url, .Values.richMedia.apiKey OR .Values.richMedia.existingSecret
  - .Values.dlp.tikaUrl
  - .Values.dlp.presidioUrl, .Values.dlp.presidioApiKey
  - .Values.dlp.aiEnabled, .Values.dlp.aiProvider, .Values.dlp.aiModel
  - .Values.dlp.aiApiKey OR .Values.dlp.existingAISecret
  - .Values.kms.envelopeEnabled
*/}}
{{- define "mnemoshare.integrationEnv" -}}
- name: ENVIRONMENT
  value: {{ .Values.environment | default "production" | quote }}
{{- with .Values.richMedia -}}
{{- if .url }}
- name: RICH_MEDIA_URL
  value: {{ .url | quote }}
{{- end }}
{{- if .existingSecret }}
- name: RICH_MEDIA_API_KEY
  valueFrom:
    secretKeyRef:
      name: {{ .existingSecret }}
      key: rich-media-api-key
{{- else if .apiKey }}
- name: RICH_MEDIA_API_KEY
  value: {{ .apiKey | quote }}
{{- end }}
{{- end }}
{{- $tikaUrl := include "mnemoshare.tikaUrl" $ }}
{{- $presidioUrl := include "mnemoshare.presidioUrl" $ }}
{{- with .Values.dlp -}}
{{- if $tikaUrl }}
- name: TIKA_URL
  value: {{ $tikaUrl | quote }}
{{- end }}
{{- if $presidioUrl }}
- name: PRESIDIO_ENABLED
  value: "true"
- name: PRESIDIO_URL
  value: {{ $presidioUrl | quote }}
{{- if $.Values.quickstart.enabled }}
- name: PRESIDIO_MIN_CONFIDENCE
  value: {{ $.Values.quickstart.presidio.minConfidence | quote }}
{{- end }}
{{- if .presidioApiKey }}
- name: PRESIDIO_API_KEY
  value: {{ .presidioApiKey | quote }}
{{- end }}
{{- end }}
- name: DLP_AI_ENABLED
  value: {{ .aiEnabled | default false | quote }}
{{- if .aiProvider }}
- name: AI_PROVIDER
  value: {{ .aiProvider | quote }}
{{- end }}
{{- if .aiModel }}
- name: AI_MODEL
  value: {{ .aiModel | quote }}
{{- end }}
{{- if .existingAISecret }}
- name: AI_API_KEY
  valueFrom:
    secretKeyRef:
      name: {{ .existingAISecret }}
      key: ai-api-key
{{- else if .aiApiKey }}
- name: AI_API_KEY
  value: {{ .aiApiKey | quote }}
{{- end }}
{{- end }}
{{- /* KMS_ENVELOPE_ENABLED is emitted unconditionally; users who override
       .Values.kms to {} or nil still get the safe default so the worker
       decrypt path for existing v2-encrypted files is preserved. */}}
{{- $envelope := true }}
{{- if and .Values.kms (hasKey .Values.kms "envelopeEnabled") }}
{{- $envelope = .Values.kms.envelopeEnabled }}
{{- end }}
- name: KMS_ENVELOPE_ENABLED
  value: {{ $envelope | quote }}
{{- /* DATA_PLANE_KMS_* (MSC-391). Defaults to the app's builtin MKEK when
       provider is unset; SaaS tenants populate provider=aws_kms +
       keyID=alias/msaas/<id> via the operator. Without these, the app
       defaults to provider="" = Builtin, which means an envelopeEnabled=true
       tenant SILENTLY routes through the builtin MKEK derived from
       ENCRYPTION_KEY instead of the per-tenant CMK — bypassing the entire
       KeyGuard isolation model. All four are emitted only when set, so
       legacy / self-hosted installs without an explicit KMS block are
       unaffected. */}}
{{- if and .Values.kms .Values.kms.dataPlaneProvider }}
- name: DATA_PLANE_KMS_PROVIDER
  value: {{ .Values.kms.dataPlaneProvider | quote }}
{{- end }}
{{- if and .Values.kms .Values.kms.dataPlaneKeyID }}
- name: DATA_PLANE_KMS_KEY_ID
  value: {{ .Values.kms.dataPlaneKeyID | quote }}
{{- end }}
{{- if and .Values.kms .Values.kms.dataPlaneRegion }}
- name: DATA_PLANE_KMS_REGION
  value: {{ .Values.kms.dataPlaneRegion | quote }}
{{- end }}
{{- if and .Values.kms .Values.kms.dataPlaneLogicalKeyID }}
- name: DATA_PLANE_KMS_LOGICAL_KEY_ID
  value: {{ .Values.kms.dataPlaneLogicalKeyID | quote }}
{{- end }}
{{- if and .Values.kms .Values.kms.jwtSignerType }}
- name: JWT_SIGNER_TYPE
  value: {{ .Values.kms.jwtSignerType | quote }}
{{- end }}
{{- if and .Values.kms .Values.kms.jwtSigningKeyID }}
- name: JWT_SIGNING_KEY_ID
  value: {{ .Values.kms.jwtSigningKeyID | quote }}
{{- end }}
{{- /* PADES_SIGNING_* (MNS-664/MNS-723). BYOK PAdES document signing with a
       customer-owned CMK reached cross-account by assuming the role in the
       customer's account. Emitted only when set; unset leaves the app on its
       in-pod software signer. ExternalID is optional (confused-deputy guard). */}}
{{- if and .Values.kms .Values.kms.padesSignerType }}
- name: PADES_SIGNER_TYPE
  value: {{ .Values.kms.padesSignerType | quote }}
{{- end }}
{{- if and .Values.kms .Values.kms.padesSigningKeyID }}
- name: PADES_SIGNING_KEY_ID
  value: {{ .Values.kms.padesSigningKeyID | quote }}
{{- end }}
{{- if and .Values.kms .Values.kms.padesSigningRegion }}
- name: PADES_SIGNING_KMS_REGION
  value: {{ .Values.kms.padesSigningRegion | quote }}
{{- end }}
{{- if and .Values.kms .Values.kms.padesRoleARN }}
- name: PADES_SIGNING_KMS_ROLE_ARN
  value: {{ .Values.kms.padesRoleARN | quote }}
{{- end }}
{{- if and .Values.kms .Values.kms.padesExternalID }}
- name: PADES_SIGNING_KMS_EXTERNAL_ID
  value: {{ .Values.kms.padesExternalID | quote }}
{{- end }}
{{- end }}

{{/*
Threat-feed env for the ICES threat-scanning lane. Emits nothing unless
.Values.threatFeed.enabled is true, so pods on installs that don't opt in
carry no THREATFEED_* vars at all. When enabled, the abuse.ch feeds
(URLhaus, Feodo Tracker) are each independently gate-able, and an optional
custom feed can be pointed at any URL. Feeds are refreshed on an interval.

Usage:
  env:
    {{- include "mnemoshare.threatfeedEnv" . | nindent 8 }}

Values consumed (only when .Values.threatFeed.enabled):
  - .Values.threatFeed.refreshSec
  - .Values.threatFeed.urlhaus.enabled, .Values.threatFeed.urlhaus.url
  - .Values.threatFeed.feodo.enabled, .Values.threatFeed.feodo.url
  - .Values.threatFeed.custom.url, .kind, .name
*/}}
{{- define "mnemoshare.threatfeedEnv" -}}
{{- if .Values.threatFeed.enabled }}
- name: THREATFEED_ENABLED
  value: "true"
- name: THREATFEED_REFRESH_SEC
  value: {{ .Values.threatFeed.refreshSec | default 3600 | quote }}
{{- if .Values.threatFeed.urlhaus.enabled }}
- name: THREATFEED_URLHAUS_ENABLED
  value: "true"
{{- if .Values.threatFeed.urlhaus.url }}
- name: THREATFEED_URLHAUS_URL
  value: {{ .Values.threatFeed.urlhaus.url | quote }}
{{- end }}
{{- end }}
{{- if .Values.threatFeed.feodo.enabled }}
- name: THREATFEED_FEODO_ENABLED
  value: "true"
{{- if .Values.threatFeed.feodo.url }}
- name: THREATFEED_FEODO_URL
  value: {{ .Values.threatFeed.feodo.url | quote }}
{{- end }}
{{- end }}
{{- with .Values.threatFeed.malwareBazaar }}
{{- if .enabled }}
- name: THREATFEED_MALWAREBAZAAR_ENABLED
  value: "true"
{{- if .url }}
- name: THREATFEED_MALWAREBAZAAR_URL
  value: {{ .url | quote }}
{{- end }}
{{- end }}
{{- end }}
{{- with .Values.threatFeed.threatFox }}
{{- if .enabled }}
- name: THREATFEED_THREATFOX_ENABLED
  value: "true"
{{- if .url }}
- name: THREATFEED_THREATFOX_URL
  value: {{ .url | quote }}
{{- end }}
{{- if .minConfidence }}
- name: THREATFEED_THREATFOX_MIN_CONFIDENCE
  value: {{ .minConfidence | quote }}
{{- end }}
{{- end }}
{{- end }}
{{- with .Values.threatFeed.abusech }}
{{- if .existingSecret }}
- name: THREATFEED_ABUSECH_AUTH_KEY
  valueFrom:
    secretKeyRef:
      name: {{ .existingSecret }}
      key: {{ .secretKey | default "threatfeed-abusech-auth-key" }}
{{- else if .authKey }}
- name: THREATFEED_ABUSECH_AUTH_KEY
  value: {{ .authKey | quote }}
{{- end }}
{{- end }}
{{- if .Values.threatFeed.custom.url }}
- name: THREATFEED_CUSTOM_URL
  value: {{ .Values.threatFeed.custom.url | quote }}
{{- if .Values.threatFeed.custom.kind }}
- name: THREATFEED_CUSTOM_KIND
  value: {{ .Values.threatFeed.custom.kind | quote }}
{{- end }}
{{- if .Values.threatFeed.custom.name }}
- name: THREATFEED_CUSTOM_NAME
  value: {{ .Values.threatFeed.custom.name | quote }}
{{- end }}
{{- end }}
{{- end }}
{{- end }}

{{/*
Tiered platform-email + SES env (MNS-954). Shared by the api Deployment and any
background engine that sends platform email (worker, ices) — they MUST match the
api's surface or the engine silently can't send.
*/}}
{{- define "mnemoshare.platformEmailEnv" -}}
{{- if .Values.platformEmail.transport }}
- name: PLATFORM_EMAIL_TRANSPORT
  value: {{ .Values.platformEmail.transport | quote }}
{{- end }}
{{- if .Values.platformEmail.fromAddress }}
- name: PLATFORM_EMAIL_FROM_ADDRESS
  value: {{ .Values.platformEmail.fromAddress | quote }}
- name: PLATFORM_EMAIL_FROM_NAME
  value: {{ .Values.platformEmail.fromName | quote }}
{{- end }}
{{- if .Values.platformEmail.ses.region }}
- name: PLATFORM_EMAIL_SES_REGION
  value: {{ .Values.platformEmail.ses.region | quote }}
{{- end }}
{{- if or .Values.platformEmail.ses.accessKeyId .Values.existingSecrets.platformEmailSes }}
- name: PLATFORM_EMAIL_SES_ACCESS_KEY_ID
  valueFrom:
    secretKeyRef:
      name: {{ if .Values.existingSecrets.platformEmailSes }}{{ .Values.existingSecrets.platformEmailSes }}{{ else }}{{ include "mnemoshare.fullname" . }}-secrets{{ end }}
      key: platform-email-ses-access-key-id
- name: PLATFORM_EMAIL_SES_SECRET_KEY
  valueFrom:
    secretKeyRef:
      name: {{ if .Values.existingSecrets.platformEmailSes }}{{ .Values.existingSecrets.platformEmailSes }}{{ else }}{{ include "mnemoshare.fullname" . }}-secrets{{ end }}
      key: platform-email-ses-secret-key
{{- end }}
{{- if .Values.sesAdmin.region }}
- name: SES_ADMIN_REGION
  value: {{ .Values.sesAdmin.region | quote }}
{{- end }}
{{- if .Values.sesAdmin.roleArn }}
- name: SES_ADMIN_ROLE_ARN
  value: {{ .Values.sesAdmin.roleArn | quote }}
{{- end }}
{{- if or .Values.sesAdmin.accessKeyId .Values.existingSecrets.sesAdmin }}
- name: SES_ADMIN_ACCESS_KEY_ID
  valueFrom:
    secretKeyRef:
      name: {{ if .Values.existingSecrets.sesAdmin }}{{ .Values.existingSecrets.sesAdmin }}{{ else }}{{ include "mnemoshare.fullname" . }}-secrets{{ end }}
      key: ses-admin-access-key-id
- name: SES_ADMIN_SECRET_KEY
  valueFrom:
    secretKeyRef:
      name: {{ if .Values.existingSecrets.sesAdmin }}{{ .Values.existingSecrets.sesAdmin }}{{ else }}{{ include "mnemoshare.fullname" . }}-secrets{{ end }}
      key: ses-admin-secret-key
{{- end }}
{{- if .Values.sesEvents.snsTopicArn }}
- name: SES_EVENTS_SNS_TOPIC_ARN
  value: {{ .Values.sesEvents.snsTopicArn | quote }}
{{- end }}
{{- if or .Values.sesEvents.webhookToken .Values.existingSecrets.sesEvents }}
- name: SES_EVENTS_WEBHOOK_TOKEN
  valueFrom:
    secretKeyRef:
      name: {{ if .Values.existingSecrets.sesEvents }}{{ .Values.existingSecrets.sesEvents }}{{ else }}{{ include "mnemoshare.fullname" . }}-secrets{{ end }}
      key: ses-events-webhook-token
{{- end }}
{{- end }}

{{/*
License env shared by every workload that validates the license itself: api,
workflow-worker (Deployment and StatefulSet) and ices. The worker/ices license
refresher reads the key and derives the deployment ID exactly as cmd/api does,
so these MUST be identical across the three or a worker validates as a
different deployment (seat checks fail: pending_account / license_unavailable).
Empty LICENSE_KEY falls back to the key stored in the database.
*/}}
{{- define "mnemoshare.licenseEnv" -}}
- name: LICENSE_KEY
  valueFrom:
    secretKeyRef:
      name: {{ if .Values.existingSecrets.license }}{{ .Values.existingSecrets.license }}{{ else }}{{ include "mnemoshare.fullname" . }}-secrets{{ end }}
      key: license-key
{{- if .Values.license.deploymentId }}
- name: DEPLOYMENT_ID
  value: {{ .Values.license.deploymentId | quote }}
{{- end }}
{{- /* Infrastructure-based deployment ID: namespace name + cluster (kube-system
       UID) is deterministic across pods and restarts, and a copied database
       lands on a new ID. lookup is empty under plain `helm template`. */}}
- name: NAMESPACE_UID
  valueFrom:
    fieldRef:
      fieldPath: metadata.namespace
{{- $kubeSystemNs := (lookup "v1" "Namespace" "" "kube-system") }}
{{- if $kubeSystemNs }}
- name: KUBE_SYSTEM_UID
  value: {{ $kubeSystemNs.metadata.uid | quote }}
{{- end }}
{{- end }}

{{/*
Straggler-sweep cadence policy (internal/mailcadence): default interval, floor
and ceiling. The API validates each org's configured interval against these
and the mail workers clamp with them, so it is rendered on EVERY app pod (api,
worker, ices) regardless of which one hosts the mail-monitoring engine —
unlike mailMonitoringEnv, which only the hosting engine needs. Unset values
fall back to the app defaults (Microsoft follows Google; floor 60s; ceiling
3600s).
*/}}
{{- define "mnemoshare.mailCadenceEnv" -}}
{{- if .Values.mailMonitoring.enabled -}}
- name: GOOGLE_INTERNAL_MAIL_INTERVAL_SEC
  value: {{ .Values.mailMonitoring.internalMailIntervalSec | default 60 | quote }}
{{- with .Values.mailMonitoring.microsoftInternalMailIntervalSec }}
- name: MICROSOFT_INTERNAL_MAIL_INTERVAL_SEC
  value: {{ . | quote }}
{{- end }}
{{- with .Values.mailMonitoring.pollIntervalMinSec }}
- name: MAIL_MONITORING_POLL_INTERVAL_MIN_SEC
  value: {{ . | quote }}
{{- end }}
{{- with .Values.mailMonitoring.pollIntervalMaxSec }}
- name: MAIL_MONITORING_POLL_INTERVAL_MAX_SEC
  value: {{ . | quote }}
{{- end }}
{{- end }}
{{- end }}

{{/*
Google and Microsoft webhook URLs for the pod that hosts the cloud engines (the
worker, or the API when there is no worker) and for the standalone ices pod.
Emitted when mailMonitoring.enabled or cloudDlp.webhooks.enabled. Each URL
defaults to <appUrl>/api/v1/integrations/cloud/webhook/{google,microsoft}.
*/}}
{{- define "mnemoshare.cloudWebhookEnv" -}}
{{- $cdlp := ((.Values.cloudDlp).webhooks).enabled -}}
{{- if or .Values.mailMonitoring.enabled $cdlp }}
{{- $base := trimSuffix "/" (.Values.appUrl | default "") -}}
{{- if and $cdlp (not $base) (not .Values.mailMonitoring.googleWebhookUrl) (not .Values.mailMonitoring.microsoftWebhookUrl) }}
{{- fail "cloudDlp.webhooks.enabled=true renders no webhook URL: set appUrl, or mailMonitoring.googleWebhookUrl / mailMonitoring.microsoftWebhookUrl" }}
{{- end }}
{{- /* Gate each URL independently: an explicitly-set webhook URL must emit
       even when appUrl (and thus $base) is empty. */ -}}
{{- if or $base .Values.mailMonitoring.googleWebhookUrl }}
- name: GOOGLE_WEBHOOK_URL
  value: {{ .Values.mailMonitoring.googleWebhookUrl | default (printf "%s/api/v1/integrations/cloud/webhook/google" $base) | quote }}
{{- end }}
{{- if or $base .Values.mailMonitoring.microsoftWebhookUrl }}
- name: MICROSOFT_WEBHOOK_URL
  value: {{ .Values.mailMonitoring.microsoftWebhookUrl | default (printf "%s/api/v1/integrations/cloud/webhook/microsoft" $base) | quote }}
{{- end }}
{{- end }}
{{- end }}

{{/*
Mail-monitoring env for whichever engine hosts it (worker when embedded, or the
standalone ices pod).
*/}}
{{- define "mnemoshare.mailMonitoringEnv" -}}
{{- if .Values.mailMonitoring.enabled }}
- name: GOOGLE_MAIL_ENROLLMENT_INTERVAL_SEC
  value: {{ .Values.mailMonitoring.enrollmentIntervalSec | default 60 | quote }}
- name: GOOGLE_INTERNAL_MAIL_WATCH_INTERVAL_SEC
  value: {{ .Values.mailMonitoring.internalMailWatchIntervalSec | default 90 | quote }}
{{- include "mnemoshare.mailMonitoringArcEnv" . }}
{{- end }}
{{- end }}

{{/*
ARC sealing identity for the mail-monitoring (ICES) lanes — MEM-155.

The lanes that MODIFY delivered mail (DLP redaction, caution banners, link
rewriting) insert a new copy, which invalidates the sender's DKIM. They seal
that copy so the modification is authenticated and attributable, and they
REFUSE to insert without a key. So a deployment running those lanes must set
this or they stand down.

Config falls back to inboundGateway.arc purely as a convenience for combined
deployments, where one key already exists. ICES must be configurable on its own
(mailMonitoring.arc) because running it does NOT require running a gateway.
*/}}
{{- define "mnemoshare.mailMonitoringArcEnv" -}}
{{- $arc := .Values.mailMonitoring.arc | default dict -}}
{{- $gw := dict -}}
{{- if .Values.inboundGateway -}}
{{- $gw = .Values.inboundGateway.arc | default dict -}}
{{- end -}}
{{- $domain := $arc.domain | default $gw.domain -}}
{{- $selector := $arc.selector | default $gw.selector -}}
{{- $secret := $arc.existingSecret | default $gw.existingSecret -}}
{{- $secretKey := $arc.secretKey | default "arc-private-key" -}}
{{- $inline := $arc.privateKey | default $gw.privateKey -}}
{{- if $domain }}
- name: ARC_DOMAIN
  value: {{ $domain | quote }}
{{- end }}
{{- if $selector }}
- name: ARC_SELECTOR
  value: {{ $selector | quote }}
{{- end }}
{{- if $secret }}
- name: ARC_PRIVATE_KEY
  valueFrom:
    secretKeyRef:
      name: {{ $secret }}
      key: {{ $secretKey }}
{{- else if $inline }}
- name: ARC_PRIVATE_KEY
  value: {{ $inline | quote }}
{{- end }}
{{- end }}

{{/*
API callback env for a background engine (worker/ices) that calls the app API.
Emitted ONLY when explicitly configured (apiUrl / apiKey / existingAPIKeySecret)
so SaaS tenants whose reconciler injects these via ConfigMap are untouched.
apiUrl defaults to the in-cluster service; the key comes from a secret when
existingAPIKeySecret is set, else an inline apiKey.
*/}}
{{- define "mnemoshare.workerApiCallbackEnv" -}}
{{- if or .Values.workflowWorker.apiUrl .Values.workflowWorker.apiKey .Values.workflowWorker.existingAPIKeySecret }}
- name: MNEMOSHARE_API_URL
  value: {{ .Values.workflowWorker.apiUrl | default (printf "http://%s:%v/api/v1" (include "mnemoshare.fullname" .) .Values.service.port) | quote }}
{{- if .Values.workflowWorker.existingAPIKeySecret }}
- name: MNEMOSHARE_API_KEY
  valueFrom:
    secretKeyRef:
      name: {{ .Values.workflowWorker.existingAPIKeySecret }}
      key: {{ .Values.workflowWorker.apiKeySecretKey | default "gateway-api-key" }}
{{- else if .Values.workflowWorker.apiKey }}
- name: MNEMOSHARE_API_KEY
  value: {{ .Values.workflowWorker.apiKey | quote }}
{{- end }}
{{- end }}
{{- end }}

{{/* Vault kubernetes-auth token, projected (the default SA token is not mounted). */}}
{{- define "mnemoshare.vault.k8sTokenEnv" -}}
{{- if .Values.vault.kubernetesAuth.enabled }}
- name: VAULT_K8S_TOKEN_PATH
  value: {{ .Values.vault.kubernetesAuth.tokenPath | quote }}
{{- end }}
{{- end -}}

{{- define "mnemoshare.vault.k8sTokenMount" -}}
{{- if .Values.vault.kubernetesAuth.enabled }}
- name: vault-k8s-token
  mountPath: {{ dir .Values.vault.kubernetesAuth.tokenPath }}
  readOnly: true
{{- end }}
{{- end -}}

{{- define "mnemoshare.vault.k8sTokenVolume" -}}
{{- if .Values.vault.kubernetesAuth.enabled }}
- name: vault-k8s-token
  projected:
    sources:
      - serviceAccountToken:
          path: {{ base .Values.vault.kubernetesAuth.tokenPath }}
          audience: {{ .Values.vault.kubernetesAuth.audience | quote }}
          expirationSeconds: {{ .Values.vault.kubernetesAuth.expirationSeconds | default 3600 }}
{{- end }}
{{- end -}}

{{/*
Ingress controller: nginx (default) or edge (MnemoShare Edge, Traefik).
*/}}
{{- define "mnemoshare.ingressController" -}}
{{- $c := default "nginx" .Values.ingress.controller -}}
{{- if not (has $c (list "nginx" "edge")) -}}
{{- fail (printf "ingress.controller must be nginx or edge, got %q" $c) -}}
{{- end -}}
{{- $c -}}
{{- end }}

{{/*
IngressClass for any Ingress in this chart. Args: dict "ctx" <root> "name" <class when controller=nginx>.
With controller=edge the class is ingress.edge.className regardless of the per-ingress className.
*/}}
{{- define "mnemoshare.ingressClassName" -}}
{{- if eq (include "mnemoshare.ingressController" .ctx) "edge" -}}
{{- .ctx.Values.ingress.edge.className | default "mnemoshare-edge" -}}
{{- else -}}
{{- .name -}}
{{- end -}}
{{- end }}

{{/*
Ingress annotations as YAML. Args: dict "ctx" <root> "annotations" <map>.
With controller=edge every nginx.ingress.kubernetes.io/* key is dropped; Edge needs none of them.
*/}}
{{- define "mnemoshare.ingressAnnotations" -}}
{{- $ann := .annotations | default dict -}}
{{- if eq (include "mnemoshare.ingressController" .ctx) "edge" -}}
{{- $kept := dict -}}
{{- range $k, $v := $ann -}}
{{- if not (hasPrefix "nginx.ingress.kubernetes.io/" $k) -}}
{{- $_ := set $kept $k $v -}}
{{- end -}}
{{- end -}}
{{- $ann = $kept -}}
{{- end -}}
{{- if $ann -}}
{{- toYaml $ann -}}
{{- end -}}
{{- end }}

{{/*
Namespaces whose pods may reach the app through the ingress controller (JSON list).
*/}}
{{- define "mnemoshare.ingressNamespaces" -}}
{{- $ns := list -}}
{{- if eq (include "mnemoshare.ingressController" .) "edge" -}}
{{- $ns = append $ns (.Values.networkPolicy.edgeNamespace | default "mnemoshare-edge") -}}
{{- else -}}
{{- $ns = append $ns (.Values.networkPolicy.ingressNamespace | default "ingress-nginx") -}}
{{- end -}}
{{- range (.Values.networkPolicy.extraIngressNamespaces | default list) -}}
{{- $ns = append $ns . -}}
{{- end -}}
{{- toJson (uniq $ns) -}}
{{- end }}

{{/*
namespaceSelector body for the ingress controller namespace(s); pipe through nindent.
*/}}
{{- define "mnemoshare.ingressNamespaceSelector" -}}
{{- $ns := include "mnemoshare.ingressNamespaces" . | fromJsonArray -}}
{{- if eq (len $ns) 1 -}}
matchLabels:
  kubernetes.io/metadata.name: {{ index $ns 0 }}
{{- else -}}
matchExpressions:
  - key: kubernetes.io/metadata.name
    operator: In
    values:
    {{- range $ns }}
      - {{ . }}
    {{- end }}
{{- end -}}
{{- end }}

{{/* Parses a Kubernetes memory quantity (512Mi, 1Gi, 500M, 5e8, 1073741824) to bytes. */}}
{{- define "mnemoshare.quantityBytes" -}}
{{- $q := . -}}
{{- if or (kindIs "float64" $q) (kindIs "int64" $q) (kindIs "int" $q) -}}
{{- printf "%d" (int64 $q) -}}
{{- else -}}
{{- $s := toString $q -}}
{{- if not (regexMatch "^([0-9]+(\\.[0-9]+)?)([eE][+-]?[0-9]+)?([A-Za-z]*)$" $s) -}}{{- fail (printf "unsupported memory quantity %q" $s) -}}{{- end -}}
{{- $num := regexFind "^[0-9]+(\\.[0-9]+)?" $s -}}
{{- $rest := trimPrefix $num $s -}}
{{- $exp := regexFind "^[eE][+-]?[0-9]+" $rest -}}
{{- $suf := trimPrefix $exp $rest -}}
{{- $mult := dict "" 1.0 "n" 0.000000001 "u" 0.000001 "m" 0.001 "k" 1000.0 "K" 1000.0 "M" 1000000.0 "G" 1000000000.0 "T" 1000000000000.0 "P" 1000000000000000.0 "E" 1000000000000000000.0 "Ki" 1024.0 "Mi" 1048576.0 "Gi" 1073741824.0 "Ti" 1099511627776.0 "Pi" 1125899906842624.0 "Ei" 1152921504606846976.0 -}}
{{- if not (hasKey $mult $suf) -}}{{- fail (printf "unsupported memory quantity %q" $s) -}}{{- end -}}
{{- $v := float64 $num -}}
{{- if $exp -}}
{{- $e := trimPrefix "+" (trimPrefix "e" (lower $exp)) | atoi -}}
{{- $ae := $e -}}{{- if lt $e 0 -}}{{- $ae = mul $e -1 -}}{{- end -}}
{{- if gt $ae 30 -}}{{- fail (printf "unsupported memory quantity %q" $s) -}}{{- end -}}
{{- range until $ae -}}{{- if gt $e 0 -}}{{- $v = mulf $v 10.0 -}}{{- else -}}{{- $v = divf $v 10.0 -}}{{- end -}}{{- end -}}
{{- end -}}
{{- printf "%d" (int64 (mulf $v (get $mult $suf))) -}}
{{- end -}}
{{- end }}

{{/* Env for emailGateway.misdirected.*, emitted only for keys that are set. */}}
{{- define "mnemoshare.emailGatewayMisdirectedEnv" -}}
{{- $m := .Values.emailGateway.misdirected | default dict -}}
{{- $limit := ((.Values.emailGateway.resources | default dict).limits | default dict).memory -}}
{{- range $pair := list (list "checkTimeoutMs" "MISDIRECTED_CHECK_TIMEOUT_MS") (list "maxHeldBytes" "MISDIRECTED_MAX_HELD_BYTES") (list "syncIntervalSec" "MISDIRECTED_SYNC_INTERVAL_SEC") -}}
{{- $key := index $pair 0 -}}
{{- $val := get $m $key -}}
{{- if and (not (kindIs "invalid" $val)) (ne (printf "%v" $val) "") -}}
{{- $ok := false -}}
{{- if or (kindIs "float64" $val) (kindIs "int64" $val) (kindIs "int" $val) -}}
{{- $f := float64 $val -}}
{{- if and (ge $f 1.0) (eq $f (floor $f)) (lt $f 9e18) -}}{{- $ok = true -}}{{- end -}}
{{- else if and (kindIs "string" $val) (regexMatch "^[1-9][0-9]{0,17}$" $val) -}}{{- $ok = true -}}
{{- end -}}
{{- if not $ok -}}{{- fail (printf "emailGateway.misdirected.%s must be a positive integer, got %v" $key $val) -}}{{- end -}}
{{- $n := int64 $val -}}
{{- if and (eq $key "maxHeldBytes") $limit -}}
{{- $limitBytes := include "mnemoshare.quantityBytes" $limit | int64 -}}
{{- if gt (mul $n 2) $limitBytes -}}{{- fail (printf "emailGateway.misdirected.maxHeldBytes (%d) exceeds half of emailGateway.resources.limits.memory (%v); the work queue and DLP parsing share that memory, so raise the limit or lower the cap" $n $limit) -}}{{- end -}}
{{- end }}
- name: {{ index $pair 1 }}
  value: {{ printf "%d" $n | quote }}
{{- end -}}
{{- end -}}
{{- end }}

{{/*
TRUSTED_PROXY_CIDRS for the processes that read X-Forwarded-For (api, mcp-admin).
Required whenever an Ingress fronts the api or mcp pods: the application default
trusts every private-range peer, so a client on the cluster network could forge
its IP. An entry with the same name in extraEnv wins; it is not rendered twice.
*/}}
{{- define "mnemoshare.trustedProxyEnv" -}}
{{- $cidrs := .root.Values.network.trustedProxyCIDRs -}}
{{- if kindIs "slice" $cidrs }}{{ $cidrs = join "," $cidrs }}{{ end -}}
{{- $overridden := false -}}
{{- range .extraEnv }}{{ if eq .name "TRUSTED_PROXY_CIDRS" }}{{ $overridden = true }}{{ end }}{{ end -}}
{{- $fronted := or .root.Values.ingress.enabled (and .root.Values.mcp.enabled .root.Values.mcp.ingress.enabled) -}}
{{- if and $fronted (not $cidrs) (not $overridden) -}}
{{- fail "network.trustedProxyCIDRs is required when an Ingress is enabled: set it to the range your ingress controller or load balancer connects from (for example the cluster pod CIDR), or \"none\" when clients reach the api Service directly. Never a catch-all (0.0.0.0/0, ::/0, all of RFC1918)." -}}
{{- end -}}
{{- if and $cidrs (not $overridden) }}
- name: TRUSTED_PROXY_CIDRS
  value: {{ $cidrs | quote }}
{{- end }}
{{- end }}

{{/*
PriorityClass for a pod template: the component's own priorityClassName, else the global one.
A component value of "-" renders none even when the global one is set.
Call with (list $ <component values or dict>).
*/}}
{{- define "mnemoshare.priorityClassName" -}}
{{- $root := index . 0 -}}
{{- $component := index . 1 -}}
{{- $own := $component.priorityClassName | default "" | trim -}}
{{- $global := $root.Values.priorityClassName | default "" | trim -}}
{{- if eq $global "-" -}}
{{- fail "priorityClassName: '-' is only valid on a component; leave the global empty for no class" -}}
{{- end -}}
{{- if ne $own "-" -}}
{{- default $global $own -}}
{{- end -}}
{{- end }}
