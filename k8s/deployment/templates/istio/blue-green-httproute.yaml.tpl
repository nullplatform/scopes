apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: {{ .names.scope_ingress }}
  namespace: {{ .k8s_namespace }}
  labels:
    nullplatform: "true"
    account: {{ .account.slug }}
    account_id: "{{ .account.id }}"
    namespace: {{ .namespace.slug }}
    namespace_id: "{{ .namespace.id }}"
    application: {{ .application.slug }}
    application_id: "{{ .application.id }}"
    scope: {{ .scope.slug }}
    scope_id: "{{ .scope.id }}"
{{- $global := index .k8s_modifiers "global" }}
{{- if $global }}
  {{- $labels := index $global "labels" }}
  {{- if $labels }}
{{ data.ToYAML $labels | indent 4 }}
  {{- end }}
{{- end }}
{{- $ingress := index .k8s_modifiers "ingress" }}
{{- if $ingress }}
  {{- $labels := index $ingress "labels" }}
  {{- if $labels }}
{{ data.ToYAML $labels | indent 4 }}
  {{- end }}
{{- end }}
  annotations:
{{- $global := index .k8s_modifiers "global" }}
{{- if $global }}
  {{- $annotations := index $global "annotations" }}
  {{- if $annotations }}
{{ data.ToYAML $annotations | indent 4 }}
  {{- end }}
{{- end }}
{{- $ingress := index .k8s_modifiers "ingress" }}
{{- if $ingress }}
  {{- $annotations := index $ingress "annotations" }}
  {{- if $annotations }}
{{ data.ToYAML $annotations | indent 4 }}
  {{- end }}
{{- end }}
spec:
  hostnames:
    - {{ .scope.domain }}
{{- range .scope.domains }}
    - {{ .name }}
{{- end }}
  parentRefs:
{{- $gateways := coll.Slice (coll.Dict "name" .gateway_name "namespace" "gateways") }}
{{- if has . "gateways" }}
  {{- $gateways = .gateways }}
{{- end }}
{{- range $gateways }}
    - group: gateway.networking.k8s.io
      kind: Gateway
      name: {{ .name }}
      namespace: {{ .namespace }}
  {{- if has . "section_name" }}
      sectionName: {{ .section_name }}
  {{- end }}
{{- end }}
  rules:
    - backendRefs:
        # Blue deployment (old version)
        - group: ""
          kind: Service
          name: {{ .names.blue_service }}
          port: {{ .main_http_port }}
          weight: {{ sub 100 .deployment.strategy_data.desired_switched_traffic }}
        # Green deployment (new version)
        - group: ""
          kind: Service
          name: {{ .names.deployment }}
          port: {{ .main_http_port }}
          weight: {{ .deployment.strategy_data.desired_switched_traffic }}
      # Only the in-cluster routes may mark a request as internal
      filters:
        - type: RequestHeaderModifier
          requestHeaderModifier:
            remove:
              - x-nullplatform-source
      matches:
        - path:
            type: PathPrefix
            value: /