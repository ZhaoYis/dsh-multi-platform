{{- define "tenant-harness.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "tenant-harness.fullname" -}}
{{- $tenant := required "tenant.id is required" .Values.tenant.id -}}
{{- if not (regexMatch "^[a-z0-9]([-a-z0-9]*[a-z0-9])?$" $tenant) -}}
{{- fail "tenant.id must be a valid lowercase DNS label" -}}
{{- end -}}
{{- printf "%s-%s" $tenant (include "tenant-harness.name" .) | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "tenant-harness.labels" -}}
app.kubernetes.io/name: {{ include "tenant-harness.name" . }}
app.kubernetes.io/instance: {{ include "tenant-harness.fullname" . }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
platform.example.com/tenant: {{ .Values.tenant.id | quote }}
{{- end -}}
