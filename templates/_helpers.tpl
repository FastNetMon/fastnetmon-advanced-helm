{{- define "fastnetmon.image" -}}
{{- printf "%s:%s" .Values.global.image.repository .Chart.AppVersion -}}
{{- end -}}