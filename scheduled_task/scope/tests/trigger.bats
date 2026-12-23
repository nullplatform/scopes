#!/usr/bin/env bats
# =============================================================================
# Unit tests for scheduled_task scope/trigger - manually trigger the CronJob
#
# Contract:
#   - A scope with no active deployment has no CronJob, so triggering must fail
#     early with a clear "deploy first" message instead of an opaque kubectl
#     error from `kubectl create job --from=cronjob/`.
# =============================================================================

setup() {
  export PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"
  source "$PROJECT_ROOT/testing/assertions.sh"

  # The workflow loads the `log` function via a `load logging` step, so the
  # script assumes it exists. Mock it here (errors go to stderr, like the real one).
  log() { if [ "$1" = "error" ]; then echo "$2" >&2; else echo "$2"; fi; }
  export -f log

  source "$PROJECT_ROOT/k8s/naming/resolve_names"
  export -f np_naming_list_by_label

  export K8S_NAMESPACE="default-namespace"

  # Base CONTEXT: deployed scope with an active deployment
  export CONTEXT='{
    "scope": {
      "id": "scope-123",
      "current_active_deployment": "deploy-456"
    },
    "providers": {
      "container-orchestration": {
        "cluster": {
          "namespace": "provider-namespace"
        }
      }
    }
  }'

  # Mock kubectl: cronjob exists, job creation succeeds
  kubectl() {
    case "$*" in
      "get cronjob -n provider-namespace -l scope_id=scope-123 -o jsonpath={.items[*].metadata.name}")
        echo "my-cronjob"
        return 0
        ;;
      "create job --from=cronjob/my-cronjob"*)
        return 0
        ;;
      *)
        return 0
        ;;
    esac
  }
  export -f kubectl

  # Deterministic timestamp for job name suffix
  date() { echo "1700000000"; }
  export -f date
}

teardown() {
  unset -f kubectl date log
}

# =============================================================================
# Success Flow
# =============================================================================
@test "trigger: success flow - finds cronjob and triggers a job" {
  run bash "$BATS_TEST_DIRNAME/../trigger"

  [ "$status" -eq 0 ]
  assert_contains "$output" "📝 Triggering job my-cronjob"
  assert_contains "$output" "✅ The job my-cronjob was triggered, you can follow the execution from the logs screen"
}

# =============================================================================
# Namespace: existing scopes stay where they run, the configured value may be a
# pattern
# =============================================================================
@test "trigger: renders a namespace pattern in cluster.namespace" {
  export CONTEXT=$(echo "$CONTEXT" | jq '.namespace.slug = "payments" | .providers["container-orchestration"].cluster.namespace = "{.namespace.slug}"')
  kubectl() {
    case "$*" in
      "get cronjob -n payments -l scope_id=scope-123 -o jsonpath={.items[*].metadata.name}") echo "my-cronjob" ;;
      "create job --from=cronjob/my-cronjob"*) echo "kubectl $*" ;;
    esac
    return 0
  }
  export -f kubectl

  run bash "$BATS_TEST_DIRNAME/../trigger"

  [ "$status" -eq 0 ]
  assert_contains "$output" "kubectl create job --from=cronjob/my-cronjob my-cronjob-1700000000 -n payments"
}

@test "trigger: finds the CronJob where the scope runs, not in the configured namespace" {
  kubectl() {
    case "$*" in
      "get deployments,services,cronjobs,jobs -A -l scope_id=scope-123"*) printf 'old-namespace' ;;
      "get namespace old-namespace "*) printf 'old-namespace/true' ;;
      "get cronjob -n old-namespace -l scope_id=scope-123 -o jsonpath={.items[*].metadata.name}") echo "my-cronjob" ;;
      "create job --from=cronjob/my-cronjob"*) echo "kubectl $*" ;;
    esac
    return 0
  }
  export -f kubectl

  run bash "$BATS_TEST_DIRNAME/../trigger"

  [ "$status" -eq 0 ]
  assert_contains "$output" "kubectl create job --from=cronjob/my-cronjob my-cronjob-1700000000 -n old-namespace"
}

