#!/usr/bin/env bats
# =============================================================================
# Unit tests for scope/set_desired_instance_count - set deployment replicas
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
  export ACTION_PARAMETERS_DESIRED_INSTANCES="5"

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
  rm -f "${REPLICAS_COUNTER_FILE:-}" "${HPA_MIN_COUNTER_FILE:-}" "${HPA_MAX_COUNTER_FILE:-}"
}

# =============================================================================
# Parameter Validation Tests
# =============================================================================
@test "set_desired_instance_count: fails when DESIRED_INSTANCES not set" {
  unset ACTION_PARAMETERS_DESIRED_INSTANCES

  run bash "$BATS_TEST_DIRNAME/../set_desired_instance_count"

  [ "$status" -eq 1 ]
  assert_contains "$output" "📝 Setting desired instance count..."
  assert_contains "$output" "❌ desired_instances parameter not found"
  assert_contains "$output" "💡 Possible causes:"
  assert_contains "$output" "The ACTION_PARAMETERS_DESIRED_INSTANCES environment variable is not set"
  assert_contains "$output" "🔧 How to fix:"
  assert_contains "$output" "• Set the desired_instances parameter in the action configuration"
}

@test "set_desired_instance_count: fails when DESIRED_INSTANCES is empty" {
  export ACTION_PARAMETERS_DESIRED_INSTANCES=""

  run bash "$BATS_TEST_DIRNAME/../set_desired_instance_count"

  [ "$status" -eq 1 ]
  assert_contains "$output" "📝 Setting desired instance count..."
  assert_contains "$output" "❌ desired_instances parameter not found"
  assert_contains "$output" "💡 Possible causes:"
  assert_contains "$output" "The ACTION_PARAMETERS_DESIRED_INSTANCES environment variable is not set"
  assert_contains "$output" "🔧 How to fix:"
  assert_contains "$output" "• Set the desired_instances parameter in the action configuration"
}

# =============================================================================
# Deployment Not Found
# =============================================================================
@test "set_desired_instance_count: fails when deployment not found" {
  kubectl() {
    case "$*" in
      "get deployment -n provider-namespace -l deployment_id=deploy-456 -o jsonpath={.items[*].metadata.name}")
        echo ""
        ;;
      *)
        return 0
        ;;
    esac
  }
  export -f kubectl

  run bash "$BATS_TEST_DIRNAME/../set_desired_instance_count"

  [ "$status" -eq 1 ]
  assert_contains "$output" "📋 Desired instances: 5"
  assert_contains "$output" "❌ No deployment found for deployment deploy-456 in namespace 'provider-namespace'"
  assert_contains "$output" "💡 Possible causes:"
  assert_contains "$output" "   - The deployment was not created yet or was deleted"
  assert_contains "$output" "🔧 How to fix:"
  assert_contains "$output" "   • Verify the deployment exists: kubectl get deployment -n provider-namespace -l deployment_id=deploy-456"
}

@test "set_desired_instance_count: fails distinctly when the deployment lookup itself fails" {
  kubectl() {
    case "$*" in
      "get deployment -n provider-namespace -l deployment_id=deploy-456 -o jsonpath={.items[*].metadata.name}")
        echo "Error from server (Forbidden): deployments.apps is forbidden"
        return 1
        ;;
      *)
        return 0
        ;;
    esac
  }
  export -f kubectl

  run bash "$BATS_TEST_DIRNAME/../set_desired_instance_count"

  [ "$status" -eq 1 ]
  assert_contains "$output" "❌ Could not check the cluster for the deployment of deployment deploy-456"
  assert_contains "$output" "💡 Possible causes:"
  assert_contains "$output" "   - The cluster API server is unreachable"
  assert_contains "$output" "   - RBAC denies reading deployment in namespace 'provider-namespace'"
  assert_contains "$output" "🔧 How to fix:"
  assert_contains "$output" "   • Verify cluster connectivity and RBAC: kubectl auth can-i get deployment -n provider-namespace"
}

@test "set_desired_instance_count: fails distinctly when the HPA lookup itself fails" {
  kubectl() {
    case "$*" in
      "get deployment -n provider-namespace -l deployment_id=deploy-456 -o jsonpath={.items[*].metadata.name}")
        echo "d-scope-123-deploy-456"
        ;;
      "get hpa -n provider-namespace -l deployment_id=deploy-456 -o jsonpath={.items[*].metadata.name}")
        echo "Error from server (Forbidden): hpas.autoscaling is forbidden"
        return 1
        ;;
      *)
        return 0
        ;;
    esac
  }
  export -f kubectl

  run bash "$BATS_TEST_DIRNAME/../set_desired_instance_count"

  [ "$status" -eq 1 ]
  assert_contains "$output" "❌ Could not check the cluster for the HPA of deployment deploy-456"
  assert_contains "$output" "💡 Possible causes:"
  assert_contains "$output" "   - The cluster API server is unreachable"
  assert_contains "$output" "   - RBAC denies reading hpa in namespace 'provider-namespace'"
  assert_contains "$output" "🔧 How to fix:"
  assert_contains "$output" "   • Verify cluster connectivity and RBAC: kubectl auth can-i get hpa -n provider-namespace"
}

