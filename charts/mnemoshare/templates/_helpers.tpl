{{/*
Expand the name of the chart.
*/}}
{{- define "mnemoshare.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/* Full target contract digest. Names use a prefix; every persisted object also
stores and validates the complete digest. Hashing all values deliberately makes
credentials, database identity, scheduling and policy part of the attempt. */}}
{{- define "mnemoshare.formatMigrationTargetDigest" -}}
{{- printf "%s\n%s" (include "mnemoshare.applicationImage" (dict "root" . "name" "migration")) (toJson .Values) | sha256sum -}}
{{- end -}}

{{- define "mnemoshare.formatMigrationTargetSuffix" -}}
{{- include "mnemoshare.formatMigrationTargetDigest" . | trunc 24 -}}
{{- end -}}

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

{{/* Non-empty when the API pod supervises the worker processes itself (the image default). */}}
{{- define "mnemoshare.apiEmbeddedWorkers" -}}
{{- $api := .Values.api | default dict -}}
{{- if or (not (hasKey $api "embeddedWorkers")) $api.embeddedWorkers -}}true{{- end -}}
{{- end -}}

{{/* Path of a contract executable by id. */}}
{{- define "mnemoshare.contractExecutablePath" -}}
{{- $contract := fromJson (required "vendored deployment contract is required" (.root.Files.Get "tests/contracts/deployment/v1/contract.json")) -}}
{{- $path := "" -}}
{{- range $contract.executables }}{{- if eq .id $.id }}{{- $path = .path }}{{- end }}{{- end -}}
{{- required (printf "deployment contract declares no %s executable" .id) $path -}}
{{- end -}}

{{/*
Process ids an executable hosts: an adapter's supervised processes, or the
executable's own id. Empty when the vendored contract does not know the path,
which is how an unknown command is refused as hosting nothing.
Input: dict "root" . "executable" <path>
*/}}
{{- define "mnemoshare.contractProcesses" -}}
{{- $contract := fromJson (required "vendored deployment contract is required" (.root.Files.Get "tests/contracts/deployment/v1/contract.json")) -}}
{{- $hosted := list -}}
{{- range $contract.adapters }}{{- if eq .executable $.executable }}{{- $hosted = .processes }}{{- end }}{{- end -}}
{{- range $contract.executables }}{{- if eq .path $.executable }}{{- $hosted = list .id }}{{- end }}{{- end -}}
{{- toJson $hosted -}}
{{- end -}}

{{/* Non-empty when the executable hosts the process. Input: dict "root" "executable" "process" */}}
{{- define "mnemoshare.hostsProcess" -}}
{{- if has .process (include "mnemoshare.contractProcesses" (dict "root" .root "executable" .executable) | fromJsonArray) }}true{{ end -}}
{{- end -}}

{{/* Executable the dedicated worker container runs (workflowWorker.command or the contract's workflow-worker). */}}
{{- define "mnemoshare.workerExecutable" -}}
{{- $command := "" -}}
{{- with .Values.workflowWorker.command }}{{- $command = first . }}{{- end -}}
{{- $command | default (include "mnemoshare.contractExecutablePath" (dict "root" . "id" "workflow-worker")) -}}
{{- end -}}

{{/* Executable the cloud-worker pool (ices) container runs (ices.command or the contract's cloud-worker). */}}
{{- define "mnemoshare.icesExecutable" -}}
{{- $command := "" -}}
{{- with .Values.ices.command }}{{- $command = first . }}{{- end -}}
{{- $command | default (include "mnemoshare.contractExecutablePath" (dict "root" . "id" "cloud-worker")) -}}
{{- end -}}

{{/* Non-empty when the dedicated worker renders with at least one resident replica. */}}
{{- define "mnemoshare.workerResident" -}}
{{- $w := .Values.workflowWorker -}}
{{- if and $w.enabled (or (and (not $w.autoscaling.enabled) (ge (int $w.replicas) 1)) (and $w.autoscaling.enabled (ge (int $w.autoscaling.minReplicas) 1))) }}true{{ end -}}
{{- end -}}

