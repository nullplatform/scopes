{{- $istio := and (has . "traffic_proxy") (eq .traffic_proxy "istio") -}}
{{- define "probe.http" }}
            httpGet:
              path: {{ .healthCheck.path }}
              port: {{ .port }}
              scheme: HTTP
{{- end }}
{{- define "probe.tcp" }}
            exec:
              command:
                - /bin/sh
                - '-c'
                - (nc -z 127.0.0.1 {{ .app_port }} || nc -z ::1 {{ .app_port }}) && (nc -z 127.0.0.1 {{ .traffic_port }} || nc -z ::1 {{ .traffic_port }})
{{- end }}
{{- define "probe.app_tcp" }}
            tcpSocket:
              port: {{ .port }}
{{- end }}
{{- define "probe.base" }}
            timeoutSeconds: {{ .healthCheck.timeout_seconds }}
            periodSeconds: {{ .healthCheck.period_seconds }}
            initialDelaySeconds: {{ .healthCheck.initial_delay_seconds }}
            successThreshold: 1
{{- end }}
{{- $healthCheckEnabled := or (not (has .scope.capabilities.health_check "enabled")) .scope.capabilities.health_check.enabled }}

apiVersion: apps/v1
kind: Deployment
metadata:
  name: {{ .names.deployment }}
  namespace: {{ .k8s_namespace }}
  labels:
    name: {{ .names.deployment }}
    app.kubernetes.io/part-of: {{ .namespace.slug }}
    account: {{ .account.slug }}
    account_id: "{{ .account.id }}"
    namespace: {{ .namespace.slug }}
    namespace_id: "{{ .namespace.id }}"
    application: {{ .application.slug }}
    application_id: "{{ .application.id }}"
    scope: {{ .scope.slug }}
    scope_id: "{{ .scope.id }}"
    deployment_id: "{{ .deployment.id }}"