# =============================================================================
# No HPA Path - Complete Flow
# =============================================================================
@test "set_desired_instance_count: complete flow with no HPA" {
  export REPLICAS_COUNTER_FILE=$(mktemp)
  echo "0" > "$REPLICAS_COUNTER_FILE"

  kubectl() {
    case "$*" in
      "get deployment -n provider-namespace -l deployment_id=deploy-456 -o jsonpath={.items[*].metadata.name}")
        echo "d-scope-123-deploy-456"
        ;;
      "get hpa -n provider-namespace -l deployment_id=deploy-456 -o jsonpath={.items[*].metadata.name}")
        echo ""
        ;;
      "get deployment d-scope-123-deploy-456 -n provider-namespace -o jsonpath"*)
        if [[ "$*" == *"readyReplicas"* ]]; then
          echo "5"
        else
          local count
          count=$(cat "$REPLICAS_COUNTER_FILE")
          echo $(( count + 1 )) > "$REPLICAS_COUNTER_FILE"
          if [[ "$count" == "0" ]]; then
            echo "3"  # CURRENT_REPLICAS
          else
            echo "5"  # FINAL_REPLICAS (after scale)
          fi
        fi
        ;;
      "scale deployment"*)
        return 0
        ;;
      "rollout status"*)
        return 0
        ;;
      *)
        return 0
        ;;
    esac
  }
  export -f kubectl

  run bash "$BATS_TEST_DIRNAME/../set_desired_instance_count"
  rm -f "$REPLICAS_COUNTER_FILE"

  [ "$status" -eq 0 ]
  assert_contains "$output" "📝 Setting desired instance count..."
  assert_contains "$output" "📋 Desired instances: 5"
  assert_contains "$output" "📋 Deployment: d-scope-123-deploy-456"
  assert_contains "$output" "📋 Namespace: provider-namespace"
  assert_contains "$output" "📋 Current replicas: 3"
  assert_contains "$output" "📋 No HPA found for this deployment"
  assert_contains "$output" "📝 Updating deployment (no HPA)..."
  assert_contains "$output" "✅ Deployment scaled to 5 replicas"
  assert_contains "$output" "🔍 Waiting for deployment rollout to complete..."
  assert_contains "$output" "📋 Final status:"
  assert_contains "$output" "   Deployment replicas: 5"
  assert_contains "$output" "   Ready replicas: 5"
  assert_contains "$output" "✨ Instance count successfully set to 5"
}