{{/* Non-empty when the cloud-worker pool renders with at least one resident replica. */}}
{{- define "mnemoshare.icesResident" -}}
{{- $i := .Values.ices -}}
{{- if and $i.enabled (or (and (not $i.autoscaling.enabled) (ge (int $i.replicas) 1)) (and $i.autoscaling.enabled (ge (int $i.autoscaling.minReplicas) 1))) }}true{{ end -}}
{{- end -}}

{{/*
Every worker process the image-default adapter supervises beside the API must
have a resident host somewhere in the render: the API pod (embedded workers),
the dedicated worker, or the cloud-worker pool. Fails naming the first process
left without one.
*/}}
{{- define "mnemoshare.requireWorkerHosts" -}}
{{- $contract := fromJson (required "vendored deployment contract is required" (.Files.Get "tests/contracts/deployment/v1/contract.json")) -}}
{{- $default := dict -}}
{{- range $contract.adapters }}{{- if .image_default }}{{- $default = . }}{{- end }}{{- end -}}
{{- $hosted := list -}}
{{- if include "mnemoshare.apiEmbeddedWorkers" . }}{{- $hosted = concat $hosted $default.processes }}{{- end -}}
{{- $workerExecutable := include "mnemoshare.workerExecutable" . -}}
{{- if include "mnemoshare.workerResident" . }}{{- $hosted = concat $hosted (include "mnemoshare.contractProcesses" (dict "root" . "executable" $workerExecutable) | fromJsonArray) }}{{- end -}}
{{- $icesExecutable := include "mnemoshare.icesExecutable" . -}}
{{- if include "mnemoshare.icesResident" . }}{{- $hosted = concat $hosted (include "mnemoshare.contractProcesses" (dict "root" . "executable" $icesExecutable) | fromJsonArray) }}{{- end -}}
{{- range $default.processes }}
{{- if and (ne . "api") (not (has . $hosted)) -}}
{{- fail (printf "api.embeddedWorkers=false leaves %s with no host. Give it one: workflowWorker.enabled=true with a resident replica and a command that hosts it (/usr/local/bin/run-workers hosts background-worker, cloud-worker and workflow-worker; /usr/local/bin/run-core-workers hosts background-worker and workflow-worker beside a cloud-worker pool), or ices.enabled=true with a resident replica for cloud-worker. Rendered: workflowWorker=%q resident=%v, ices=%q resident=%v" . $workerExecutable (ne (include "mnemoshare.workerResident" $) "") $icesExecutable (ne (include "mnemoshare.icesResident" $) "")) -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
Executable the API container runs, read from the vendored deployment contract.
API-only mode is refused unless every worker process the image-default adapter
would have supervised beside the API has another resident host.
*/}}
{{- define "mnemoshare.apiExecutable" -}}
{{- include "mnemoshare.requireWorkerHosts" . -}}
{{- $contract := fromJson (required "vendored deployment contract is required" (.Files.Get "tests/contracts/deployment/v1/contract.json")) -}}
{{- $default := dict -}}
{{- range $contract.adapters }}{{- if .image_default }}{{- $default = . }}{{- end }}{{- end -}}
{{- if include "mnemoshare.apiEmbeddedWorkers" . -}}
{{- required "deployment contract declares no image-default adapter" $default.executable -}}
{{- else -}}
{{- include "mnemoshare.contractExecutablePath" (dict "root" . "id" "api") -}}
{{- end -}}
{{- end -}}

{{/* Bind contract-governed peers to a declared immutable application identity. */}}
{{- define "mnemoshare.requireDeploymentContractIdentity" -}}
{{- $expectedCommit := trim (required "vendored deployment contract provenance is required" (.Files.Get "tests/contracts/deployment/v1/UPSTREAM")) -}}
{{- $expectedCommit = regexFind "(?m)^commit=([a-f0-9]{40})$" $expectedCommit | trimPrefix "commit=" -}}
{{- $sourceCommit := .Values.deploymentContract.sourceCommit | default $expectedCommit -}}
{{- if ne $sourceCommit $expectedCommit -}}{{- fail (printf "deploymentContract.sourceCommit must equal vendored application commit %s" $expectedCommit) -}}{{- end -}}
{{- $raw := required "vendored deployment contract is required" (.Files.Get "tests/contracts/deployment/v1/contract.json") -}}
{{- $contract := fromJson $raw -}}
{{- $fingerprint := .Values.deploymentContract.contractFingerprint | default $contract.fingerprint -}}
{{- if ne $fingerprint $contract.fingerprint -}}{{- fail (printf "deploymentContract.contractFingerprint must equal vendored contract fingerprint %s" $contract.fingerprint) -}}{{- end -}}
{{- $digest := include "mnemoshare.deploymentContractImageDigest" . -}}
{{- if not (regexMatch "^sha256:[a-f0-9]{64}$" $digest) -}}{{- fail "deploymentContract.imageDigest must be sha256:<64 lowercase hex>" -}}{{- end -}}
{{- end -}}

