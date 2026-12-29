#!/usr/bin/env bats
# =============================================================================
# Tests for scheduled_task/deployment/build_deployment.
#
# Mirrors k8s/deployment/tests/build_deployment.bats with a scheduled_task
# context (CronJob instead of Deployment). The same file-parameter regressions
# apply because scheduled_task reuses the k8s secret templates and ships its
# own deployment template that follows the same two-Secret + sanitized-name
# pattern.
# =============================================================================

setup() {
  export PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"
  source "$PROJECT_ROOT/testing/assertions.sh"

  export OUTPUT_DIR="$(mktemp -d)"
  export SCOPE_ID="scope-123"
  export DEPLOYMENT_ID="deploy-456"
  export REPLICAS="1"

  # scheduled_task reuses the k8s secret templates and ships its own
  # deployment template under scheduled_task/deployment/templates/.
  export DEPLOYMENT_TEMPLATE="$PROJECT_ROOT/scheduled_task/deployment/templates/deployment.yaml.tpl"
  export SECRET_TEMPLATE="$PROJECT_ROOT/k8s/deployment/templates/secret.yaml.tpl"
  export SECRET_FILES_TEMPLATE="$PROJECT_ROOT/k8s/deployment/templates/secret-files.yaml.tpl"

  export CONTEXT='{}'

  # Mock gomplate for orchestration tests (any test that doesn't `unset -f`).
  gomplate() {
    local out_file=""
    while [[ $# -gt 0 ]]; do
      case $1 in
        --out) out_file="$2"; shift 2 ;;
        *) shift ;;
      esac
    done
    echo "apiVersion: v1" > "$out_file"
    return 0
  }
  export -f gomplate
}

teardown() {
  rm -rf "$OUTPUT_DIR"
  unset -f gomplate
}

# =============================================================================
# File creation — confirms the script renders deployment + both Secrets
# =============================================================================
@test "build_deployment: creates deployment file with correct name" {
  run bash "$BATS_TEST_DIRNAME/../build_deployment"
  [ "$status" -eq 0 ]
  assert_file_exists "$OUTPUT_DIR/deployment-scope-123-deploy-456.yaml"
}

@test "build_deployment: creates secret file with correct name" {
  run bash "$BATS_TEST_DIRNAME/../build_deployment"
  [ "$status" -eq 0 ]
  assert_file_exists "$OUTPUT_DIR/secret-scope-123-deploy-456.yaml"
}

@test "build_deployment: creates secret-files file with correct name" {
  run bash "$BATS_TEST_DIRNAME/../build_deployment"
  [ "$status" -eq 0 ]
  assert_file_exists "$OUTPUT_DIR/secret-files-scope-123-deploy-456.yaml"
}

# =============================================================================
# Rendering tests — real gomplate, assert on rendered output
# =============================================================================
# Minimal context that satisfies the scheduled_task deployment template plus
# the shared k8s secret + secret-files templates. Includes a file param with
# (a) a display name that needs sanitizing and (b) a destination_path with a
# leading `[` to lock in YAML quoting at every insertion point.
_render_context() {
  cat <<'JSON'
{
  "account": {"id": "acc1", "slug": "acct"},
  "namespace": {"id": "ns1", "slug": "nsps"},
  "application": {"id": "app1", "slug": "appslug"},
  "release": {"semver": "1.0.0"},
  "scope": {
    "id": "scope-123",
    "slug": "scopeslug",
    "domain": "x.example.com",
    "dimensions": {"env": "dev"},
    "capabilities": {
      "cpu_millicores": 100,
      "ram_memory": 128,
      "cron": "*/5 * * * *",
      "concurrency_policy": "Forbid",
      "history_limit": {"successful": 3, "failed": 1},
      "retries": 0
    }
  },
  "deployment": {"id": "deploy-456"},
  "names": {
    "deployment": "nightly-dep-456",
    "cronjob": "nightly-job-456",
    "secret": "nightly-env-456",
    "secret_files": "nightly-env-456-files"
  },
  "k8s_namespace": "ns-test",
  "k8s_modifiers": {},
  "asset": {"url": "example.com/app:latest"},
  "component": "app",
  "service_account_name": "",
  "pull_secrets": {"ENABLED": false, "SECRETS": []},
  "parameters": {
    "results": [
      {"type": "environment", "variable": "MY_VAR", "values": [{"value": "hello"}]},
      {"type": "file", "name": "API P12 Cert!", "destination_path": "/app-data/[2026-05-27] cert.p12", "values": [{"value": "data:application/x-pkcs12;base64,QUFBQkJC"}]}
    ]
  }
}
JSON
}

# Asserts each object name in a rendered Job/CronJob against its .names key.
# $2 is the indentation of the pod template's metadata (Job: 4, CronJob: 8).
_assert_names() {
  local file="$1" indent="$2"
  [ "$(awk '/^metadata:/{f=1} f&&/^  name:/{print $2; exit}' "$file")" = "nightly-job-456" ]
  [ "$(grep -A2 "^${indent}metadata:" "$file" | grep -c 'name: nightly-dep-456$')" -eq 1 ]
  [ "$(grep -A1 -- '- secretRef:' "$file" | grep -c 'name: nightly-env-456$')" -eq 1 ]
  ! grep -qE '(^|[^a-z])(s|d|job)-scope-123-' "$file"
}

