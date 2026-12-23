{{- define "music-platform.labels" -}}
app.kubernetes.io/managed-by: {{ .Release.Service }}
app.kubernetes.io/part-of: music-platform
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
{{- end -}}