@test "trigger: a scope in the K8S_NAMESPACE namespace stays there when container-orchestration names another one" {
  export CONTEXT=$(echo "$CONTEXT" | jq '.providers["container-orchestration"].cluster.namespace = "ns-c"')
  export K8S_NAMESPACE="ns-b"
  kubectl() {
    case "$*" in
      "get deployments,services,cronjobs,jobs -A -l scope_id=scope-123"*) printf 'ns-b' ;;
      "get namespace ns-b "*) printf 'ns-b/' ;;  # created outside nullplatform, no label
      "get cronjob -n ns-b -l scope_id=scope-123 -o jsonpath={.items[*].metadata.name}") echo "my-cronjob" ;;
      "create job --from=cronjob/my-cronjob"*) echo "kubectl $*" ;;
    esac
    return 0
  }
  export -f kubectl

  run bash "$BATS_TEST_DIRNAME/../trigger"

  [ "$status" -eq 0 ]
  assert_contains "$output" "kubectl create job --from=cronjob/my-cronjob my-cronjob-1700000000 -n ns-b"
}

# =============================================================================
# Error: scope not deployed (no active deployment)
# =============================================================================
@test "trigger: fails with a clear message when the scope has no active deployment" {
  export CONTEXT=$(echo "$CONTEXT" | jq 'del(.scope.current_active_deployment)')

  run bash "$BATS_TEST_DIRNAME/../trigger"

  [ "$status" -eq 1 ]
  assert_contains "$output" "❌ The scope has no active deployment, so there is no scheduled job to trigger"
  assert_contains "$output" "💡 Possible causes:"
  assert_contains "$output" "The scope has not been deployed yet"
  assert_contains "$output" "🔧 How to fix:"
  assert_contains "$output" "• Deploy the scope first, then trigger the job"
}

@test "trigger: fails when current_active_deployment is null" {
  export CONTEXT=$(echo "$CONTEXT" | jq '.scope.current_active_deployment = null')

  run bash "$BATS_TEST_DIRNAME/../trigger"

  [ "$status" -eq 1 ]
  assert_contains "$output" "❌ The scope has no active deployment, so there is no scheduled job to trigger"
  assert_contains "$output" "• Deploy the scope first, then trigger the job"
}

# =============================================================================
# Error: deployed but neither a CronJob nor a previous Job exists
# =============================================================================
@test "trigger: fails with a clear message when no CronJob or previous Job exists" {
  # No CronJob and no Job for the scope.
  kubectl() { echo ""; return 0; }
  export -f kubectl

  run bash "$BATS_TEST_DIRNAME/../trigger"

  [ "$status" -eq 1 ]
  assert_contains "$output" "❌ No CronJob or previous Job found for scope 'scope-123' in namespace 'provider-namespace'"
  assert_contains "$output" "💡 Possible causes:"
  assert_contains "$output" "🔧 How to fix:"
  assert_contains "$output" "• Verify a job exists: kubectl get job -n provider-namespace -l scope_id=scope-123"
}

@test "trigger: fails with a cluster-unreadable message when the CronJob lookup errors, without advising a redeploy" {
  kubectl() {
    case "$*" in
      "get cronjob -n provider-namespace -l scope_id=scope-123 -o jsonpath={.items[*].metadata.name}")
        echo "Error from server (Forbidden): cronjobs.batch is forbidden" >&2
        return 1
        ;;
      *)
        return 0
        ;;
    esac
  }
  export -f kubectl

  run bash "$BATS_TEST_DIRNAME/../trigger"

  [ "$status" -eq 1 ]
  assert_contains "$output" "❌ Could not check the cluster for the scope's CronJob in namespace 'provider-namespace'"
  assert_contains "$output" "💡 Possible causes:"
  assert_contains "$output" "- The cluster API server is unreachable"
  assert_contains "$output" "- RBAC denies reading cronjob in namespace 'provider-namespace'"
  assert_contains "$output" "🔧 How to fix:"
  assert_contains "$output" "• Verify cluster connectivity and RBAC: kubectl auth can-i get cronjob -n provider-namespace"

  [[ "$output" != *"No CronJob found"* ]]
  [[ "$output" != *"Redeploy the scope"* ]]
}