{{- define "mnemoshare.deploymentContractImageDigest" -}}
{{- $selected := .Values.image.digest -}}
{{- if and .Values.migrationOperation .Values.migrationOperation.enabled -}}
{{- $selected = required "migrationOperation.targetImage.digest is required when migrationOperation.enabled=true" .Values.migrationOperation.targetImage.digest -}}
{{- end -}}
{{- $declared := .Values.deploymentContract.imageDigest | default $selected -}}
{{- if ne $declared $selected -}}{{- fail "deploymentContract.imageDigest must equal the application image digest selected for this operation" -}}{{- end -}}
{{- $declared -}}
{{- end -}}

{{- define "mnemoshare.contractApplicationImage" -}}
{{- $repository := required "image.repository is required" .Values.image.repository -}}
{{- if and .Values.migrationOperation .Values.migrationOperation.enabled -}}
{{- $repository = required "migrationOperation.targetImage.repository is required when migrationOperation.enabled=true" .Values.migrationOperation.targetImage.repository -}}
{{- end -}}
{{- printf "%s@%s" $repository (include "mnemoshare.deploymentContractImageDigest" .) -}}
{{- end -}}

{{/* Helm-managed application processes are always production posture. */}}
{{- define "mnemoshare.productionEnvironment" -}}
- name: ENVIRONMENT
  value: "production"
{{- end -}}

{{- define "mnemoshare.deploymentExecutable" -}}
{{- $raw := required "vendored tests/contracts/deployment/v1/contract.json is required" (.root.Files.Get "tests/contracts/deployment/v1/contract.json") -}}
{{- $contract := fromJson $raw -}}
{{- if ne $contract.provenance.schema "mnemoshare.deployment-contract.v1" -}}{{- fail "vendored deployment contract is not canonical v1" -}}{{- end -}}
{{- $found := dict -}}
{{- range $contract.executables -}}{{- if eq .id $.id -}}{{- $_ := set $found "executable" . -}}{{- end -}}{{- end -}}
{{- if not (hasKey $found "executable") -}}{{- fail (printf "vendored deployment contract has no executable %s" .id) -}}{{- end -}}
{{- toJson (get $found "executable") -}}
{{- end -}}

{{- define "mnemoshare.deploymentProfile" -}}
{{- $executable := include "mnemoshare.deploymentExecutable" (dict "root" .root "id" .executable) | fromJson -}}
{{- $found := dict -}}
{{- range $executable.profiles -}}{{- if eq .id $.profile -}}{{- $_ := set $found "profile" . -}}{{- end -}}{{- end -}}
{{- if not (hasKey $found "profile") -}}{{- fail (printf "vendored deployment executable %s has no profile %s" .executable .profile) -}}{{- end -}}
{{- toJson (get $found "profile") -}}
{{- end -}}

{{- define "mnemoshare.deploymentDefaultProfile" -}}
{{- $executable := include "mnemoshare.deploymentExecutable" (dict "root" .root "id" .id) | fromJson -}}
{{- $profile := include "mnemoshare.deploymentProfile" (dict "root" .root "executable" .id "profile" $executable.default_profile) | fromJson -}}
{{- $_ := set $profile "executable" $executable.path -}}
{{- toJson $profile -}}
{{- end -}}

{{- define "mnemoshare.requireUnifiedComponentImage" -}}
{{- $root := .root -}}
{{- $component := .component -}}
{{- $name := .name -}}
{{- if and $component.repository (ne $component.repository $root.Values.image.repository) -}}
{{- fail (printf "%s.image.repository is retired by deployment contract v1; use the unified image.repository" $name) -}}
{{- end -}}
{{- if $component.tag -}}
{{- fail (printf "%s.image.tag is retired by deployment contract v1; contract-governed peers require a digest" $name) -}}
{{- end -}}
{{- if and $component.digest (ne $component.digest $root.Values.deploymentContract.imageDigest) -}}
{{- fail (printf "%s.image.digest is retired by the deployment contract; use the unified image.digest" $name) -}}
{{- end -}}
{{- end -}}

