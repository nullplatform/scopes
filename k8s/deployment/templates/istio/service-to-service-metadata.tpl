
  labels:
    nullplatform: "true"
    account: {{ .root.account.slug }}
    account_id: "{{ .root.account.id }}"
    namespace: {{ .root.namespace.slug }}
    namespace_id: "{{ .root.namespace.id }}"
    application: {{ .root.application.slug }}
    application_id: "{{ .root.application.id }}"
    scope: {{ .root.scope.slug }}
    scope_id: "{{ .root.scope.id }}"
    nullplatform.io/stable-service: "true"
{{- if index .root.scope.capabilities "service_to_service_name" }}
    nullplatform.io/stable-service-custom: "true"
{{- end }}
{{- $global := index .root.k8s_modifiers "global" }}
{{- if $global }}
  {{- $labels := index $global "labels" }}
  {{- if $labels }}
{{ data.ToYAML $labels | indent 4 }}
  {{- end }}
{{- end }}
{{- $modifier := index .root.k8s_modifiers .modifier }}
{{- if $modifier }}
  {{- $labels := index $modifier "labels" }}
  {{- if $labels }}
{{ data.ToYAML $labels | indent 4 }}
  {{- end }}
{{- end }}
  annotations:
{{- if $global }}
  {{- $annotations := index $global "annotations" }}
  {{- if $annotations }}
{{ data.ToYAML $annotations | indent 4 }}
  {{- end }}
{{- end }}
{{- if $modifier }}
  {{- $annotations := index $modifier "annotations" }}
  {{- if $annotations }}
{{ data.ToYAML $annotations | indent 4 }}
  {{- end }}
{{- end }}