@test "trigger: fails with a cluster-unreadable message when the Job lookup errors, without advising a redeploy" {
  kubectl() {
    case "$*" in
      "get cronjob -n provider-namespace -l scope_id=scope-123 -o jsonpath={.items[*].metadata.name}")
        echo ""
        return 0
        ;;
      "get job -n provider-namespace -l scope_id=scope-123 --sort-by=.metadata.creationTimestamp -o jsonpath={.items[-1:].metadata.name}")
        echo "Error from server (Forbidden): jobs.batch is forbidden" >&2
        return 1
        ;;
      *)
        return 0
        ;;
    esac
  }
  export -f kubectl

  run bash "$BATS_TEST_DIRNAME/../trigger"

  [ "$status" -eq 1 ]
  assert_contains "$output" "❌ Could not check the cluster for the scope's previous Job in namespace 'provider-namespace'"
  assert_contains "$output" "💡 Possible causes:"
  assert_contains "$output" "- The cluster API server is unreachable"
  assert_contains "$output" "- RBAC denies reading job in namespace 'provider-namespace'"
  assert_contains "$output" "🔧 How to fix:"
  assert_contains "$output" "• Verify cluster connectivity and RBAC: kubectl auth can-i get job -n provider-namespace"

  [[ "$output" != *"No CronJob or previous Job found"* ]]
  [[ "$output" != *"Redeploy the scope"* ]]
}

# =============================================================================
# Run-once: no CronJob, clone the most recent Job into a fresh one
# =============================================================================
@test "trigger: run-once re-runs by cloning the last Job of the scope" {
  export CREATED_MANIFEST="$(mktemp)"

  kubectl() {
    case "$*" in
      "get cronjob -n provider-namespace -l scope_id=scope-123 -o jsonpath={.items[*].metadata.name}")
        echo ""  # run-once scope: no CronJob
        return 0
        ;;
      "get job -n provider-namespace -l scope_id=scope-123 --sort-by=.metadata.creationTimestamp -o jsonpath={.items[-1:].metadata.name}")
        echo "job-scope-123-old"
        return 0
        ;;
      "get job job-scope-123-old -n provider-namespace -o json")
        cat <<'JSON'
{
  "apiVersion": "batch/v1",
  "kind": "Job",
  "metadata": {
    "name": "job-scope-123-old",
    "namespace": "provider-namespace",
    "uid": "abc-uid",
    "resourceVersion": "12345",
    "creationTimestamp": "2026-01-01T00:00:00Z",
    "labels": {
      "scope_id": "scope-123",
      "controller-uid": "abc-uid",
      "batch.kubernetes.io/controller-uid": "abc-uid",
      "job-name": "job-scope-123-old"
    }
  },
  "spec": {
    "backoffLimit": 0,
    "selector": { "matchLabels": { "controller-uid": "abc-uid" } },
    "template": {
      "metadata": {
        "creationTimestamp": null,
        "labels": { "scope_id": "scope-123", "controller-uid": "abc-uid", "job-name": "job-scope-123-old" }
      },
      "spec": { "containers": [ { "name": "application", "image": "x" } ], "restartPolicy": "OnFailure" }
    }
  },
  "status": { "succeeded": 1 }
}
JSON
        return 0
        ;;
      "create -n provider-namespace -f -")
        cat > "$CREATED_MANIFEST"
        return 0
        ;;
      *)
        return 0
        ;;
    esac
  }
  export -f kubectl

  run bash "$BATS_TEST_DIRNAME/../trigger"

  [ "$status" -eq 0 ]
  assert_contains "$output" "📝 Re-running job job-scope-123-old as job-scope-123-1700000000"
  assert_contains "$output" "✅ The job job-scope-123-1700000000 was triggered, you can follow the execution from the logs screen"

  # The cloned manifest carries the new name and is stripped of the fields the
  # API would reject on create.
  local manifest="$(cat "$CREATED_MANIFEST")"
  assert_contains "$manifest" "job-scope-123-1700000000"
  ! grep -q "controller-uid" "$CREATED_MANIFEST"
  ! grep -q "job-scope-123-old" "$CREATED_MANIFEST"
  ! grep -q "selector" "$CREATED_MANIFEST"
  ! grep -q '"status"' "$CREATED_MANIFEST"

  rm -f "$CREATED_MANIFEST"
}

