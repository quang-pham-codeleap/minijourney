{{- define "app.labels" -}}
app.kubernetes.io/part-of: minijourney
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ .Chart.Name }}-{{ .Chart.Version }}
{{- end }}

{{- define "app.selector" -}}
app.kubernetes.io/instance: {{ .root.Release.Name }}
app.kubernetes.io/name: {{ .component }}
{{- end }}

{{- define "app.image" -}}
{{- $registry := required "image.registry is required" .root.Values.image.registry -}}
{{- $tag := required (printf "%s.image.tag is required" .component) .image.tag -}}
{{ printf "%s/%s:%s" $registry .image.repository $tag }}
{{- end }}