{{- define "mnemoshare.validateMCPContract" -}}
{{- include "mnemoshare.requireDeploymentContractIdentity" . -}}
{{- include "mnemoshare.requireUnifiedComponentImage" (dict "root" . "component" .Values.mcp.image "name" "mcp") -}}
{{- if and (hasKey .Values.mcp.transport "type") (ne (toString .Values.mcp.transport.type) "http") -}}{{- fail "mcp.transport.type is deprecated; the MCP server only serves HTTP" -}}{{- end -}}
{{- if ne (int .Values.mcp.transport.http.containerPort) 9222 -}}{{- fail "mcp.transport.http.containerPort is fixed to 9222 by deployment contract v1; vary only mcp.service.port" -}}{{- end -}}
{{- if and (hasKey .Values.mcp.transport.http "port") (ne (int .Values.mcp.transport.http.port) (int .Values.mcp.service.port)) -}}{{- fail "mcp.transport.http.port is retired; keep it equal to mcp.service.port while migrating values" -}}{{- end -}}
{{- if ne .Values.mcp.logging.level "info" -}}{{- fail "mcp.logging.level is fixed to info by deployment contract v1" -}}{{- end -}}
{{- if ne .Values.mcp.logging.format "json" -}}{{- fail "mcp.logging.format is fixed to json by deployment contract v1" -}}{{- end -}}
{{- if and (not .Values.mcp.apiKey.existingSecret) (not .Values.mcp.apiKey.key) -}}{{- fail "mcp.enabled requires mcp.apiKey.existingSecret or mcp.apiKey.key; the chart will not render a dangling secretKeyRef" -}}{{- end -}}
{{- end -}}

{{- define "mnemoshare.validateSFTPContract" -}}
{{- include "mnemoshare.requireDeploymentContractIdentity" . -}}
{{- include "mnemoshare.requireUnifiedComponentImage" (dict "root" . "component" .Values.sftpGateway.image "name" "sftpGateway") -}}
{{- $command := toJson .Values.sftpGateway.command -}}
{{- if and (ne $command "[]") (ne $command "[\"/usr/local/bin/sftp-gateway\"]") -}}{{- fail "sftpGateway.command is fixed to [/usr/local/bin/sftp-gateway] by deployment contract v1" -}}{{- end -}}
{{- end -}}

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
{{ include "mnemoshare.migrationOperationContractLabels" . }}
{{- range $key, $value := .Values.commonLabels }}
{{- if or (kindIs "string" $value) (kindIs "bool" $value) (and (has (kindOf $value) (list "int" "int64")) (ge (int64 $value) 0)) }}
{{ $key | quote }}: {{ toString $value | quote }}
{{- else }}
{{- fail (printf "commonLabels.%s must be a string or boolean; non-negative integers only via --set (a values file parses every number as a float). Label values must start with an alphanumeric: quote it in the file or use --set-string" $key) }}
{{- end }}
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
Migration-operation/v1 is an explicit adapter for an external controller.
The application owns the operation contract; the chart only renders the
one-shot command and drains the governed writer workloads for maintenance
phases. Ordinary startup remains fail-closed in the application.
*/}}
{{- define "mnemoshare.migrationOperationDown" -}}
{{- if and .Values.migrationOperation .Values.migrationOperation.enabled (has .Values.migrationOperation.phase (list "reset" "down" "apply" "verify")) }}true{{ else }}false{{ end }}
{{- end }}

{{/* Load the generated migration-operation/v1 contract owned by the application. */}}
{{- define "mnemoshare.migrationOperationContract" -}}
{{- $raw := required "vendored tests/contracts/migration-operation/v1/contract.json is required" (.Files.Get "tests/contracts/migration-operation/v1/contract.json") -}}
{{- $contract := fromJson $raw -}}
{{- if ne $contract.provenance.schema "mnemoshare.migration-operation.v1" -}}{{- fail "vendored migration operation contract is not v1" -}}{{- end -}}
{{- if not (regexMatch "^[a-f0-9]{64}$" $contract.fingerprint) -}}{{- fail "vendored migration operation contract has an invalid fingerprint" -}}{{- end -}}
{{- toJson $contract -}}
{{- end }}

