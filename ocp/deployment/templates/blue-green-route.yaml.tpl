apiVersion: route.openshift.io/v1
kind: Route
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
    deployment-strategy: "blue-green"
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
    route.openshift.io/deployment-strategy: "blue-green"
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
  host: {{ .scope.domain }}
  to:
    kind: Service
    name: {{ .names.blue_service }}
    weight: {{ sub 100 .deployment.strategy_data.desired_switched_traffic }}
  port:
    targetPort: {{ .main_traffic_manager_port }}
  alternateBackends:
    - kind: Service
      name: {{ .names.deployment }}
      weight: {{ .deployment.strategy_data.desired_switched_traffic }}
  tls:
    termination: edge
    insecureEdgeTerminationPolicy: Redirect
