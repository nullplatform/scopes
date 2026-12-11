apiVersion: v1
kind: ServiceAccount
metadata:
  name: {{ .service_account_name }}
  namespace: {{ .k8s_namespace }}
{{- if eq .iam_mode "irsa" }}
  annotations:
    eks.amazonaws.com/role-arn: {{ .role_arn }}
{{- end }}
  labels:
    nullplatform: "true"
    account: {{ .account.slug }}
    account_id: "{{ .account.id }}"
    application: {{ .application.slug }}
    application_id: "{{ .application.id }}"
    namespace: {{ .namespace.slug }}
    namespace_id: "{{ .namespace.id }}"
{{- if eq .iam_mode "gke" }}
    environment: "{{ .gke_environment }}"
{{- else }}
    scope: {{ .scope.slug }}
    scope_id: "{{ .scope.id }}"
{{- end }}
{{- /* gke tells its service account apart by application_id and environment: modifiers do not override them. */}}
{{- $global := index .k8s_modifiers "global" }}
{{- if $global }}
  {{- $labels := index $global "labels" }}
  {{- if and $labels (eq .iam_mode "gke") }}{{ $labels = coll.Omit "application_id" "environment" $labels }}{{ end }}
  {{- if $labels }}
{{ data.ToYAML $labels | indent 4 }}
  {{- end }}
{{- end }}
{{- $service_account := index .k8s_modifiers "service_account" }}
{{- if $service_account }}
  {{- $labels := index $service_account "labels" }}
  {{- if and $labels (eq .iam_mode "gke") }}{{ $labels = coll.Omit "application_id" "environment" $labels }}{{ end }}
  {{- if $labels }}
{{ data.ToYAML $labels | indent 4 }}
  {{- end }}
{{- end }}
automountServiceAccountToken: true