{{- define "mnemoshare.migrationOperationExpectedContractFingerprint" -}}
{{- $contract := include "mnemoshare.migrationOperationContract" . | fromJson -}}
{{- $contract.fingerprint -}}
{{- end }}

{{/*
Mark every rendered migration-operation phase with a label-safe identity.
The full digest is an annotation on executable operation resources because a
SHA-256 hex digest is one byte longer than Kubernetes permits in label values.
These intentionally stay out of selectorLabels: selectors are immutable while
an operation contract changes with a release.
*/}}
{{- define "mnemoshare.migrationOperationContractLabels" -}}
{{- if and .Values.migrationOperation .Values.migrationOperation.enabled -}}
{{- $contract := include "mnemoshare.migrationOperationContract" . | fromJson -}}
{{- $version := trimPrefix "mnemoshare.migration-operation." $contract.provenance.schema -}}
mnemoshare.io/migration-operation-contract: {{ $version | quote }}
mnemoshare.io/migration-operation-contract-id: {{ trunc 16 $contract.fingerprint | quote }}
{{- end -}}
{{- end }}

{{- define "mnemoshare.migrationOperationContractAnnotations" -}}
{{- if and .Values.migrationOperation .Values.migrationOperation.enabled -}}
{{- $contract := include "mnemoshare.migrationOperationContract" . | fromJson -}}
mnemoshare.io/migration-operation-contract-fingerprint: {{ $contract.fingerprint | quote }}
{{- end -}}
{{- end }}

{{- define "mnemoshare.migrationOperationTargetImage" -}}
{{- $target := required "migrationOperation.targetImage is required when migrationOperation.enabled=true" .Values.migrationOperation.targetImage -}}
{{- $repo := required "migrationOperation.targetImage.repository is required when migrationOperation.enabled=true" $target.repository -}}
{{- $digest := required "migrationOperation.targetImage.digest is required when migrationOperation.enabled=true" $target.digest -}}
{{- if not (regexMatch "^sha256:[a-f0-9]{64}$" $digest) -}}
{{- fail "migrationOperation.targetImage.digest must be sha256:<64 lowercase hex>" -}}
{{- end -}}
{{- printf "%s@%s" $repo $digest -}}
{{- end }}

{{/* Resolve a writer image, pinning every governed writer to targetImage at up. */}}
{{- define "mnemoshare.writerImage" -}}
{{- $root := .root -}}
{{- $component := .component | default dict -}}
{{- $name := .name | default "application" -}}
{{- if and $root.Values.migrationOperation $root.Values.migrationOperation.enabled (eq $root.Values.migrationOperation.phase "up") }}
  {{- $target := $root.Values.migrationOperation.targetImage -}}
  {{- $targetRepo := required "migrationOperation.targetImage.repository is required when migrationOperation.phase=up" $target.repository -}}
  {{- $targetDigest := required "migrationOperation.targetImage.digest is required when migrationOperation.phase=up" $target.digest -}}
  {{- $repo := $component.repository | default $targetRepo -}}
  {{- $digest := $component.digest | default $targetDigest -}}
  {{- $tag := $component.tag | default "" -}}
  {{- if or (ne $repo $targetRepo) (ne $digest $targetDigest) (ne $tag "") -}}
    {{- fail (printf "migrationOperation.phase=up requires %s to resolve exactly to %s@%s" $name $targetRepo $targetDigest) -}}
  {{- end -}}
  {{- printf "%s@%s" $targetRepo $targetDigest -}}
{{- else if or (eq $root.Values.formatMigrations.mode "automatic") (eq $root.Values.formatMigrations.mode "operator") -}}
  {{- include "mnemoshare.applicationImage" (dict "root" $root "component" $component "name" $name) -}}
{{- else -}}
  {{- $repo := $component.repository | default (required "image.repository is required" $root.Values.image.repository) -}}
  {{- $digest := $component.digest | default "" -}}
  {{- if and (eq $digest "") (eq ($component.repository | default "") "") (eq ($component.tag | default "") "") ($root.Values.image.digest | default "") }}
    {{- $digest = $root.Values.image.digest -}}
  {{- end -}}
  {{- if $digest }}
    {{- if $component.tag }}{{ fail (printf "%s cannot combine image.tag with image.digest" $name) }}{{ end }}
    {{- printf "%s@%s" $repo $digest -}}
  {{- else }}
    {{- $tag := $component.tag | default $root.Values.image.tag | default $root.Chart.AppVersion -}}
    {{- printf "%s:%s" $repo $tag -}}
  {{- end }}
{{- end -}}
{{- end }}

