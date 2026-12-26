{{/* Chart name and fullname */}}
{{- define "microshop.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "microshop.fullname" -}}
{{- if .Values.fullnameOverride -}}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- $name := default .Chart.Name .Values.nameOverride -}}
{{- if contains $name .Release.Name -}}
{{- .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{- define "microshop.labels" -}}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" }}
app.kubernetes.io/part-of: {{ include "microshop.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end -}}

{{- define "microshop.selectorLabels" -}}
app: {{ . }}
{{- end -}}

{{- define "microshop.configName" -}}
{{ include "microshop.fullname" . }}-config
{{- end -}}

{{/* Image reference: registry from values, tag from the component or the default */}}
{{- define "microshop.image" -}}
{{- $tag := default .root.Values.image.tag .tag -}}
{{- printf "%s/%s:%s" .root.Values.image.registry .repo $tag -}}
{{- end -}}

{{/* Container securityContext shared by every application container */}}
{{- define "microshop.containerSecurityContext" -}}
runAsNonRoot: true
runAsUser: 1000
runAsGroup: 1000
allowPrivilegeEscalation: false
capabilities:
  drop: ["ALL"]
seccompProfile:
  type: RuntimeDefault
{{- end -}}

{{/* Vault Agent Injector annotations. Args: root, role, withDb */}}
{{- define "microshop.vaultAnnotations" -}}
{{- $ob := "{{" -}}
{{- $cb := "}}" -}}
{{- $v := .root.Values.vault -}}
vault.hashicorp.com/agent-inject: "true"
vault.hashicorp.com/role: {{ .role | quote }}
{{- if .withDb }}
vault.hashicorp.com/agent-inject-secret-db: {{ $v.postgresPath | quote }}
vault.hashicorp.com/agent-inject-template-db: |
  {{ $ob }}- with secret "{{ $v.postgresPath }}" -{{ $cb }}
  export POSTGRES_USER="{{ $ob }} .Data.data.POSTGRES_USER {{ $cb }}"
  export POSTGRES_PASSWORD="{{ $ob }} .Data.data.POSTGRES_PASSWORD {{ $cb }}"
  {{ $ob }}- end {{ $cb }}
{{- end }}
vault.hashicorp.com/agent-inject-secret-shared: {{ $v.sharedPath | quote }}
vault.hashicorp.com/agent-inject-template-shared: |
  {{ $ob }}- with secret "{{ $v.sharedPath }}" -{{ $cb }}
  export JWT_SECRET="{{ $ob }} .Data.data.JWT_SECRET {{ $cb }}"
  export INTERNAL_TOKEN="{{ $ob }} .Data.data.INTERNAL_TOKEN {{ $cb }}"
  {{ $ob }}- end {{ $cb }}
{{- end -}}
