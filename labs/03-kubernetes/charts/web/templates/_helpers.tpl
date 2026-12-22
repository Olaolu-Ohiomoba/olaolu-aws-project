{{/* Labels on every object. The NetworkPolicies (P4-3) select pods by app.kubernetes.io/name. */}}
{{- define "web.labels" -}}
app.kubernetes.io/name: {{ .Chart.Name }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version }}
{{- end }}

{{- define "web.selectorLabels" -}}
app.kubernetes.io/name: {{ .Chart.Name }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{/* Image reference: repository@digest only. Fails rendering when no digest is given. */}}
{{- define "web.image" -}}
{{- $digest := required "image.digest is required: deploy by digest (sha256:...), never by tag (ADR-005)" .Values.image.digest -}}
{{- printf "%s@%s" .Values.image.repository $digest -}}
{{- end }}