@test "build_deployment: file-type parameter splits binary into a separate Secret" {
  unset -f gomplate  # use the real gomplate binary

  export CONTEXT="$(_render_context)"

  run bash "$BATS_TEST_DIRNAME/../build_deployment"
  [ "$status" -eq 0 ]

  local secret_file="$OUTPUT_DIR/secret-scope-123-deploy-456.yaml"
  local secret_files_file="$OUTPUT_DIR/secret-files-scope-123-deploy-456.yaml"
  local deploy_file="$OUTPUT_DIR/deployment-scope-123-deploy-456.yaml"

  assert_file_exists "$secret_file"
  assert_file_exists "$secret_files_file"
  assert_file_exists "$deploy_file"

  # The envFrom Secret must not carry any file-related keys, otherwise the
  # binary content would be injected as an env var and runc would reject it.
  ! grep -E 'app-(data|file)-' "$secret_file"

  # The files Secret holds only the binary content under a sanitized key.
  assert_contains "$(cat "$secret_files_file")" "name: nightly-env-456-files"
  assert_contains "$(cat "$secret_files_file")" "app-file-api-p12-cert: QUFBQkJC"
  ! grep -E 'app-data-' "$secret_files_file"

  # The CronJob's application container gets a plain `env:` entry whose value
  # is the destination path, plus a volume mount reading from the files Secret.
  assert_contains "$(cat "$deploy_file")" "- name: app-data-api-p12-cert"
  # Leading `[` in the path makes YAML parse the value as a flow sequence
  # unless quoted — the four insertion points below all require quoting.
  assert_contains "$(cat "$deploy_file")" 'value: "/app-data/[2026-05-27] cert.p12"'
  assert_contains "$(cat "$deploy_file")" 'mountPath: "/app-data/[2026-05-27] cert.p12"'
  assert_contains "$(cat "$deploy_file")" 'subPath: "[2026-05-27] cert.p12"'
  assert_contains "$(cat "$deploy_file")" 'path: "[2026-05-27] cert.p12"'

  assert_contains "$(cat "$deploy_file")" "secretName: nightly-env-456-files"
  assert_contains "$(cat "$deploy_file")" "key: app-file-api-p12-cert"
}

@test "build_deployment: secret-files renders empty when no file params" {
  unset -f gomplate

  export CONTEXT="$(_render_context | jq '.parameters.results |= map(select(.type != "file"))')"

  run bash "$BATS_TEST_DIRNAME/../build_deployment"
  [ "$status" -eq 0 ]

  # gomplate skips writing the output when the template renders empty;
  # apply_templates handles missing/empty files gracefully.
  local secret_files_file="$OUTPUT_DIR/secret-files-scope-123-deploy-456.yaml"
  [ ! -f "$secret_files_file" ] || [ ! -s "$secret_files_file" ]
}

# =============================================================================
# Run-once mode — cron == "run-once" renders a Job instead of a CronJob
# =============================================================================
@test "build_deployment: scheduled mode renders a CronJob with a schedule" {
  unset -f gomplate

  export CONTEXT="$(_render_context)"

  run bash "$BATS_TEST_DIRNAME/../build_deployment"
  [ "$status" -eq 0 ]

  local deploy_file="$OUTPUT_DIR/deployment-scope-123-deploy-456.yaml"
  assert_contains "$(cat "$deploy_file")" "kind: CronJob"
  assert_contains "$(cat "$deploy_file")" 'schedule: "*/5 * * * *"'
  assert_contains "$(cat "$deploy_file")" "jobTemplate:"
  _assert_names "$deploy_file" "        "
}

@test "build_deployment: run-once mode renders a Job that runs on deploy" {
  unset -f gomplate

  # Default JOB_WAIT_TIMEOUT (600) drives the Job's activeDeadlineSeconds.
  export CONTEXT="$(_render_context | jq '.scope.capabilities.cron = "run-once"')"

  run bash "$BATS_TEST_DIRNAME/../build_deployment"
  [ "$status" -eq 0 ]

  local deploy_file="$OUTPUT_DIR/deployment-scope-123-deploy-456.yaml"
  local rendered="$(cat "$deploy_file")"

  # A one-shot Job, not a CronJob — none of the CronJob-only fields appear.
  assert_contains "$rendered" "kind: Job"
  ! grep -q "kind: CronJob" "$deploy_file"
  ! grep -q "schedule:" "$deploy_file"
  ! grep -q "concurrencyPolicy:" "$deploy_file"
  ! grep -q "jobTemplate:" "$deploy_file"

  # Job-only knobs: retries -> backoffLimit, timeout -> activeDeadlineSeconds,
  # plus a TTL so finished one-shot Jobs are garbage-collected.
  assert_contains "$rendered" "backoffLimit: 0"
  assert_contains "$rendered" "activeDeadlineSeconds: 600"
  assert_contains "$rendered" "ttlSecondsAfterFinished: 86400"

  # The pod block is intact one level shallower (spec.template.spec).
  assert_contains "$rendered" "- name: application"
  assert_contains "$rendered" "restartPolicy: OnFailure"

  # Every name comes from its own .names key, like the CronJob branch. The
  # fixture gives each key a distinct value outside the ids scheme, so a
  # hardcoded or swapped name fails here.
  _assert_names "$deploy_file" "    "
}