spec:
  replicas: {{ .replicas }}
  selector:
    matchLabels:
      name: {{ .names.deployment }}
  template:
    metadata:
      labels:
        name: {{ .names.deployment }}
        app.kubernetes.io/part-of: {{ .component }}
        nullplatform: "true"
        account: "{{ .account.slug }}"
        account_id: "{{ .account.id }}"
        namespace: "{{ .namespace.slug }}"
        namespace_id: "{{ .namespace.id }}"
        application: "{{ .application.slug }}"
        application_id: "{{ .application.id }}"
        scope: "{{ .scope.slug }}"
        scope_id: "{{ .scope.id }}"
        deployment_id: "{{ .deployment.id }}"
        {{- if $istio }}
        traffic_proxy: "istio"
        {{- end }}
        {{- if and (has . "iam_mode") (eq .iam_mode "azure") }}
        azure.workload.identity/use: "true"
        {{- end }}
    {{- $global := index .k8s_modifiers "global" }}
    {{- if $global }}
      {{- $labels := index $global "labels" }}
      {{- if $labels }}
{{ data.ToYAML $labels | indent 8 }}
      {{- end }}
    {{- end }}
    {{- $deployment := index .k8s_modifiers "deployment" }}
    {{- if $deployment }}
      {{- $labels := index $deployment "labels" }}
      {{- if $labels }}
{{ data.ToYAML $labels | indent 8 }}
      {{- end }}
    {{- end }}
      annotations:
    {{- $global := index .k8s_modifiers "global" }}
    {{- if $global }}
      {{- $annotations := index $global "annotations" }}
      {{- if $annotations }}
{{ data.ToYAML $annotations | indent 8 }}
      {{- end }}
    {{- end }}
    {{- $deployment := index .k8s_modifiers "deployment" }}
    {{- if $deployment }}
      {{- $annotations := index $deployment "annotations" }}
      {{- if $annotations }}
{{ data.ToYAML $annotations | indent 8 }}
      {{- end }}
    {{- end }}
    spec:
      {{- if .pull_secrets.ENABLED }}
      imagePullSecrets:
        {{- range $secret := .pull_secrets.SECRETS }}
            - name: {{ $secret }}
        {{- end }}
      {{- end }}
      {{- if .service_account_name }}
      serviceAccountName: {{ .service_account_name }}
      {{- end }}
      {{- $deployment := index .k8s_modifiers "deployment" }}
        {{- if $deployment }}
        {{- $tolerations := index $deployment "tolerations" }}
        {{- if $tolerations }}
      tolerations:
{{ data.ToYAML $tolerations | indent 8 }}
      {{- end }}
      {{- $nodeSelector := index $deployment "nodeselector" }}
      {{- if $nodeSelector }}
      nodeSelector:
{{ data.ToYAML $nodeSelector | indent 8 }}
      {{- end }}
      {{- end }}
      containers:
        {{- if not $istio }}
        - name: http
          securityContext:
            runAsUser: 0
          image: {{ .traffic_image }}
          {{- if .traffic_manager_config_map }}
          volumeMounts:
              - name: nginx-config
                mountPath: /etc/nginx/nginx.conf
                subPath: nginx.conf
              - name: nginx-config
                mountPath: /etc/nginx/conf.d/default.conf
                subPath: default.conf
          {{- end }}
          ports:
            - containerPort: {{ .main_traffic_manager_port }}
              protocol: TCP
          env:
            - name: LISTENER_PORT
              value: '{{ .main_traffic_manager_port }}'
            - name: UPSTREAM_PORT
              value: '{{ .main_http_port }}'
            - name: HEALTH_CHECK_TYPE
              value: http
            - name: GRACE_PERIOD
              value: '15'
            - name: LISTENER_PROTOCOL
              value: http
            - name: HEALTH_CHECK_PATH
              value: {{ .scope.capabilities.health_check.path }}
          resources:
            limits:
              cpu: {{ .container_cpu_in_millicores }}m
              memory: {{ .container_memory_in_memory }}Mi
            requests:
              cpu: 31m
          {{- if $healthCheckEnabled }}
          livenessProbe:
            {{- if and (has .scope.capabilities.health_check "type") (eq .scope.capabilities.health_check.type "TCP") }}
            {{- template "probe.tcp" dict "healthCheck" .scope.capabilities.health_check "traffic_port" .main_traffic_manager_port "app_port" .main_http_port }}
            {{- else }}
            {{- template "probe.http" dict "healthCheck" .scope.capabilities.health_check "port" .main_traffic_manager_port }}
            {{- end }}
            {{- template "probe.base" dict "healthCheck" .scope.capabilities.health_check }}
            failureThreshold: 9
          readinessProbe:
            {{- if and (has .scope.capabilities.health_check "type") (eq .scope.capabilities.health_check.type "TCP") }}
            {{- template "probe.tcp" dict "healthCheck" .scope.capabilities.health_check "traffic_port" .main_traffic_manager_port "app_port" .main_http_port }}
            {{- else }}
            {{- template "probe.http" dict "healthCheck" .scope.capabilities.health_check "port" .main_traffic_manager_port }}
            {{- end }}
            {{- template "probe.base" dict "healthCheck" .scope.capabilities.health_check }}
            failureThreshold: 3
          startupProbe:
            {{- if and (has .scope.capabilities.health_check "type") (eq .scope.capabilities.health_check.type "TCP") }}
            {{- template "probe.tcp" dict "healthCheck" .scope.capabilities.health_check "traffic_port" .main_traffic_manager_port "app_port" .main_http_port }}
            {{- else }}
            {{- template "probe.http" dict "healthCheck" .scope.capabilities.health_check "port" .main_traffic_manager_port }}
            {{- end }}
            {{- template "probe.base" dict "healthCheck" .scope.capabilities.health_check }}
            failureThreshold: 90
          {{- end }}
          terminationMessagePath: /dev/termination-log
          terminationMessagePolicy: File
          imagePullPolicy: Always

        {{ if .scope.capabilities.additional_ports }}
        {{ range .scope.capabilities.additional_ports }}
        {{ if eq .type "GRPC" }}
        - name: grpc-{{ .port }}
          securityContext:
            runAsUser: 0
          image: {{ $.traffic_image }}
          ports:
            - containerPort: {{ .traffic_manager_port }}
              protocol: TCP
          env:
            - name: UPSTREAM_PORT
              value: '{{ .port }}'
            - name: HEALTH_CHECK_TYPE
              value: grpc
            - name: GRACE_PERIOD
              value: '15'
            - name: LISTENER_PROTOCOL
              value: grpc
            - name: LISTENER_PORT
              value: '{{ .traffic_manager_port }}'
          resources:
            limits:
              cpu: {{ $.container_cpu_in_millicores }}m
              memory: {{ $.container_memory_in_memory }}Mi
            requests:
              cpu: 31m
          {{- if $healthCheckEnabled }}
          livenessProbe:
            grpc:
              port: {{ .traffic_manager_port }}
            timeoutSeconds: 5
            periodSeconds: 10
            initialDelaySeconds: {{ $.scope.capabilities.health_check.initial_delay_seconds }}
            successThreshold: 1
            failureThreshold: 9
          readinessProbe:
            grpc:
              port: {{ .traffic_manager_port }}
            timeoutSeconds: 5
            periodSeconds: 10
            initialDelaySeconds: {{ $.scope.capabilities.health_check.initial_delay_seconds }}
            successThreshold: 1
            failureThreshold: 3
          startupProbe:
            grpc:
              port: {{ .traffic_manager_port }}
            timeoutSeconds: 5
            periodSeconds: 10
            initialDelaySeconds: {{ $.scope.capabilities.health_check.initial_delay_seconds }}
            successThreshold: 1
            failureThreshold: 90
          {{- end }}
          terminationMessagePath: /dev/termination-log
          terminationMessagePolicy: File
          imagePullPolicy: Always
        {{ else if eq .type "HTTP" }}
        - name: http-{{ .port }}
          securityContext:
            runAsUser: 0
          image: {{ $.traffic_image }}
          ports:
            - containerPort: {{ .traffic_manager_port }}
              protocol: TCP
          env:
            - name: UPSTREAM_PORT
              value: '{{ .port }}'
            - name: HEALTH_CHECK_TYPE
              value: http
            - name: GRACE_PERIOD
              value: '15'
            - name: LISTENER_PROTOCOL
              value: http
            - name: LISTENER_PORT
              value: '{{ .traffic_manager_port }}'
            - name: HEALTH_CHECK_PATH
              value: {{ $.scope.capabilities.health_check.path }}
          resources:
            limits:
              cpu: {{ $.container_cpu_in_millicores }}m
              memory: {{ $.container_memory_in_memory }}Mi
            requests:
              cpu: 31m
          {{- if $healthCheckEnabled }}
          livenessProbe:
            httpGet:
              path: {{ $.scope.capabilities.health_check.path }}
              port: {{ .traffic_manager_port }}
            timeoutSeconds: 5
            periodSeconds: 10
            initialDelaySeconds: {{ $.scope.capabilities.health_check.initial_delay_seconds }}
            successThreshold: 1
            failureThreshold: 9
          readinessProbe:
            httpGet:
              path: {{ $.scope.capabilities.health_check.path }}
              port: {{ .traffic_manager_port }}
            timeoutSeconds: 5
            periodSeconds: 10
            initialDelaySeconds: {{ $.scope.capabilities.health_check.initial_delay_seconds }}
            successThreshold: 1
            failureThreshold: 3
          startupProbe:
            httpGet:
              path: {{ $.scope.capabilities.health_check.path }}
              port: {{ .traffic_manager_port }}
            timeoutSeconds: 5
            periodSeconds: 10
            initialDelaySeconds: {{ $.scope.capabilities.health_check.initial_delay_seconds }}
            successThreshold: 1
            failureThreshold: 90
          {{- end }}
          terminationMessagePath: /dev/termination-log
          terminationMessagePolicy: File
          imagePullPolicy: Always
        {{ end }}
        {{ end }}
        {{ end }}
        {{- end }}
        - name: application
          envFrom:
            - secretRef:
                name: {{ .names.secret }}
    {{- if .parameters.results }}
          env:
      {{- range .parameters.results }}
        {{- if and (eq .type "file") (gt (len .values) 0) }}
          {{- $key := .name | strings.ToLower | regexp.Replace "[^a-z0-9]+" "-" | strings.Trim "-" }}
            - name: {{ printf "app-data-%s" $key }}
              value: {{ .destination_path | quote }}
        {{- end }}
      {{- end }}
    {{- end }}
          image: >-
            {{ .asset.url }}
          securityContext:
            runAsUser: 0
          ports:
            - containerPort: {{ .main_http_port }}
              protocol: TCP
            {{ if .scope.capabilities.additional_ports }}
            {{ range .scope.capabilities.additional_ports }}
            - containerPort: {{ .port }}
              protocol: TCP
            {{ end }}
            {{ end }}
          resources:
            limits:
              cpu: {{ .scope.capabilities.cpu_millicores_limit }}m
              memory: {{ .scope.capabilities.ram_memory_limit }}Mi
            requests:
              cpu: {{ .scope.capabilities.cpu_millicores }}m
              memory: {{ .scope.capabilities.ram_memory }}Mi
          {{- if $healthCheckEnabled }}
          livenessProbe:
            {{- if and (has .scope.capabilities.health_check "type") (eq .scope.capabilities.health_check.type "TCP") }}
            {{- template "probe.app_tcp" dict "port" .main_http_port }}
            {{- else }}
            {{- template "probe.http" dict "healthCheck" .scope.capabilities.health_check "port" .main_http_port }}
            {{- end }}
            {{- template "probe.base" dict "healthCheck" .scope.capabilities.health_check }}
            failureThreshold: 6
          readinessProbe:
            {{- if and (has .scope.capabilities.health_check "type") (eq .scope.capabilities.health_check.type "TCP") }}
            {{- template "probe.app_tcp" dict "port" .main_http_port }}
            {{- else }}
            {{- template "probe.http" dict "healthCheck" .scope.capabilities.health_check "port" .main_http_port }}
            {{- end }}
            {{- template "probe.base" dict "healthCheck" .scope.capabilities.health_check }}
            failureThreshold: 3
          startupProbe:
           {{- if and (has .scope.capabilities.health_check "type") (eq .scope.capabilities.health_check.type "TCP") }}
           {{- template "probe.app_tcp" dict "port" .main_http_port }}
           {{- else }}
           {{- template "probe.http" dict "healthCheck" .scope.capabilities.health_check "port" .main_http_port }}
           {{- end }}
           {{- template "probe.base" dict "healthCheck" .scope.capabilities.health_check }}
            failureThreshold: 90
          {{- end }}
          lifecycle:
            preStop:
              {{- if and (has . "prestop_sleep_mode") (eq .prestop_sleep_mode "native") }}
              sleep:
                {{- if $istio }}
                seconds: 15
                {{- else }}
                seconds: 16
                {{- end }}
              {{- else }}
              exec:
                command:
                {{- if $istio }}
                  - /bin/sleep
                  - '15'
                {{- else }}
                  - /bin/sleep
                  - '16'
                {{- end }}
              {{- end }}
          terminationMessagePath: /dev/termination-log
          terminationMessagePolicy: File
          imagePullPolicy: IfNotPresent
          volumeMounts:
    {{- if .parameters.results }}
      {{- range .parameters.results }}
        {{- if and (eq .type "file") }}
          {{- if gt (len .values) 0 }}
            {{- $key := .name | strings.ToLower | regexp.Replace "[^a-z0-9]+" "-" | strings.Trim "-" }}
            - name: {{ printf "file-%s" $key }}
              mountPath: {{ .destination_path | quote }}
              subPath: {{ filepath.Base .destination_path | quote }}
              readOnly: true
          {{- end }}
        {{- end }}
      {{- end }}
    {{- end }}
      volumes:
      {{- if .traffic_manager_config_map }}
      - name: nginx-config
        configMap:
          name: {{ .traffic_manager_config_map }}
      {{- end }}
{{- if .parameters.results }}
  {{- range .parameters.results }}
    {{- if and (eq .type "file") }}
      {{- if gt (len .values) 0 }}
        {{- $key := .name | strings.ToLower | regexp.Replace "[^a-z0-9]+" "-" | strings.Trim "-" }}
      - name: {{ printf "file-%s" $key }}
        secret:
          secretName: {{ $.names.secret_files }}
          items:
          - key: {{ printf "app-file-%s" $key }}
            path: {{ filepath.Base .destination_path | quote }}
      {{- end }}
    {{- end }}
  {{- end }}
{{- end }}
      restartPolicy: Always
      {{- if $istio }}
      terminationGracePeriodSeconds: 45
      {{- else }}
      terminationGracePeriodSeconds: 30
      {{- end }}
      dnsPolicy: ClusterFirst
      schedulerName: default-scheduler
      topologySpreadConstraints:
        - maxSkew: 1
          topologyKey: kubernetes.io/hostname
          whenUnsatisfiable: ScheduleAnyway
          labelSelector:
            matchLabels:
              name: {{ .names.deployment }}
  strategy:
    type: RollingUpdate
    rollingUpdate:
      maxUnavailable: 25%
      maxSurge: 25%
  revisionHistoryLimit: 10
  progressDeadlineSeconds: 600
