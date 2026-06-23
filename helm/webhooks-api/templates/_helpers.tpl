{{/*
Nom de ressource. Volontairement égal au nom du chart (sans préfixe de release) :
les services eShop s'appellent par découverte de service (ex. http://catalog-api),
donc le nom du Service Kubernetes doit correspondre exactement.
*/}}
{{- define "webhooks-api.fullname" -}}
{{- default .Chart.Name .Values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "webhooks-api.labels" -}}
helm.sh/chart: {{ .Chart.Name }}-{{ .Chart.Version }}
app.kubernetes.io/name: {{ include "webhooks-api.fullname" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/part-of: eshop
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end -}}

{{- define "webhooks-api.selectorLabels" -}}
app.kubernetes.io/name: {{ include "webhooks-api.fullname" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}
