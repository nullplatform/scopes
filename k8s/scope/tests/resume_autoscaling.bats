#!/usr/bin/env bats
# =============================================================================
# Unit tests for scope/resume_autoscaling - restore HPA from paused state
# =============================================================================

setup() {
  # A NAMESPACE_OVERRIDE exported by the caller would change the expected fallback
  unset NAMESPACE_OVERRIDE
  # Get project root directory
  export PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"

  # Source assertions and shared functions
  source "$PROJECT_ROOT/testing/assertions.sh"
  log() { if [ "$1" = "error" ]; then echo "$2" >&2; else echo "$2"; fi; }
  export -f log
  source "$PROJECT_ROOT/k8s/naming/resolve_names"
  export -f np_naming_lookup np_naming_list_by_label
  source "$PROJECT_ROOT/k8s/scope/require_resource"
  export -f require_resource

  # Default environment
  export K8S_NAMESPACE="default-namespace"

  # Base CONTEXT with required fields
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
}

teardown() {
  unset NAMESPACE_OVERRIDE
  rm -f "${KUBECTL_ARGS_FILE:-}"
  unset -f kubectl
}

# =============================================================================
# HPA Not Found
# =============================================================================
@test "resume_autoscaling: fails when HPA does not exist" {
  kubectl() {
    case "$*" in
      "get hpa -n provider-namespace -l deployment_id=deploy-456 -o jsonpath={.items[*].metadata.name}")
        echo ""
        ;;
    esac
  }
  export -f kubectl

  run bash "$BATS_TEST_DIRNAME/../resume_autoscaling"

  [ "$status" -eq 1 ]
  assert_contains "$output" "❌ No HPA found for deployment deploy-456 in namespace 'provider-namespace'"
  assert_contains "$output" "💡 Possible causes:"
  assert_contains "$output" "   - Autoscaling is not configured for this deployment"
  assert_contains "$output" "🔧 How to fix:"
  assert_contains "$output" "   • Verify the HPA exists: kubectl get hpa -n provider-namespace -l deployment_id=deploy-456"
}

@test "resume_autoscaling: fails distinctly when the HPA lookup itself fails" {
  kubectl() {
    case "$*" in
      "get hpa -n provider-namespace -l deployment_id=deploy-456 -o jsonpath={.items[*].metadata.name}")
        echo "Error from server (Forbidden): hpas.autoscaling is forbidden"
        return 1
        ;;
    esac
  }
  export -f kubectl

  run bash "$BATS_TEST_DIRNAME/../resume_autoscaling"

  [ "$status" -eq 1 ]
  assert_contains "$output" "❌ Could not check the cluster for the HPA of deployment deploy-456"
  assert_contains "$output" "💡 Possible causes:"
  assert_contains "$output" "   - The cluster API server is unreachable"
  assert_contains "$output" "   - RBAC denies reading hpa in namespace 'provider-namespace'"
  assert_contains "$output" "🔧 How to fix:"
  assert_contains "$output" "   • Verify cluster connectivity and RBAC: kubectl auth can-i get hpa -n provider-namespace"
}

# =============================================================================
# HPA Already Active (idempotent)
# =============================================================================
@test "resume_autoscaling: succeeds when HPA is already active (empty annotation)" {
  kubectl() {
    case "$*" in
      "get hpa -n provider-namespace -l deployment_id=deploy-456 -o jsonpath={.items[*].metadata.name}")
        echo "hpa-d-scope-123-deploy-456"
        ;;
      "get hpa hpa-d-scope-123-deploy-456 -n provider-namespace -o jsonpath"*)
        echo ""
        ;;
    esac
  }
  export -f kubectl

  run bash "$BATS_TEST_DIRNAME/../resume_autoscaling"

  [ "$status" -eq 0 ]
  assert_contains "$output" "✅ HPA 'hpa-d-scope-123-deploy-456' is already active, no action needed"
}

@test "resume_autoscaling: succeeds when hpa is not paused" {
  kubectl() {
    case "$*" in
      "get hpa -n provider-namespace -l deployment_id=deploy-456 -o jsonpath={.items[*].metadata.name}")
        echo "hpa-d-scope-123-deploy-456"
        ;;
      "get hpa hpa-d-scope-123-deploy-456 -n provider-namespace -o jsonpath"*)
        echo "null"
        ;;
    esac
  }
  export -f kubectl

  run bash "$BATS_TEST_DIRNAME/../resume_autoscaling"

  [ "$status" -eq 0 ]
  assert_contains "$output" "✅ HPA 'hpa-d-scope-123-deploy-456' is already active, no action needed"
}