{{/*
Resolve an application database-writer image. Automatic format migration mode
closes every writer over one immutable global repository@digest; other modes
retain the chart's historical repository:tag fallback behavior.
Input: dict "root" . ["component" .Values.<component>.image] ["name" string]
*/}}
{{- define "mnemoshare.applicationImage" -}}
{{- $root := .root -}}
{{- $component := .component | default dict -}}
{{- $name := .name | default "application" -}}
{{- $globalRepo := required "image.repository is required" $root.Values.image.repository -}}
{{- if eq $root.Values.formatMigrations.mode "automatic" -}}
  {{- $globalDigest := required "formatMigrations.mode=automatic requires image.digest pinned as sha256:<64 lowercase hex>" $root.Values.image.digest -}}
  {{- if not (regexMatch "^sha256:[a-f0-9]{64}$" $globalDigest) -}}
    {{- fail "formatMigrations.mode=automatic requires image.digest pinned as sha256:<64 lowercase hex>" -}}
  {{- end -}}
  {{- $repo := $component.repository | default $globalRepo -}}
  {{- $digest := $component.digest | default $globalDigest -}}
  {{- $tag := $component.tag | default "" -}}
  {{- if or (ne $repo $globalRepo) (ne $digest $globalDigest) (ne $tag "") -}}
    {{- fail (printf "formatMigrations.mode=automatic requires %s image to resolve exactly to %s@%s; per-process repository, digest, or tag override diverges" $name $globalRepo $globalDigest) -}}
  {{- end -}}
  {{- printf "%s@%s" $globalRepo $globalDigest -}}
{{- else -}}
  {{- $repo := $component.repository | default $globalRepo -}}
  {{- $tag := $component.tag | default $root.Values.image.tag | default $root.Chart.AppVersion -}}
  {{- printf "%s:%s" $repo $tag -}}
{{- end -}}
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
Non-empty only when this release has Helm records in its namespace (Secret or
ConfigMap driver) and none ever reached deployed or superseded: a retried failed
first install (a revision-1 record exists), which has no keys to keep. No record
found (sql driver, foreign storage namespace, no cluster access) stays empty so
callers refuse; a stray failed record without revision 1 cannot re-enable generation.
*/}}
{{- define "mnemoshare.firstInstallRetry" -}}
{{- $found := false -}}
{{- $live := false -}}
{{- $first := false -}}
{{- range $kind := list "Secret" "ConfigMap" -}}
{{- $items := lookup "v1" $kind $.Release.Namespace "" -}}
{{- if $items -}}
{{- range $items.items -}}
{{- $l := .metadata.labels | default dict -}}
{{- if and (eq (get $l "owner") "helm") (eq (get $l "name") $.Release.Name) (or (ne $kind "Secret") (eq (.type | default "") "helm.sh/release.v1")) -}}
{{- $found = true -}}
{{- if eq (get $l "version") "1" -}}{{- $first = true -}}{{- end -}}
{{- if has (get $l "status") (list "deployed" "superseded") -}}
{{- $live = true -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- if and $found $first (not $live) -}}true{{- end -}}
{{- end }}

