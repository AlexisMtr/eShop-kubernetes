{{/*
Nom de ressource. Volontairement égal au nom du chart (sans préfixe de release) :
les services eShop s'appellent par découverte de service (ex. http://catalog-api),
donc le nom du Service Kubernetes doit correspondre exactement.
*/}}
{{- define "mobile-bff.fullname" -}}
{{- default .Chart.Name .Values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "mobile-bff.labels" -}}
helm.sh/chart: {{ .Chart.Name }}-{{ .Chart.Version }}
app.kubernetes.io/name: {{ include "mobile-bff.fullname" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/part-of: eshop
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end -}}

{{- define "mobile-bff.selectorLabels" -}}
app.kubernetes.io/name: {{ include "mobile-bff.fullname" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}