# =============================================================================
# Successful Resume Flow
# =============================================================================
@test "resume_autoscaling: complete successful resume flow" {
  kubectl() {
    case "$*" in
      "get hpa -n provider-namespace -l deployment_id=deploy-456 -o jsonpath={.items[*].metadata.name}")
        echo "hpa-d-scope-123-deploy-456"
        ;;
      "get hpa hpa-d-scope-123-deploy-456 -n provider-namespace -o jsonpath"*)
        echo '{"originalMinReplicas":3,"originalMaxReplicas":15,"pausedAt":"2024-06-15T10:30:00Z"}'
        ;;
      "patch hpa"*)
        return 0
        ;;
    esac
  }
  export -f kubectl

  run bash "$BATS_TEST_DIRNAME/../resume_autoscaling"

  [ "$status" -eq 0 ]
  assert_contains "$output" "📋 Found paused HPA configuration:"
  assert_contains "$output" "   Original min replicas: 3"
  assert_contains "$output" "   Original max replicas: 15"
  assert_contains "$output" "   Paused at: 2024-06-15T10:30:00Z"
  assert_contains "$output" "📝 Resuming autoscaling..."
  assert_contains "$output" "✅ Autoscaling resumed successfully"
  assert_contains "$output" "   HPA: hpa-d-scope-123-deploy-456"
  assert_contains "$output" "   Namespace: provider-namespace"
  assert_contains "$output" "   Min replicas: 3"
  assert_contains "$output" "   Max replicas: 15"
}

@test "resume_autoscaling: removes paused annotation" {
  kubectl() {
    case "$*" in
      "get hpa -n provider-namespace -l deployment_id=deploy-456 -o jsonpath={.items[*].metadata.name}")
        echo "hpa-d-scope-123-deploy-456"
        ;;
      "get hpa hpa-d-scope-123-deploy-456 -n provider-namespace -o jsonpath"*)
        echo '{"originalMinReplicas":2,"originalMaxReplicas":10,"pausedAt":"2024-01-01T00:00:00Z"}'
        ;;
      "patch hpa"*)
        if [[ "$*" == *"null"* ]]; then
          return 0
        fi
        return 1
        ;;
    esac
  }
  export -f kubectl

  run bash "$BATS_TEST_DIRNAME/../resume_autoscaling"

  [ "$status" -eq 0 ]
}

# =============================================================================
# Namespace Resolution Tests
# =============================================================================
@test "resume_autoscaling: uses namespace from provider" {
  kubectl() {
    case "$*" in
      "get hpa -n provider-namespace -l deployment_id=deploy-456 -o jsonpath={.items[*].metadata.name}")
        echo "hpa-d-scope-123-deploy-456"
        ;;
      *"-n provider-namespace"*)
        if [[ "$*" == *"-o jsonpath"* ]]; then
          echo '{"originalMinReplicas":2,"originalMaxReplicas":10,"pausedAt":"2024-01-01T00:00:00Z"}'
        else
          return 0
        fi
        ;;
      *)
        return 1
        ;;
    esac
  }
  export -f kubectl

  run bash "$BATS_TEST_DIRNAME/../resume_autoscaling"

  [ "$status" -eq 0 ]
  assert_contains "$output" "   Namespace: provider-namespace"
}

@test "resume_autoscaling: falls back to default namespace" {
  export CONTEXT=$(echo "$CONTEXT" | jq 'del(.providers["container-orchestration"].cluster.namespace)')

  kubectl() {
    case "$*" in
      "get hpa -n default-namespace -l deployment_id=deploy-456 -o jsonpath={.items[*].metadata.name}")
        echo "hpa-d-scope-123-deploy-456"
        ;;
      *"-n default-namespace"*)
        if [[ "$*" == *"-o jsonpath"* ]]; then
          echo '{"originalMinReplicas":2,"originalMaxReplicas":10,"pausedAt":"2024-01-01T00:00:00Z"}'
        else
          return 0
        fi
        ;;
      *)
        return 1
        ;;
    esac
  }
  export -f kubectl

  run bash "$BATS_TEST_DIRNAME/../resume_autoscaling"

  [ "$status" -eq 0 ]
  assert_contains "$output" "   Namespace: default-namespace"
}

# =============================================================================
# Namespace resolution - must match scope/build_context, or the action looks
# for the scope's objects in a namespace the deployment never wrote to
# =============================================================================
@test "resume_autoscaling: the scope-configurations namespace wins over container-orchestration" {
  export CONTEXT=$(echo "$CONTEXT" | jq '.providers["scope-configurations"] = {cluster: {namespace: "from-scope-config"}}')
  export KUBECTL_ARGS_FILE="$(mktemp)"
  kubectl() { printf '%s\n' "$*" >> "$KUBECTL_ARGS_FILE"; return 1; }
  export -f kubectl

  run bash "$BATS_TEST_DIRNAME/../resume_autoscaling"

  grep -qE -- '(^| )-n from-scope-config( |$)' "$KUBECTL_ARGS_FILE"
  ! grep -qE -- '(^| )-n provider-namespace( |$)' "$KUBECTL_ARGS_FILE" || false
}

@test "resume_autoscaling: honors NAMESPACE_OVERRIDE when no provider sets a namespace" {
  export CONTEXT=$(echo "$CONTEXT" | jq 'del(.providers)')
  export NAMESPACE_OVERRIDE="from-channel"
  export KUBECTL_ARGS_FILE="$(mktemp)"
  kubectl() { printf '%s\n' "$*" >> "$KUBECTL_ARGS_FILE"; return 1; }
  export -f kubectl

  run bash "$BATS_TEST_DIRNAME/../resume_autoscaling"

  grep -qE -- '(^| )-n from-channel( |$)' "$KUBECTL_ARGS_FILE"
}
