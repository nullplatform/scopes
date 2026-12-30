{{- if and (has . "service_to_service") .service_to_service.enabled }}{{ $s2s := .service_to_service }}
apiVersion: v1
kind: Service
metadata:
  name: {{ .names.stable_service }}
  namespace: {{ .k8s_namespace }}
{{- template "stable-metadata" (coll.Dict "root" . "modifier" "service") }}
spec:
  type: ExternalName
  externalName: {{ $s2s.gateway_host }}
  ports:
    - name: http-{{ .main_http_port }}
      protocol: TCP
      port: {{ .main_http_port }}
{{- range (index .scope.capabilities "additional_ports") }}
{{- if and (or (eq .type "HTTP") (eq .type "GRPC")) (ne .port $.main_http_port) }}
    - name: {{ strings.ToLower .type }}-{{ .port }}
      protocol: TCP
      port: {{ .port }}
{{- end }}
{{- end }}
{{- end }}
