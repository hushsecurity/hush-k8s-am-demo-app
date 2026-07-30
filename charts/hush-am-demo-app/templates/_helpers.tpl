{{- define "hush-am-demo-app.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "hush-am-demo-app.fullname" -}}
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

{{- define "hush-am-demo-app.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- /* Distinct from the 0.1.0 name so an upgrade can reap the old objects. */ -}}
{{- define "hush-am-demo-app.postgresName" -}}
{{- printf "%s-postgres-db" (include "hush-am-demo-app.fullname" .) -}}
{{- end -}}

{{- define "hush-am-demo-app.postgresHost" -}}
{{- printf "%s.%s.svc.cluster.local" (include "hush-am-demo-app.postgresName" .) .Release.Namespace -}}
{{- end -}}

{{- define "hush-am-demo-app.serviceAccountName" -}}
{{- if .Values.serviceAccount.create -}}
{{- default (printf "%s-sa" (include "hush-am-demo-app.fullname" .)) .Values.serviceAccount.name -}}
{{- else -}}
{{- default "default" .Values.serviceAccount.name -}}
{{- end -}}
{{- end -}}
