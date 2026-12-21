apiVersion: v1
kind: ServiceAccount
metadata:
  name: {{ .service_account_name }}
  namespace: {{ .k8s_namespace }}
{{- if eq .iam_mode "irsa" }}
  annotations:
    eks.amazonaws.com/role-arn: {{ .role_arn }}
{{- else if and (eq .iam_mode "azure") .azure_client_id }}
  annotations:
    azure.workload.identity/client-id: "{{ .azure_client_id }}"
{{- end }}
  labels:
    nullplatform: "true"
    account: {{ .account.slug }}
    account_id: "{{ .account.id }}"
    application: {{ .application.slug }}
    application_id: "{{ .application.id }}"
    namespace: {{ .namespace.slug }}
    namespace_id: "{{ .namespace.id }}"
{{- if and (or (eq .iam_mode "gke") (eq .iam_mode "azure")) (eq (index . "iam_identity" | default "application") "scope") }}
    scope: {{ .scope.slug }}
    scope_id: "{{ .scope.id }}"
{{- if .gke_environment }}
    environment: "{{ .gke_environment }}"
{{- end }}
{{- else if or (eq .iam_mode "gke") (eq .iam_mode "azure") }}
    environment: "{{ .gke_environment }}"
{{- else }}
    scope: {{ .scope.slug }}
    scope_id: "{{ .scope.id }}"
{{- end }}
{{- $global := index .k8s_modifiers "global" }}
{{- if $global }}
  {{- $labels := index $global "labels" }}
  {{- if $labels }}
{{ data.ToYAML $labels | indent 4 }}
  {{- end }}
{{- end }}
{{- $service_account := index .k8s_modifiers "service_account" }}
{{- if $service_account }}
  {{- $labels := index $service_account "labels" }}
  {{- if $labels }}
{{ data.ToYAML $labels | indent 4 }}
  {{- end }}
{{- end }}
automountServiceAccountToken: true