{{/*
Resolve a chart-generated secret value: explicit value, else the value already
in the release Secret, else generate. lookup is empty without cluster access:
install renders then generate, upgrade renders fail rather than rotate the key
unless the release never deployed (retried failed first install).
Argo CD renders as an install and cannot be detected here. Memoized per render
because generators are not deterministic across includes.
Args: root, name (memo key), explicit, secretKey, generator ("alnum32"|"ecdsa"), impact.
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
{{- else if and $root.Release.IsUpgrade (not (include "mnemoshare.firstInstallRetry" $root)) -}}
{{- if lookup "v1" "Secret" $root.Release.Namespace "" -}}
{{- fail (printf "refusing to generate a new %s on upgrade: the previous value was not found in Secret %s-secrets and %s. Set encryption.key / jwt.ecPrivateKey or existingSecrets.encryption / existingSecrets.jwt." .secretKey (include "mnemoshare.fullname" $root) .impact) -}}
{{- else -}}
{{- fail (printf "cannot resolve %s: this is an upgrade render without cluster access (helm template --is-upgrade, helm upgrade --dry-run=client, helm diff without server dry-run), so the existing Secret %s-secrets cannot be read and a new key would make this render differ from the live one (%s). Render with --dry-run=server, or set encryption.key / jwt.ecPrivateKey or existingSecrets.encryption / existingSecrets.jwt." .secretKey (include "mnemoshare.fullname" $root) .impact) -}}
{{- end -}}
{{- else if eq .generator "ecdsa" -}}
{{- $_ := set $memo .name (genPrivateKey "ecdsa") -}}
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
{{- include "mnemoshare.stableSecretValue" (dict "root" . "name" "encryption" "explicit" .Values.encryption.key "secretKey" "encryption-key" "generator" "alnum32" "impact" "existing files would become unreadable") -}}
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
Integration env for the dedicated worker when it is the only host of the worker
processes (api.embeddedWorkers=false). Emits nothing otherwise, so installs
that keep the workers in the API pod render the worker exactly as before.
*/}}
{{- define "mnemoshare.workerIntegrationEnv" -}}
{{- if not (include "mnemoshare.apiEmbeddedWorkers" .) -}}
{{- include "mnemoshare.integrationEnv" (merge (dict "integrationForWorker" true) .) -}}
{{- end -}}
{{- end -}}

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

PRESIDIO_ENABLED, PRESIDIO_API_KEY and DLP_AI_ENABLED are read only by the
worker processes, and the deployment contract refuses env a container's
executable does not own. They are therefore emitted on whichever pod hosts the
workers: the API pod while api.embeddedWorkers is on, otherwise only the
dedicated worker (which includes this helper through
mnemoshare.workerIntegrationEnv).
*/}}
{{- define "mnemoshare.integrationEnv" -}}
{{- $hostsWorkers := or (include "mnemoshare.apiEmbeddedWorkers" .) .integrationForWorker -}}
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
{{- with .Values.dlp -}}
{{- if .tikaUrl }}
- name: TIKA_URL
  value: {{ .tikaUrl | quote }}
{{- end }}
{{- if .presidioUrl }}
{{- if $hostsWorkers }}
- name: PRESIDIO_ENABLED
  value: "true"
{{- end }}
- name: PRESIDIO_URL
  value: {{ .presidioUrl | quote }}
{{- if and .presidioApiKey $hostsWorkers }}
- name: PRESIDIO_API_KEY
  value: {{ .presidioApiKey | quote }}
{{- end }}
{{- end }}
{{- if $hostsWorkers }}
- name: DLP_AI_ENABLED
  value: {{ .aiEnabled | default false | quote }}
{{- end }}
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
{{- include "mnemoshare.dataPlaneKMSEnv" . }}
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
Mail-monitoring env, owned by cloud-worker. Rendered on every container whose
executable hosts cloud-worker (mnemoshare.mailMonitoringEnvFor) and nowhere
else: the application contract check refuses env a container's executable does
not own. Webhook URLs default to <appUrl>/api/v1/integrations/cloud/webhook/*.
*/}}
{{- define "mnemoshare.mailMonitoringEnv" -}}
{{- if .Values.mailMonitoring.enabled }}
{{- $base := trimSuffix "/" (.Values.appUrl | default "") -}}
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
- name: GOOGLE_INTERNAL_MAIL_INTERVAL_SEC
  value: {{ .Values.mailMonitoring.internalMailIntervalSec | default 60 | quote }}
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
{{- end -}}

{{/* mailMonitoringEnv for one container. Input: dict "root" . "executable" <path> */}}
{{- define "mnemoshare.mailMonitoringEnvFor" -}}
{{- if include "mnemoshare.hostsProcess" (dict "root" .root "executable" .executable "process" "cloud-worker") -}}
{{- include "mnemoshare.mailMonitoringEnv" .root -}}
{{- end -}}
{{- end -}}

