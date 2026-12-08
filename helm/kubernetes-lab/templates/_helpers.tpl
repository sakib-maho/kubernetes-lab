{{- define "kl.name" -}}{{ default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}{{- end }}
{{- define "kl.fullname" -}}
{{- if .Values.fullnameOverride }}{{ .Values.fullnameOverride | trunc 63 | trimSuffix "-" }}
{{- else }}{{ $n := default .Chart.Name .Values.nameOverride }}
{{- if contains $n .Release.Name }}{{ .Release.Name | trunc 63 | trimSuffix "-" }}{{ else }}{{ printf "%s-%s" .Release.Name $n | trunc 63 | trimSuffix "-" }}{{ end }}
{{- end }}
{{- end }}
{{- define "kl.labels" -}}
app.kubernetes.io/part-of: kubernetes-lab
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" }}
{{- end }}
{{/* selector labels for a component: kl.selector (dict "ctx" . "component" "api") */}}
{{- define "kl.selector" -}}
app.kubernetes.io/name: {{ .component }}
app.kubernetes.io/instance: {{ .ctx.Release.Name }}
{{- end }}
{{- define "kl.secret" -}}{{ required "existingSecret is required: create a Secret with POSTGRES_DB, POSTGRES_USER, POSTGRES_PASSWORD, DATABASE_URL and pass --set existingSecret=<name>" .Values.existingSecret }}{{- end }}
{{- define "kl.imageTag" -}}{{ default .Chart.AppVersion .Values.image.tag }}{{- end }}