# =============================================================================
# Active HPA Path - Complete Flow
# =============================================================================
@test "set_desired_instance_count: complete flow with active HPA" {
  export REPLICAS_COUNTER_FILE=$(mktemp)
  export HPA_MIN_COUNTER_FILE=$(mktemp)
  export HPA_MAX_COUNTER_FILE=$(mktemp)
  echo "0" > "$REPLICAS_COUNTER_FILE"
  echo "0" > "$HPA_MIN_COUNTER_FILE"
  echo "0" > "$HPA_MAX_COUNTER_FILE"

  kubectl() {
    case "$*" in
      "get deployment -n provider-namespace -l deployment_id=deploy-456 -o jsonpath={.items[*].metadata.name}")
        echo "d-scope-123-deploy-456"
        ;;
      "get hpa -n provider-namespace -l deployment_id=deploy-456 -o jsonpath={.items[*].metadata.name}")
        echo "hpa-d-scope-123-deploy-456"
        ;;
      "get deployment d-scope-123-deploy-456 -n provider-namespace -o jsonpath"*)
        if [[ "$*" == *"readyReplicas"* ]]; then
          echo "5"
        else
          local count
          count=$(cat "$REPLICAS_COUNTER_FILE")
          echo $(( count + 1 )) > "$REPLICAS_COUNTER_FILE"
          if [[ "$count" == "0" ]]; then
            echo "3"  # CURRENT_REPLICAS
          else
            echo "5"  # FINAL_REPLICAS
          fi
        fi
        ;;
      "get hpa hpa-d-scope-123-deploy-456 -n provider-namespace -o jsonpath"*)
        if [[ "$*" == *"autoscaling-paused"* ]]; then
          echo ""  # Not paused
        elif [[ "$*" == *"minReplicas"* ]]; then
          local count
          count=$(cat "$HPA_MIN_COUNTER_FILE")
          echo $(( count + 1 )) > "$HPA_MIN_COUNTER_FILE"
          if [[ "$count" == "0" ]]; then
            echo "2"   # Before patch
          else
            echo "5"   # After patch (final status)
          fi
        elif [[ "$*" == *"maxReplicas"* ]]; then
          local count
          count=$(cat "$HPA_MAX_COUNTER_FILE")
          echo $(( count + 1 )) > "$HPA_MAX_COUNTER_FILE"
          if [[ "$count" == "0" ]]; then
            echo "10"  # Before patch
          else
            echo "5"   # After patch (final status)
          fi
        fi
        ;;
      "patch hpa"*)
        return 0
        ;;
      "rollout status"*)
        return 0
        ;;
      *)
        return 0
        ;;
    esac
  }
  export -f kubectl

  run bash "$BATS_TEST_DIRNAME/../set_desired_instance_count"
  rm -f "$REPLICAS_COUNTER_FILE" "$HPA_MIN_COUNTER_FILE" "$HPA_MAX_COUNTER_FILE"

  [ "$status" -eq 0 ]
  assert_contains "$output" "📝 Setting desired instance count..."
  assert_contains "$output" "📋 Desired instances: 5"
  assert_contains "$output" "📋 Current replicas: 3"
  assert_contains "$output" "📋 HPA found: hpa-d-scope-123-deploy-456"
  assert_contains "$output" "📋 HPA is currently ACTIVE"
  assert_contains "$output" "📝 Updating HPA for active autoscaling..."
  assert_contains "$output" "📋 Current HPA range: 2 - 10 replicas"
  assert_contains "$output" "📋 Setting desired instances to 5 by updating HPA range"
  assert_contains "$output" "✅ HPA updated: min=5, max=5"
  assert_contains "$output" "🔍 Waiting for deployment rollout to complete..."
  assert_contains "$output" "📋 Final status:"
  assert_contains "$output" "   Deployment replicas: 5"
  assert_contains "$output" "   Ready replicas: 5"
  assert_contains "$output" "   HPA range: 5 - 5 replicas"
  assert_contains "$output" "✨ Instance count successfully set to 5"
}

# =============================================================================
# Paused HPA Path - Complete Flow
# =============================================================================
@test "set_desired_instance_count: complete flow with paused HPA" {
  export REPLICAS_COUNTER_FILE=$(mktemp)
  echo "0" > "$REPLICAS_COUNTER_FILE"

  kubectl() {
    case "$*" in
      "get deployment -n provider-namespace -l deployment_id=deploy-456 -o jsonpath={.items[*].metadata.name}")
        echo "d-scope-123-deploy-456"
        ;;
      "get hpa -n provider-namespace -l deployment_id=deploy-456 -o jsonpath={.items[*].metadata.name}")
        echo "hpa-d-scope-123-deploy-456"
        ;;
      "get deployment d-scope-123-deploy-456 -n provider-namespace -o jsonpath"*)
        if [[ "$*" == *"readyReplicas"* ]]; then
          echo "5"
        else
          local count
          count=$(cat "$REPLICAS_COUNTER_FILE")
          echo $(( count + 1 )) > "$REPLICAS_COUNTER_FILE"
          if [[ "$count" == "0" ]]; then
            echo "3"  # CURRENT_REPLICAS
          else
            echo "5"  # FINAL_REPLICAS
          fi
        fi
        ;;
      "get hpa hpa-d-scope-123-deploy-456 -n provider-namespace -o jsonpath"*)
        if [[ "$*" == *"autoscaling-paused"* ]]; then
          echo '{"originalMinReplicas":2,"originalMaxReplicas":10}'  # Paused
        elif [[ "$*" == *"minReplicas"* ]]; then
          echo "5"
        elif [[ "$*" == *"maxReplicas"* ]]; then
          echo "5"
        fi
        ;;
      "scale deployment"*)
        return 0
        ;;
      "rollout status"*)
        return 0
        ;;
      *)
        return 0
        ;;
    esac
  }
  export -f kubectl

  run bash "$BATS_TEST_DIRNAME/../set_desired_instance_count"
  rm -f "$REPLICAS_COUNTER_FILE"

  [ "$status" -eq 0 ]
  assert_contains "$output" "📝 Setting desired instance count..."
  assert_contains "$output" "📋 Current replicas: 3"
  assert_contains "$output" "📋 HPA found: hpa-d-scope-123-deploy-456"
  assert_contains "$output" "📋 HPA is currently PAUSED"
  assert_contains "$output" "📝 Updating deployment (HPA paused)..."
  assert_contains "$output" "✅ Deployment scaled to 5 replicas"
  assert_contains "$output" "🔍 Waiting for deployment rollout to complete..."
  assert_contains "$output" "📋 Final status:"
  assert_contains "$output" "   Deployment replicas: 5"
  assert_contains "$output" "   Ready replicas: 5"
  assert_contains "$output" "   HPA range: 5 - 5 replicas"
  assert_contains "$output" "✨ Instance count successfully set to 5"
}