@test "build_deployment: run-once Job keeps file-parameter volumes and mounts" {
  unset -f gomplate

  export CONTEXT="$(_render_context | jq '.scope.capabilities.cron = "run-once"')"

  run bash "$BATS_TEST_DIRNAME/../build_deployment"
  [ "$status" -eq 0 ]

  local deploy_file="$OUTPUT_DIR/deployment-scope-123-deploy-456.yaml"
  local rendered="$(cat "$deploy_file")"

  assert_contains "$rendered" "- name: app-data-api-p12-cert"
  assert_contains "$rendered" 'value: "/app-data/[2026-05-27] cert.p12"'
  assert_contains "$rendered" 'mountPath: "/app-data/[2026-05-27] cert.p12"'
  assert_contains "$rendered" "secretName: nightly-env-456-files"
  assert_contains "$rendered" "key: app-file-api-p12-cert"
  ! grep -qE '(^|[^a-z])(s|d|job)-scope-123-' "$deploy_file"
}

@test "build_deployment: JOB_WAIT_TIMEOUT overrides the Job activeDeadlineSeconds" {
  unset -f gomplate

  export JOB_WAIT_TIMEOUT=120
  export CONTEXT="$(_render_context | jq '.scope.capabilities.cron = "run-once"')"

  run bash "$BATS_TEST_DIRNAME/../build_deployment"
  [ "$status" -eq 0 ]

  local deploy_file="$OUTPUT_DIR/deployment-scope-123-deploy-456.yaml"
  assert_contains "$(cat "$deploy_file")" "activeDeadlineSeconds: 120"
}

# =============================================================================
# IAM.MODE azure — the pods carry the AKS workload identity label
# =============================================================================
@test "build_deployment: IAM.MODE azure labels the CronJob pods for workload identity" {
  unset -f gomplate

  export CONTEXT="$(_render_context | jq '. + {iam_mode: "azure", service_account_name: "np-app1-dev"}')"

  run bash "$BATS_TEST_DIRNAME/../build_deployment"
  [ "$status" -eq 0 ]

  local deploy_file="$OUTPUT_DIR/deployment-scope-123-deploy-456.yaml"
  assert_contains "$(cat "$deploy_file")" "kind: CronJob"
  # Only in the pod template's labels (jobTemplate.spec.template.metadata).
  [ "$(grep -c 'azure.workload.identity/use' "$deploy_file")" -eq 1 ]
  grep -q '^            azure.workload.identity/use: "true"$' "$deploy_file"
  assert_contains "$(cat "$deploy_file")" "serviceAccountName: np-app1-dev"
}

@test "build_deployment: IAM.MODE azure labels the run-once Job pods for workload identity" {
  unset -f gomplate

  export CONTEXT="$(_render_context | jq '.scope.capabilities.cron = "run-once" | . + {iam_mode: "azure", service_account_name: "np-app1-dev"}')"

  run bash "$BATS_TEST_DIRNAME/../build_deployment"
  [ "$status" -eq 0 ]

  local deploy_file="$OUTPUT_DIR/deployment-scope-123-deploy-456.yaml"
  assert_contains "$(cat "$deploy_file")" "kind: Job"
  # Only in the pod template's labels (spec.template.metadata).
  [ "$(grep -c 'azure.workload.identity/use' "$deploy_file")" -eq 1 ]
  grep -q '^        azure.workload.identity/use: "true"$' "$deploy_file"
  assert_contains "$(cat "$deploy_file")" "serviceAccountName: np-app1-dev"
}

@test "build_deployment: other IAM modes leave the Job and CronJob pods without the azure label" {
  unset -f gomplate

  local deploy_file="$OUTPUT_DIR/deployment-scope-123-deploy-456.yaml"
  for cron in "*/5 * * * *" "run-once"; do
    for mode in irsa pod_identity gke ""; do
      export CONTEXT="$(_render_context | jq --arg cron "$cron" --arg mode "$mode" '.scope.capabilities.cron = $cron | . + {iam_mode: $mode}')"

      run bash "$BATS_TEST_DIRNAME/../build_deployment"
      [ "$status" -eq 0 ]
      if grep -q 'azure.workload.identity/use' "$deploy_file"; then
        echo "IAM.MODE '$mode' with cron '$cron' rendered the azure workload identity label"
        return 1
      fi
    done
  done
}