# =============================================================================
# Namespace resolution
# =============================================================================
@test "trigger: uses the namespace from the provider for lookup and job creation" {
  # kubectl only succeeds when called against the provider namespace; any other
  # namespace makes it fail, so this asserts the resolved namespace is threaded
  # through both the cronjob lookup and the job creation.
  kubectl() {
    case "$*" in
      "get cronjob -n provider-namespace"*)
        echo "my-cronjob"
        return 0
        ;;
      "create job --from=cronjob/my-cronjob"*"-n provider-namespace")
        return 0
        ;;
      *)
        echo "unexpected namespace: $*" >&2
        return 1
        ;;
    esac
  }
  export -f kubectl

  run bash "$BATS_TEST_DIRNAME/../trigger"

  [ "$status" -eq 0 ]
  assert_contains "$output" "✅ The job my-cronjob was triggered, you can follow the execution from the logs screen"
}

@test "trigger: falls back to the default namespace when the provider namespace is not set" {
  export CONTEXT=$(echo "$CONTEXT" | jq 'del(.providers["container-orchestration"].cluster.namespace)')

  kubectl() {
    case "$*" in
      "get cronjob -n default-namespace"*)
        echo "my-cronjob"
        return 0
        ;;
      "create job --from=cronjob/my-cronjob"*"-n default-namespace")
        return 0
        ;;
      *)
        echo "unexpected namespace: $*" >&2
        return 1
        ;;
    esac
  }
  export -f kubectl

  run bash "$BATS_TEST_DIRNAME/../trigger"

  [ "$status" -eq 0 ]
  assert_contains "$output" "✅ The job my-cronjob was triggered, you can follow the execution from the logs screen"
}

# The workflow includes values.yaml to set K8S_NAMESPACE, but the script also
# guards the expansion so that a missing include can never abort it under
# `set -u`. These reproduce that unguarded environment (K8S_NAMESPACE unset).
@test "trigger: does not abort under set -u when K8S_NAMESPACE is unset (uses provider namespace)" {
  unset K8S_NAMESPACE

  run bash "$BATS_TEST_DIRNAME/../trigger"

  [ "$status" -eq 0 ]
  assert_contains "$output" "✅ The job my-cronjob was triggered, you can follow the execution from the logs screen"
}

@test "trigger: falls back to the nullplatform default when K8S_NAMESPACE is unset and the provider namespace is absent" {
  unset K8S_NAMESPACE
  export CONTEXT=$(echo "$CONTEXT" | jq 'del(.providers["container-orchestration"].cluster.namespace)')

  kubectl() {
    case "$*" in
      "get cronjob -n nullplatform"*)
        echo "my-cronjob"
        return 0
        ;;
      "create job --from=cronjob/my-cronjob"*"-n nullplatform")
        return 0
        ;;
      *)
        echo "unexpected namespace: $*" >&2
        return 1
        ;;
    esac
  }
  export -f kubectl

  run bash "$BATS_TEST_DIRNAME/../trigger"

  [ "$status" -eq 0 ]
  assert_contains "$output" "✅ The job my-cronjob was triggered, you can follow the execution from the logs screen"
}

# =============================================================================
# Workflow wiring (trigger-job.yaml) — the layer the script tests can't see
# =============================================================================
@test "trigger-job workflow includes values.yaml so K8S_NAMESPACE is provided" {
  run grep -A2 "^include:" "$BATS_TEST_DIRNAME/../workflows/trigger-job.yaml"

  assert_equal "$status" "0"
  assert_contains "$output" "values.yaml"
}

@test "trigger-job workflow loads the log function before the trigger step" {
  run cat "$BATS_TEST_DIRNAME/../workflows/trigger-job.yaml"

  assert_equal "$status" "0"
  assert_contains "$output" "name: load logging"
  assert_contains "$output" "\$OVERRIDES_PATH/logging"
}

@test "trigger-job workflow loads np_naming_list_by_label before the trigger step" {
  run cat "$BATS_TEST_DIRNAME/../workflows/trigger-job.yaml"

  assert_equal "$status" "0"
  assert_contains "$output" "name: load naming"
  assert_contains "$output" "\$SERVICE_PATH/naming/resolve_names"
  assert_contains "$output" "np_naming_list_by_label"
}