# =============================================================================
# Namespace Resolution Tests
# =============================================================================
@test "set_desired_instance_count: uses namespace from provider" {
  kubectl() {
    case "$*" in
      "get deployment -n provider-namespace -l deployment_id=deploy-456 -o jsonpath={.items[*].metadata.name}")
        echo "d-scope-123-deploy-456"
        ;;
      "get hpa -n provider-namespace -l deployment_id=deploy-456 -o jsonpath={.items[*].metadata.name}")
        echo ""
        ;;
      "get deployment d-scope-123-deploy-456 -n provider-namespace -o jsonpath"*)
        if [[ "$*" == *"readyReplicas"* ]]; then
          echo "5"
        else
          echo "3"
        fi
        ;;
      "scale deployment"*)
        return 0
        ;;
      "rollout status"*)
        return 0
        ;;
      *)
        return 0
        ;;
    esac
  }
  export -f kubectl

  run bash "$BATS_TEST_DIRNAME/../set_desired_instance_count"

  [ "$status" -eq 0 ]
  assert_contains "$output" "📋 Namespace: provider-namespace"
}

@test "set_desired_instance_count: falls back to default namespace" {
  export CONTEXT=$(echo "$CONTEXT" | jq 'del(.providers["container-orchestration"].cluster.namespace)')

  kubectl() {
    case "$*" in
      "get deployment -n default-namespace -l deployment_id=deploy-456 -o jsonpath={.items[*].metadata.name}")
        echo "d-scope-123-deploy-456"
        ;;
      "get hpa -n default-namespace -l deployment_id=deploy-456 -o jsonpath={.items[*].metadata.name}")
        echo ""
        ;;
      *"-n default-namespace"*)
        case "$*" in
          "get deployment"*"-o jsonpath"*)
            if [[ "$*" == *"readyReplicas"* ]]; then
              echo "5"
            else
              echo "3"
            fi
            ;;
          *)
            return 0
            ;;
        esac
        ;;
      *)
        return 0
        ;;
    esac
  }
  export -f kubectl

  run bash "$BATS_TEST_DIRNAME/../set_desired_instance_count"

  [ "$status" -eq 0 ]
  assert_contains "$output" "📋 Namespace: default-namespace"
}

# =============================================================================
# Namespace resolution - must match scope/build_context, or the action looks
# for the scope's objects in a namespace the deployment never wrote to
# =============================================================================
@test "set_desired_instance_count: the scope-configurations namespace wins over container-orchestration" {
  export CONTEXT=$(echo "$CONTEXT" | jq '.providers["scope-configurations"] = {cluster: {namespace: "from-scope-config"}}')
  export KUBECTL_ARGS_FILE="$(mktemp)"
  kubectl() { printf '%s\n' "$*" >> "$KUBECTL_ARGS_FILE"; return 1; }
  export -f kubectl

  run bash "$BATS_TEST_DIRNAME/../set_desired_instance_count"

  grep -qE -- '(^| )-n from-scope-config( |$)' "$KUBECTL_ARGS_FILE"
  ! grep -qE -- '(^| )-n provider-namespace( |$)' "$KUBECTL_ARGS_FILE" || false
}

@test "set_desired_instance_count: honors NAMESPACE_OVERRIDE when no provider sets a namespace" {
  export CONTEXT=$(echo "$CONTEXT" | jq 'del(.providers)')
  export NAMESPACE_OVERRIDE="from-channel"
  export KUBECTL_ARGS_FILE="$(mktemp)"
  kubectl() { printf '%s\n' "$*" >> "$KUBECTL_ARGS_FILE"; return 1; }
  export -f kubectl

  run bash "$BATS_TEST_DIRNAME/../set_desired_instance_count"

  grep -qE -- '(^| )-n from-channel( |$)' "$KUBECTL_ARGS_FILE"
}
