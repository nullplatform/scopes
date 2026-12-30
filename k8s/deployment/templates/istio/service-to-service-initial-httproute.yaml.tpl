{{- if and (has . "service_to_service") .service_to_service.enabled }}{{ $s2s := .service_to_service }}
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: {{ $.names.stable_service }}-http-{{ .main_http_port }}
  namespace: {{ $.k8s_namespace }}
{{- template "stable-metadata" (coll.Dict "root" $ "modifier" "ingress") }}
spec:
  hostnames:
{{- range $s2s.hostnames }}
    - {{ . }}
{{- end }}
  parentRefs:
    - group: gateway.networking.k8s.io
      kind: Gateway
      name: {{ $s2s.gateway_name }}
      namespace: {{ $s2s.gateway_namespace }}
      sectionName: {{ $s2s.listener_prefix }}{{ .main_http_port }}
  rules:
    - backendRefs:
        - group: ""
          kind: Service
          name: {{ .names.deployment }}
          port: {{ .main_http_port }}
          weight: 1
      filters:
        - type: RequestHeaderModifier
          requestHeaderModifier:
            set:
              - name: x-nullplatform-source
                value: internal
      matches:
        - path:
            type: PathPrefix
            value: /
{{- range (index .scope.capabilities "additional_ports") }}
{{- if and (or (eq .type "HTTP") (eq .type "GRPC")) (ne .port $.main_http_port) }}
---
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: {{ $.names.stable_service }}-{{ strings.ToLower .type }}-{{ .port }}
  namespace: {{ $.k8s_namespace }}
{{- template "stable-metadata" (coll.Dict "root" $ "modifier" "ingress") }}
spec:
  hostnames:
{{- range $s2s.hostnames }}
    - {{ . }}
{{- end }}
  parentRefs:
    - group: gateway.networking.k8s.io
      kind: Gateway
      name: {{ $s2s.gateway_name }}
      namespace: {{ $s2s.gateway_namespace }}
      sectionName: {{ $s2s.listener_prefix }}{{ .port }}
  rules:
    - backendRefs:
        - group: ""
          kind: Service
          name: {{ .service_name }}
          port: {{ .port }}
          weight: 1
      filters:
        - type: RequestHeaderModifier
          requestHeaderModifier:
            set:
              - name: x-nullplatform-source
                value: internal
      matches:
        - path:
            type: PathPrefix
            value: /
{{- end }}
{{- end }}
{{- end }}