{{/*
Metrics listener env for one worker process. Each worker executable owns its
own address name, so a container supervising several processes can expose
each on its own port. Refused when the container does not host the process.
Input: dict "root" . "executable" <path> "process" <id> "name" <ENV> "port" <int>
*/}}
{{- define "mnemoshare.workerMetricsEnv" -}}
{{- if not (include "mnemoshare.hostsProcess" (dict "root" .root "executable" .executable "process" .process)) -}}
{{- fail (printf "metrics for %s cannot be enabled on a container running %q: that executable does not host %s" .process .executable .process) -}}
{{- end }}
- name: {{ .name }}
  value: {{ printf ":%d" (int .port) | quote }}
{{- end -}}

{{/* Prometheus pod-discovery annotations for a metrics listener. Input: dict "port" <int> */}}
{{- define "mnemoshare.metricsScrapeAnnotations" -}}
prometheus.io/scrape: "true"
prometheus.io/port: {{ .port | quote }}
prometheus.io/path: "/metrics"
{{- end -}}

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

{{/*
License credential and deployment-ID inputs. Every runtime process that
evaluates the license entitlement must receive identical values: the
entitlement grant is bound to the credential digest and the deployment ID, so
a process missing either rejects the grant the others committed.
*/}}
{{- define "mnemoshare.licenseEnv" -}}
# License
- name: LICENSE_KEY
  valueFrom:
    secretKeyRef:
      name: {{ if .Values.existingSecrets.license }}{{ .Values.existingSecrets.license }}{{ else }}{{ include "mnemoshare.fullname" . }}-secrets{{ end }}
      key: license-key
{{- if .Values.license.deploymentId }}
# Explicit deployment ID override (optional - infrastructure-based ID is recommended)
- name: DEPLOYMENT_ID
  value: {{ .Values.license.deploymentId | quote }}
{{- end }}
# Infrastructure-based deployment ID generation
# Combines namespace name + cluster UID for deterministic, portable deployment IDs
# - Same namespace + cluster = same deployment ID (allows pod scaling)
# - Different namespace or cluster = different deployment ID
# - Copying database doesn't copy deployment ID
- name: NAMESPACE_UID
  valueFrom:
    fieldRef:
      fieldPath: metadata.namespace
{{- $kubeSystemNs := (lookup "v1" "Namespace" "" "kube-system") }}
{{- if $kubeSystemNs }}
- name: KUBE_SYSTEM_UID
  value: {{ $kubeSystemNs.metadata.uid | quote }}
{{- end }}
{{- end -}}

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

{{- /* Data-plane KMS env, shared by every process that reads or writes
       envelope-encrypted content (API, workers, inbound gateway). */}}
{{- define "mnemoshare.dataPlaneKMSEnv" -}}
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
{{- end }}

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

{{/*
TRUSTED_PROXY_CIDRS for the processes that read X-Forwarded-For (api, mcp-admin).
Required whenever an Ingress fronts the api or mcp pods: empty trusts no proxy,
so every client would be recorded as the ingress address and sessions, rate
limits and network policies would all key on it. An entry with the same name in
extraEnv wins; it is not rendered twice.
*/}}
{{- define "mnemoshare.trustedProxyEnv" -}}
{{- $cidrs := .root.Values.network.trustedProxyCIDRs -}}
{{- if kindIs "slice" $cidrs }}{{ $cidrs = join "," $cidrs }}{{ end -}}
{{- $overridden := false -}}
{{- range .extraEnv }}{{ if eq .name "TRUSTED_PROXY_CIDRS" }}{{ $overridden = true }}{{ end }}{{ end -}}
{{- $fronted := or .root.Values.ingress.enabled (and .root.Values.mcp.enabled .root.Values.mcp.ingress.enabled) -}}
{{- if and $fronted (not $cidrs) (not $overridden) -}}
{{- fail "network.trustedProxyCIDRs is required when an Ingress is enabled: set it to the range your ingress controller or load balancer connects from (for example the cluster pod CIDR), or \"none\" when clients reach the api Service directly. Never a catch-all (0.0.0.0/0, ::/0, all of RFC1918). An extraEnv entry on the api does not satisfy the mcp pod; set network.trustedProxyCIDRs." -}}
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
