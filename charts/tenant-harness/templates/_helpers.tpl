{{- define "tenant-harness.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "tenant-harness.fullname" -}}
{{- printf "%s-%s" .Values.tenant.id (include "tenant-harness.name" .) | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "tenant-harness.labels" -}}
app.kubernetes.io/name: {{ include "tenant-harness.name" . }}
app.kubernetes.io/instance: {{ include "tenant-harness.fullname" . }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
platform.example.com/tenant: {{ .Values.tenant.id | quote }}
{{- end -}}
