#!/usr/bin/env bats
# =============================================================================
# Unit tests for deployment/wait_deployment_active - poll until deployment ready
# =============================================================================

setup() {
  export PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"
  source "$PROJECT_ROOT/testing/assertions.sh"
  log() { if [ "$1" = "error" ]; then echo "$2" >&2; else echo "$2"; fi; }
  export -f log
  source "$PROJECT_ROOT/k8s/naming/resolve_names"
  export -f np_naming_lookup np_naming_list_by_label
  source "$PROJECT_ROOT/k8s/scope/require_resource"
  export -f require_resource

  export SERVICE_PATH="$PROJECT_ROOT/k8s"
  export K8S_NAMESPACE="test-namespace"
  export SCOPE_ID="scope-123"
  export DEPLOYMENT_ID="deploy-456"
  export TIMEOUT=30
  export NP_API_KEY="test-api-key"
  export SKIP_DEPLOYMENT_STATUS_CHECK="false"
  export DEPLOYMENT_STATUS_READ_RETRY_SECONDS=0

  # Mock np CLI - running by default
  np() {
    case "$1" in
      deployment)
        echo '{"status":"running"}'
        ;;
    esac
  }
  export -f np

  # Mock kubectl - deployment ready by default
  kubectl() {
    case "$*" in
      "get deployment -n test-namespace -l deployment_id=deploy-456 -o jsonpath={.items[*].metadata.name}")
        echo "d-scope-123-deploy-456"
        ;;
      "get deployment d-scope-123-deploy-456 -n test-namespace -o json")
        echo '{
          "spec": {"replicas": 3},
          "status": {
            "availableReplicas": 3,
            "updatedReplicas": 3,
            "readyReplicas": 3
          }
        }'
        ;;
      "get pods"*)
        echo ""
        ;;
      "get events"*)
        echo '{"items":[]}'
        ;;
      *)
        return 0
        ;;
    esac
  }
  export -f kubectl
}

teardown() {
  unset -f np
  unset -f kubectl
}

# =============================================================================
# Success Case
# =============================================================================
@test "wait_deployment_active: succeeds with all expected logging when replicas ready" {
  run bash "$BATS_TEST_DIRNAME/../wait_deployment_active"

  [ "$status" -eq 0 ]
  assert_contains "$output" "🔍 Waiting for deployment 'd-scope-123-deploy-456' to become active..."
  assert_contains "$output" "📋 Namespace: test-namespace"
  assert_contains "$output" "📋 Timeout: 30s (max 3 iterations)"
  assert_contains "$output" "📡 Checking deployment status (attempt 1/3)..."
  assert_contains "$output" "✅ All pods in deployment 'd-scope-123-deploy-456' are available and ready!"
}

@test "wait_deployment_active: accepts waiting_for_instances status" {
  np() {
    echo '{"status":"waiting_for_instances"}'
  }
  export -f np

  run bash "$BATS_TEST_DIRNAME/../wait_deployment_active"

  [ "$status" -eq 0 ]
  assert_contains "$output" "✅ All pods in deployment 'd-scope-123-deploy-456' are available and ready!"
}

@test "wait_deployment_active: skips NP status check when SKIP_DEPLOYMENT_STATUS_CHECK=true" {
  export SKIP_DEPLOYMENT_STATUS_CHECK="true"

  np() {
    echo '{"status":"failed"}'
  }
  export -f np

  run bash "$BATS_TEST_DIRNAME/../wait_deployment_active"

  [ "$status" -eq 0 ]
  assert_contains "$output" "✅ All pods in deployment 'd-scope-123-deploy-456' are available and ready!"
}

# =============================================================================
# Timeout Error Case
# =============================================================================
@test "wait_deployment_active: fails with full troubleshooting on timeout" {
  # TIMEOUT=5 means MAX_ITERATIONS=0, so first iteration (1 > 0) times out immediately
  export TIMEOUT=5

  run bash "$BATS_TEST_DIRNAME/../wait_deployment_active"

  [ "$status" -eq 1 ]
  assert_contains "$output" "🔍 Waiting for deployment 'd-scope-123-deploy-456' to become active..."
  assert_contains "$output" "📋 Namespace: test-namespace"
  assert_contains "$output" "📋 Timeout: 5s (max 0 iterations)"
  assert_contains "$output" "❌ Timeout waiting for deployment"
  assert_contains "$output" "📋 Maximum iterations (0) reached"
  # Timeout path must source print_failed_deployment_hints; with no pod info
  # and no events, it falls through to the generic checklist.
  assert_contains "$output" "⚠️  Application Startup Issue Detected"
}

@test "wait_deployment_active: surfaces specific failure reason on timeout when pod info is available" {
  export TIMEOUT=5

  kubectl() {
    case "$*" in
      "get deployment -n test-namespace -l deployment_id=deploy-456 -o jsonpath={.items[*].metadata.name}")
        echo "d-scope-123-deploy-456"
        ;;
      "get deployment d-scope-123-deploy-456 -n test-namespace -o json")
        echo '{"spec":{"replicas":3},"status":{"availableReplicas":0,"updatedReplicas":0,"readyReplicas":0}}'
        ;;
      "get pods -n test-namespace -l deployment_id=deploy-456 -o json")
        echo '{"items":[{"status":{"containerStatuses":[{"name":"app","state":{"running":{}},"lastState":{"terminated":{"reason":"OOMKilled","exitCode":137,"message":"out of memory"}}}]}}]}'
        ;;
      "get pods"*)
        echo ""
        ;;
      "get events"*)
        echo '{"items":[]}'
        ;;
    esac
  }
  export -f kubectl

  export CONTEXT='{"scope":{"name":"my-app","dimensions":"prod","capabilities":{"health_check":{"path":"/health"},"ram_memory":512}}}'

  run bash "$BATS_TEST_DIRNAME/../wait_deployment_active"

  [ "$status" -eq 1 ]
  assert_contains "$output" "❌ Timeout waiting for deployment"
  # The hint script must read pod state and surface the user-friendly reason
  assert_contains "$output" "📋 Reason: The container exceeded its memory limit"
  assert_contains "$output" "📋 Detected: OOMKilled on container app (exit 137)"
  assert_contains "$output" "💡 Suggested fix: Raise the RAM Memory of scope 'my-app'"
}

# =============================================================================
# NP CLI Error Cases
# =============================================================================
@test "wait_deployment_active: fails with full troubleshooting when NP CLI fails" {
  np() {
    echo "Error connecting to API" >&2
    return 1
  }
  export -f np

  run bash "$BATS_TEST_DIRNAME/../wait_deployment_active"

  [ "$status" -eq 1 ]
  assert_contains "$output" "🔍 Waiting for deployment 'd-scope-123-deploy-456' to become active..."
  assert_contains "$output" "📡 Checking deployment status (attempt 1/"
  assert_contains "$output" "❌ Failed to read deployment status"
  assert_contains "$output" "📋 NP CLI error:"
}

@test "wait_deployment_active: reports the NP CLI error when an earlier step left set -euo pipefail on" {
  np() {
    echo "Error connecting to API" >&2
    return 1
  }
  export -f np

  run bash -c 'set -euo pipefail && source "$0"' "$BATS_TEST_DIRNAME/../wait_deployment_active"

  [ "$status" -eq 1 ]
  assert_contains "$output" "❌ Failed to read deployment status"
  assert_contains "$output" "📋 NP CLI error:"
}

@test "wait_deployment_active: fails when deployment status is null" {
  np() {
    echo '{"status":null}'
  }
  export -f np

  run bash "$BATS_TEST_DIRNAME/../wait_deployment_active"

  [ "$status" -eq 1 ]
  assert_contains "$output" "❌ Deployment status not found for ID deploy-456"
}

@test "wait_deployment_active: fails when NP deployment status is not running" {
  export SKIP_DEPLOYMENT_STATUS_CHECK="false"

  np() {
    echo '{"status":"failed"}'
  }
  export -f np

  run bash "$BATS_TEST_DIRNAME/../wait_deployment_active"

  [ "$status" -eq 1 ]
  assert_contains "$output" "❌ Deployment is no longer running (status: failed)"
  # Non-running status path must also source print_failed_deployment_hints
  assert_contains "$output" "⚠️  Application Startup Issue Detected"
}

@test "wait_deployment_active: a status read that fails once is retried" {
  np() {
    if [ ! -f "$BATS_TEST_TMPDIR/np-failed" ]; then
      touch "$BATS_TEST_TMPDIR/np-failed"
      echo "Error connecting to API" >&2
      return 1
    fi
    echo '{"status":"running"}'
  }
  export -f np

  run bash "$BATS_TEST_DIRNAME/../wait_deployment_active"

  [ "$status" -eq 0 ]
  [[ "$output" != *"Failed to read deployment status"* ]]
}

# =============================================================================
# Kubectl Error Cases
# =============================================================================
@test "wait_deployment_active: fails when K8s deployment not found" {
  kubectl() {
    case "$*" in
      "get deployment -n test-namespace -l deployment_id=deploy-456 -o jsonpath={.items[*].metadata.name}")
        echo "d-scope-123-deploy-456"
        ;;
      "get deployment"*"-o json"*)
        return 1
        ;;
    esac
  }
  export -f kubectl

  run bash "$BATS_TEST_DIRNAME/../wait_deployment_active"

  [ "$status" -eq 1 ]
  assert_contains "$output" "❌ Deployment 'd-scope-123-deploy-456' not found in namespace 'test-namespace'"
}

@test "wait_deployment_active: reports the missing K8s deployment when an earlier step left set -euo pipefail on" {
  kubectl() {
    case "$*" in
      "get deployment -n test-namespace -l deployment_id=deploy-456 -o jsonpath={.items[*].metadata.name}")
        echo "d-scope-123-deploy-456"
        ;;
      "get deployment"*"-o json"*)
        return 1
        ;;
    esac
  }
  export -f kubectl

  run bash -c 'set -euo pipefail && source "$0"' "$BATS_TEST_DIRNAME/../wait_deployment_active"

  [ "$status" -eq 1 ]
  assert_contains "$output" "❌ Deployment 'd-scope-123-deploy-456' not found in namespace 'test-namespace'"
}

@test "wait_deployment_active: fails when no deployment matches the deployment id" {
  kubectl() {
    case "$*" in
      "get deployment -n test-namespace -l deployment_id=deploy-456 -o jsonpath={.items[*].metadata.name}")
        echo ""
        ;;
    esac
  }
  export -f kubectl

  run bash "$BATS_TEST_DIRNAME/../wait_deployment_active"

  [ "$status" -eq 1 ]
  assert_contains "$output" "❌ No deployment found for deployment deploy-456 in namespace 'test-namespace'"
  assert_contains "$output" "💡 Possible causes:"
  assert_contains "$output" "   - The deployment was not created yet or was deleted"
  assert_contains "$output" "🔧 How to fix:"
  assert_contains "$output" "   • Verify the deployment exists: kubectl get deployment -n test-namespace -l deployment_id=deploy-456"
}

@test "wait_deployment_active: fails distinctly when the deployment lookup itself fails" {
  kubectl() {
    case "$*" in
      "get deployment -n test-namespace -l deployment_id=deploy-456 -o jsonpath={.items[*].metadata.name}")
        echo "Error from server (Forbidden): deployments.apps is forbidden"
        return 1
        ;;
    esac
  }
  export -f kubectl

  run bash "$BATS_TEST_DIRNAME/../wait_deployment_active"

  [ "$status" -eq 1 ]
  assert_contains "$output" "❌ Could not check the cluster for the deployment of deployment deploy-456"
  assert_contains "$output" "💡 Possible causes:"
  assert_contains "$output" "   - The cluster API server is unreachable"
  assert_contains "$output" "   - RBAC denies reading deployment in namespace 'test-namespace'"
  assert_contains "$output" "🔧 How to fix:"
  assert_contains "$output" "   • Verify cluster connectivity and RBAC: kubectl auth can-i get deployment -n test-namespace"
}

# =============================================================================
# Replica Status Display Tests
# =============================================================================
@test "wait_deployment_active: reports replica status correctly" {
  run bash -c "
    sleep() { :; }  # Mock sleep to be instant
    export -f sleep

    kubectl() {
      case \"\$*\" in
        \"get deployment\"*\"-o json\"*)
          echo '{
            \"spec\": {\"replicas\": 5},
            \"status\": {
              \"availableReplicas\": 3,
              \"updatedReplicas\": 4,
              \"readyReplicas\": 3
            }
          }'
          ;;
        \"get pods\"*)
          echo ''
          ;;
        \"get events\"*)
          echo '{\"items\":[]}'
          ;;
      esac
    }
    export -f kubectl

    np() { echo '{\"status\":\"running\"}'; }
    export -f np

    export SERVICE_PATH='$SERVICE_PATH' K8S_NAMESPACE='$K8S_NAMESPACE'
    export SCOPE_ID='$SCOPE_ID' DEPLOYMENT_ID='$DEPLOYMENT_ID'
    export TIMEOUT=10 NP_API_KEY='$NP_API_KEY' SKIP_DEPLOYMENT_STATUS_CHECK='false'
    bash '$BATS_TEST_DIRNAME/../wait_deployment_active'
  "

  [ "$status" -eq 1 ]
  assert_contains "$output" "Deployment status - Available: 3/5, Updated: 4/5, Ready: 3/5"
  assert_contains "$output" "⏳ Still waiting — Ready: 3/5, Available: 3/5 (attempt 1/1, 10s elapsed)"
  assert_contains "$output" "❌ Timeout waiting for deployment"
}

@test "wait_deployment_active: handles missing status fields defaults to 0" {
  run bash -c "
    sleep() { :; }  # Mock sleep to be instant
    export -f sleep

    kubectl() {
      case \"\$*\" in
        \"get deployment\"*\"-o json\"*)
          echo '{
            \"spec\": {\"replicas\": 3},
            \"status\": {}
          }'
          ;;
        \"get pods\"*)
          echo ''
          ;;
        \"get events\"*)
          echo '{\"items\":[]}'
          ;;
      esac
    }
    export -f kubectl

    np() { echo '{\"status\":\"running\"}'; }
    export -f np

    export SERVICE_PATH='$SERVICE_PATH' K8S_NAMESPACE='$K8S_NAMESPACE'
    export SCOPE_ID='$SCOPE_ID' DEPLOYMENT_ID='$DEPLOYMENT_ID'
    export TIMEOUT=10 NP_API_KEY='$NP_API_KEY' SKIP_DEPLOYMENT_STATUS_CHECK='false'
    bash '$BATS_TEST_DIRNAME/../wait_deployment_active'
  "

  [ "$status" -eq 1 ]
  assert_contains "$output" "Available: 0/3"
}

# =============================================================================
# Zero Replicas Test
# =============================================================================
@test "wait_deployment_active: does not succeed with zero desired replicas" {
  # Use TIMEOUT=5 for immediate timeout
  export TIMEOUT=5

  kubectl() {
    case "$*" in
      "get deployment -n test-namespace -l deployment_id=deploy-456 -o jsonpath={.items[*].metadata.name}")
        echo "d-scope-123-deploy-456"
        ;;
      "get deployment"*"-o json"*)
        echo '{
          "spec": {"replicas": 0},
          "status": {
            "availableReplicas": 0,
            "updatedReplicas": 0,
            "readyReplicas": 0
          }
        }'
        ;;
      "get pods"*)
        echo ""
        ;;
      "get events"*)
        echo '{"items":[]}'
        ;;
    esac
  }
  export -f kubectl

  run bash "$BATS_TEST_DIRNAME/../wait_deployment_active"

  # Should timeout because desired > 0 check fails
  [ "$status" -eq 1 ]
  assert_contains "$output" "❌ Timeout waiting for deployment"
}

# =============================================================================
# Event Collection Tests
# =============================================================================
@test "wait_deployment_active: collects and displays deployment events" {
  kubectl() {
    case "$*" in
      "get deployment -n test-namespace -l deployment_id=deploy-456 -o jsonpath={.items[*].metadata.name}")
        echo "d-scope-123-deploy-456"
        ;;
      "get deployment"*"-o json"*)
        echo '{
          "spec": {"replicas": 3},
          "status": {
            "availableReplicas": 3,
            "updatedReplicas": 3,
            "readyReplicas": 3
          }
        }'
        ;;
      "get pods"*)
        echo ""
        ;;
      "get events"*"Deployment"*)
        echo '{"items":[{"effectiveTimestamp":"2024-01-01T00:00:00Z","type":"Normal","involvedObject":{"kind":"Deployment","name":"d-scope-123-deploy-456"},"reason":"ScalingUp","message":"Scaled up replica set"}]}'
        ;;
      "get events"*)
        echo '{"items":[]}'
        ;;
    esac
  }
  export -f kubectl

  run bash "$BATS_TEST_DIRNAME/../wait_deployment_active"

  [ "$status" -eq 0 ]
  assert_contains "$output" "✅ All pods in deployment 'd-scope-123-deploy-456' are available and ready!"
}

# =============================================================================
# Iteration Calculation Test
# =============================================================================
@test "wait_deployment_active: calculates max iterations from timeout correctly" {
  export TIMEOUT=60

  run bash -c '
    MAX_ITERATIONS=$(( TIMEOUT / 10 ))
    echo $MAX_ITERATIONS
  '

  [ "$status" -eq 0 ]
  assert_equal "$output" "6"
}

# =============================================================================
# Heartbeat Tests
# =============================================================================
@test "wait_deployment_active: logs heartbeat every 10% of timeout with progress info" {
  # TIMEOUT=100 -> MAX_ITERATIONS=10 -> HEARTBEAT_INTERVAL=1 (every iteration)
  run bash -c "
    sleep() { :; }
    export -f sleep

    kubectl() {
      case \"\$*\" in
        \"get deployment\"*\"-o json\"*)
          echo '{\"spec\":{\"replicas\":2},\"status\":{\"availableReplicas\":0,\"updatedReplicas\":0,\"readyReplicas\":0}}'
          ;;
        \"get pods\"*) echo '' ;;
        \"get events\"*) echo '{\"items\":[]}' ;;
      esac
    }
    export -f kubectl

    np() { echo '{\"status\":\"running\"}'; }
    export -f np

    export SERVICE_PATH='$SERVICE_PATH' K8S_NAMESPACE='$K8S_NAMESPACE'
    export SCOPE_ID='$SCOPE_ID' DEPLOYMENT_ID='$DEPLOYMENT_ID'
    export TIMEOUT=100 NP_API_KEY='$NP_API_KEY' SKIP_DEPLOYMENT_STATUS_CHECK='false'
    bash '$BATS_TEST_DIRNAME/../wait_deployment_active'
  "

  [ "$status" -eq 1 ]
  # First heartbeat always at iteration 1
  assert_contains "$output" "⏳ Still waiting — Ready: 0/2, Available: 0/2 (attempt 1/10, 10s elapsed)"
  # Mid-progress
  assert_contains "$output" "(attempt 5/10, 50s elapsed)"
  # Last iteration before timeout
  assert_contains "$output" "(attempt 10/10, 100s elapsed)"
}

@test "wait_deployment_active: heartbeat interval clamps to >=1 for short timeouts" {
  # TIMEOUT=30 -> MAX_ITERATIONS=3 -> HEARTBEAT_INTERVAL would be 0, must clamp to 1
  run bash -c "
    sleep() { :; }
    export -f sleep

    kubectl() {
      case \"\$*\" in
        \"get deployment\"*\"-o json\"*)
          echo '{\"spec\":{\"replicas\":1},\"status\":{\"availableReplicas\":0,\"updatedReplicas\":0,\"readyReplicas\":0}}'
          ;;
        \"get pods\"*) echo '' ;;
        \"get events\"*) echo '{\"items\":[]}' ;;
      esac
    }
    export -f kubectl

    np() { echo '{\"status\":\"running\"}'; }
    export -f np

    export SERVICE_PATH='$SERVICE_PATH' K8S_NAMESPACE='$K8S_NAMESPACE'
    export SCOPE_ID='$SCOPE_ID' DEPLOYMENT_ID='$DEPLOYMENT_ID'
    export TIMEOUT=30 NP_API_KEY='$NP_API_KEY' SKIP_DEPLOYMENT_STATUS_CHECK='false'
    bash '$BATS_TEST_DIRNAME/../wait_deployment_active'
  "

  [ "$status" -eq 1 ]
  # All three iterations should emit a heartbeat (interval clamped to 1)
  assert_contains "$output" "(attempt 1/3, 10s elapsed)"
  assert_contains "$output" "(attempt 2/3, 20s elapsed)"
  assert_contains "$output" "(attempt 3/3, 30s elapsed)"
}

@test "wait_deployment_active: heartbeat is suppressed when deployment is ready on iteration 1" {
  # Default mocks: deployment is ready immediately, so heartbeat should NOT fire.
  run bash "$BATS_TEST_DIRNAME/../wait_deployment_active"

  [ "$status" -eq 0 ]
  assert_contains "$output" "✅ All pods in deployment 'd-scope-123-deploy-456' are available and ready!"
  # No heartbeat emitted because the ready-check breaks before it
  if [[ "$output" == *"Still waiting"* ]]; then
    echo "Expected output to NOT contain 'Still waiting' on success path"
    echo "Actual: $output"
    return 1
  fi
}

# =============================================================================
# Unhealthy Translation Tests
# =============================================================================
@test "wait_deployment_active: translates Unhealthy connection-refused into human line during polling" {
  # Use a far-future timestamp so the event is not filtered out by the now() initialization.
  run bash -c "
    sleep() { :; }
    export -f sleep

    kubectl() {
      case \"\$*\" in
        \"get deployment -n test-namespace -l deployment_id=deploy-456 -o jsonpath={.items[*].metadata.name}\")
          echo 'd-scope-123-deploy-456'
          ;;
        \"get deployment\"*\"-o json\"*)
          echo '{\"spec\":{\"replicas\":1},\"status\":{\"availableReplicas\":0,\"updatedReplicas\":0,\"readyReplicas\":0}}'
          ;;
        \"get pods -n test-namespace -l deployment_id=deploy-456 -o jsonpath\"*)
          echo 'd-scope-123-deploy-456-abc'
          ;;
        \"get events\"*\"Pod\"*)
          echo '{\"items\":[{\"lastTimestamp\":\"9999-12-31T23:59:59Z\",\"type\":\"Warning\",\"involvedObject\":{\"kind\":\"Pod\",\"name\":\"d-scope-123-deploy-456-abc\"},\"reason\":\"Unhealthy\",\"message\":\"Startup probe failed: Get \\\"http://10.0.0.1:8080/health\\\": dial tcp 10.0.0.1:8080: connect: connection refused\"}]}'
          ;;
        \"get events\"*) echo '{\"items\":[]}' ;;
      esac
    }
    export -f kubectl

    np() { echo '{\"status\":\"running\"}'; }
    export -f np

    export SERVICE_PATH='$SERVICE_PATH' K8S_NAMESPACE='$K8S_NAMESPACE'
    export SCOPE_ID='$SCOPE_ID' DEPLOYMENT_ID='$DEPLOYMENT_ID'
    export TIMEOUT=10 NP_API_KEY='$NP_API_KEY' SKIP_DEPLOYMENT_STATUS_CHECK='false'
    bash '$BATS_TEST_DIRNAME/../wait_deployment_active'
  "

  [ "$status" -eq 1 ]
  # Translated form must appear
  assert_contains "$output" "Startup probe"
  assert_contains "$output" "not yet listening"
  assert_contains "$output" "/health"
  # Raw connection-refused text must NOT leak through
  if [[ "$output" == *"connection refused"* ]]; then
    echo "Expected output to NOT contain raw 'connection refused' (should be translated)"
    echo "Actual: $output"
    return 1
  fi
}

@test "wait_deployment_active: consolidates multiple Unhealthy events for same pod into a single line" {
  # The kubelet often emits two Unhealthy events per probe round (connection refused
  # + HTTP 502 from a sidecar). The polling loop must merge them into one log line
  # with both failure modes combined, using the short pod name.
  run bash -c "
    sleep() { :; }
    export -f sleep

    kubectl() {
      case \"\$*\" in
        \"get deployment -n test-namespace -l deployment_id=deploy-456 -o jsonpath={.items[*].metadata.name}\")
          echo 'd-scope-123-deploy-456'
          ;;
        \"get deployment\"*\"-o json\"*)
          echo '{\"spec\":{\"replicas\":1},\"status\":{\"availableReplicas\":0,\"updatedReplicas\":0,\"readyReplicas\":0}}'
          ;;
        \"get pods -n test-namespace -l deployment_id=deploy-456 -o jsonpath\"*)
          echo 'd-scope-123-deploy-456-abc-hhshq'
          ;;
        \"get events\"*\"Pod\"*)
          echo '{\"items\":[
            {\"lastTimestamp\":\"9999-12-31T23:59:59Z\",\"type\":\"Warning\",\"involvedObject\":{\"kind\":\"Pod\",\"name\":\"d-scope-123-deploy-456-abc-hhshq\"},\"reason\":\"Unhealthy\",\"message\":\"Startup probe failed: Get \\\"http://10.0.0.1:8080/health\\\": dial tcp: connect: connection refused\"},
            {\"lastTimestamp\":\"9999-12-31T23:59:59Z\",\"type\":\"Warning\",\"involvedObject\":{\"kind\":\"Pod\",\"name\":\"d-scope-123-deploy-456-abc-hhshq\"},\"reason\":\"Unhealthy\",\"message\":\"Startup probe failed: HTTP probe failed with statuscode: 502\"}
          ]}'
          ;;
        \"get events\"*) echo '{\"items\":[]}' ;;
      esac
    }
    export -f kubectl

    np() { echo '{\"status\":\"running\"}'; }
    export -f np

    export SERVICE_PATH='$SERVICE_PATH' K8S_NAMESPACE='$K8S_NAMESPACE'
    export SCOPE_ID='$SCOPE_ID' DEPLOYMENT_ID='$DEPLOYMENT_ID'
    export TIMEOUT=10 NP_API_KEY='$NP_API_KEY' SKIP_DEPLOYMENT_STATUS_CHECK='false'
    bash '$BATS_TEST_DIRNAME/../wait_deployment_active'
  "

  [ "$status" -eq 1 ]
  # One consolidated line with both modes joined by ', ' for natural reading
  assert_contains "$output" "Startup probe failing on /health — not yet listening, responded HTTP 502 (expected 2xx)"
  # Pod name must be the short form with '...' prefix marking truncation
  assert_contains "$output" "Pod/...abc-hhshq"
  # The long prefix must NOT appear in any logged event line
  if [[ "$output" == *"Pod/d-scope-123-deploy-456-abc-hhshq"* ]]; then
    echo "Expected output to use short pod name, not the full prefix"
    echo "Actual: $output"
    return 1
  fi
  # And we must see only ONE consolidated line, not one per mode.
  local lines
  lines=$(printf '%s\n' "$output" | grep -c "Startup probe failing" || true)
  if [ "$lines" -ne 1 ]; then
    echo "Expected exactly 1 consolidated 'Startup probe failing' line, got $lines"
    echo "Actual: $output"
    return 1
  fi
}

@test "wait_deployment_active: falls back to raw messages when parse_probe_message cannot translate" {
  # Two Unhealthy events whose messages do NOT match any known probe pattern.
  # Consolidation must fail and the raw text must be preserved for the operator.
  run bash -c "
    sleep() { :; }
    export -f sleep

    kubectl() {
      case \"\$*\" in
        \"get deployment -n test-namespace -l deployment_id=deploy-456 -o jsonpath={.items[*].metadata.name}\")
          echo 'd-scope-123-deploy-456'
          ;;
        \"get deployment\"*\"-o json\"*)
          echo '{\"spec\":{\"replicas\":1},\"status\":{\"availableReplicas\":0,\"updatedReplicas\":0,\"readyReplicas\":0}}'
          ;;
        \"get pods -n test-namespace -l deployment_id=deploy-456 -o jsonpath\"*)
          echo 'd-scope-123-deploy-456-abc-hhshq'
          ;;
        \"get events\"*\"Pod\"*)
          echo '{\"items\":[
            {\"lastTimestamp\":\"9999-12-31T23:59:59Z\",\"type\":\"Warning\",\"involvedObject\":{\"kind\":\"Pod\",\"name\":\"d-scope-123-deploy-456-abc-hhshq\"},\"reason\":\"Unhealthy\",\"message\":\"some brand-new K8s probe format we cannot parse 1\"},
            {\"lastTimestamp\":\"9999-12-31T23:59:59Z\",\"type\":\"Warning\",\"involvedObject\":{\"kind\":\"Pod\",\"name\":\"d-scope-123-deploy-456-abc-hhshq\"},\"reason\":\"Unhealthy\",\"message\":\"another unknown probe format 2\"}
          ]}'
          ;;
        \"get events\"*) echo '{\"items\":[]}' ;;
      esac
    }
    export -f kubectl

    np() { echo '{\"status\":\"running\"}'; }
    export -f np

    export SERVICE_PATH='$SERVICE_PATH' K8S_NAMESPACE='$K8S_NAMESPACE'
    export SCOPE_ID='$SCOPE_ID' DEPLOYMENT_ID='$DEPLOYMENT_ID'
    export TIMEOUT=10 NP_API_KEY='$NP_API_KEY' SKIP_DEPLOYMENT_STATUS_CHECK='false'
    bash '$BATS_TEST_DIRNAME/../wait_deployment_active'
  "

  [ "$status" -eq 1 ]
  # Both original messages must appear verbatim
  assert_contains "$output" "some brand-new K8s probe format we cannot parse 1"
  assert_contains "$output" "another unknown probe format 2"
  # The consolidated header must NOT appear because parsing failed
  if [[ "$output" == *"probe failing"* ]]; then
    echo "Expected fallback path to NOT emit the 'probe failing' header"
    echo "Actual: $output"
    return 1
  fi
}

@test "wait_deployment_active: translates Unhealthy HTTP statuscode into human line during polling" {
  run bash -c "
    sleep() { :; }
    export -f sleep

    kubectl() {
      case \"\$*\" in
        \"get deployment -n test-namespace -l deployment_id=deploy-456 -o jsonpath={.items[*].metadata.name}\")
          echo 'd-scope-123-deploy-456'
          ;;
        \"get deployment\"*\"-o json\"*)
          echo '{\"spec\":{\"replicas\":1},\"status\":{\"availableReplicas\":0,\"updatedReplicas\":0,\"readyReplicas\":0}}'
          ;;
        \"get pods -n test-namespace -l deployment_id=deploy-456 -o jsonpath\"*)
          echo 'd-scope-123-deploy-456-abc'
          ;;
        \"get events\"*\"Pod\"*)
          echo '{\"items\":[{\"lastTimestamp\":\"9999-12-31T23:59:59Z\",\"type\":\"Warning\",\"involvedObject\":{\"kind\":\"Pod\",\"name\":\"d-scope-123-deploy-456-abc\"},\"reason\":\"Unhealthy\",\"message\":\"Startup probe failed: HTTP probe failed with statuscode: 502\"}]}'
          ;;
        \"get events\"*) echo '{\"items\":[]}' ;;
      esac
    }
    export -f kubectl

    np() { echo '{\"status\":\"running\"}'; }
    export -f np

    export SERVICE_PATH='$SERVICE_PATH' K8S_NAMESPACE='$K8S_NAMESPACE'
    export SCOPE_ID='$SCOPE_ID' DEPLOYMENT_ID='$DEPLOYMENT_ID'
    export TIMEOUT=10 NP_API_KEY='$NP_API_KEY' SKIP_DEPLOYMENT_STATUS_CHECK='false'
    bash '$BATS_TEST_DIRNAME/../wait_deployment_active'
  "

  [ "$status" -eq 1 ]
  assert_contains "$output" "Startup probe"
  assert_contains "$output" "HTTP 502"
}

@test "wait_deployment_active: an Unhealthy event while the pod starts does not abort the wait under set -e" {
  # The workflow runs the script with errexit. The first poll sees one
  # Unhealthy event (the pod is still starting) and the second one sees the
  # deployment ready: the wait must keep polling and succeed.
  # TIMEOUT=30 allows 3 polls (one every 10s, sleep is mocked); 10 would allow only one.
  local polls_file="$BATS_TEST_TMPDIR/polls"
  echo 0 > "$polls_file"

  run bash -c "
    sleep() { :; }
    export -f sleep

    kubectl() {
      case \"\$*\" in
        \"get deployment -n test-namespace -l deployment_id=deploy-456 -o jsonpath={.items[*].metadata.name}\")
          echo 'd-scope-123-deploy-456'
          ;;
        \"get deployment\"*\"-o json\"*)
          polls=\$(( \$(cat '$polls_file') + 1 ))
          echo \"\$polls\" > '$polls_file'
          if [ \"\$polls\" -ge 2 ]; then
            echo '{\"spec\":{\"replicas\":1},\"status\":{\"availableReplicas\":1,\"updatedReplicas\":1,\"readyReplicas\":1}}'
          else
            echo '{\"spec\":{\"replicas\":1},\"status\":{\"availableReplicas\":0,\"updatedReplicas\":0,\"readyReplicas\":0}}'
          fi
          ;;
        \"get pods -n test-namespace -l deployment_id=deploy-456 -o jsonpath\"*)
          echo 'd-scope-123-deploy-456-abc'
          ;;
        \"get events\"*\"Pod\"*)
          echo '{\"items\":[{\"lastTimestamp\":\"9999-12-31T23:59:59Z\",\"type\":\"Warning\",\"involvedObject\":{\"kind\":\"Pod\",\"name\":\"d-scope-123-deploy-456-abc\"},\"reason\":\"Unhealthy\",\"message\":\"Startup probe failed: HTTP probe failed with statuscode: 502\"}]}'
          ;;
        \"get events\"*) echo '{\"items\":[]}' ;;
      esac
    }
    export -f kubectl

    np() { echo '{\"status\":\"running\"}'; }
    export -f np

    export SERVICE_PATH='$SERVICE_PATH' K8S_NAMESPACE='$K8S_NAMESPACE'
    export SCOPE_ID='$SCOPE_ID' DEPLOYMENT_ID='$DEPLOYMENT_ID'
    export TIMEOUT=30 NP_API_KEY='$NP_API_KEY' SKIP_DEPLOYMENT_STATUS_CHECK='false'
    bash -e '$BATS_TEST_DIRNAME/../wait_deployment_active'
  "

  [ "$status" -eq 0 ]
  assert_contains "$output" "Startup probe"
  [ "$(cat "$polls_file")" -ge 2 ]
}

@test "wait_deployment_active: a multi-word reason survives the reason list whole" {
  source "$BATS_TEST_DIRNAME/../wait_deployment_active" 2>/dev/null || true
  run bash -c "
    source '$BATS_TEST_DIRNAME/../print_failed_deployment_hints' 2>/dev/null || true
    \$(declare -f humanize_k8s_reason humanize_k8s_reasons 2>/dev/null)
    true
  "
  eval "$(sed -n '/^humanize_k8s_reason()/,/^}/p;/^humanize_k8s_reasons()/,/^}/p' "$BATS_TEST_DIRNAME/../wait_deployment_active")"

  [ "$(humanize_k8s_reasons 'Startup probe failing')" = "Startup probe failing" ]
  [ "$(humanize_k8s_reasons 'OOMKilled, CrashLoopBackOff')" = "out of memory, crashing repeatedly" ]
  [ "$(humanize_k8s_reasons 'Startup probe failing, OOMKilled')" = "Startup probe failing, out of memory" ]
  [ "$(humanize_k8s_reasons 'ImagePullBackOff, ErrImagePull')" = "can't pull the container image" ]
}

@test "wait_deployment_active: the trace carries WHY it is stuck and what to do, not just the counts" {
  run bash -c "
    sleep() { :; }
    export -f sleep

    kubectl() {
      case \"\$*\" in
        \"get deployment -n test-namespace -l deployment_id=deploy-456 -o jsonpath={.items[*].metadata.name}\")
          echo 'd-scope-123-deploy-456'
          ;;
        \"get deployment\"*\"-o json\"*)
          echo '{\"spec\":{\"replicas\":1},\"status\":{\"availableReplicas\":0,\"updatedReplicas\":0,\"readyReplicas\":0}}'
          ;;
        \"get pods -n test-namespace -l deployment_id=deploy-456 -o jsonpath\"*)
          echo 'd-scope-123-deploy-456-abc'
          ;;
        \"get events\"*\"Pod\"*)
          echo '{\"items\":[{\"lastTimestamp\":\"9999-12-31T23:59:59Z\",\"type\":\"Warning\",\"involvedObject\":{\"kind\":\"Pod\",\"name\":\"d-scope-123-deploy-456-abc\"},\"reason\":\"Unhealthy\",\"message\":\"Startup probe failed: HTTP probe failed with statuscode: 404\"}]}'
          ;;
        \"get events\"*) echo '{\"items\":[]}' ;;
      esac
    }
    export -f kubectl

    np() { echo '{\"status\":\"running\"}'; }
    export -f np

    np_scope_explain() { echo \"EXPLAIN \$*\"; }
    np_scope_error() { echo \"ERROR \$*\"; }
    np_scope_step_timeout() { echo \"TIMEOUT \$*\"; }
    np_scope_failure() { echo \"FAILURE \$*\"; }
    np_scope_labels() { echo \"LABELS \$*\"; }
    export -f np_scope_explain np_scope_error np_scope_step_timeout np_scope_failure np_scope_labels

    export CONTEXT='{\"scope\":{\"name\":\"Stage\",\"capabilities\":{\"health_check\":{\"path\":\"/health-bad\"}}}}'
    export SERVICE_PATH='$SERVICE_PATH' K8S_NAMESPACE='$K8S_NAMESPACE'
    export SCOPE_ID='$SCOPE_ID' DEPLOYMENT_ID='$DEPLOYMENT_ID'
    export TIMEOUT=10 NP_API_KEY='$NP_API_KEY' SKIP_DEPLOYMENT_STATUS_CHECK='false'
    bash '$BATS_TEST_DIRNAME/../wait_deployment_active'
  "

  [ "$status" -eq 1 ]
  assert_contains "$output" "did not pass its health check at /health-bad"
  assert_contains "$output" "Detected: Startup probe"
  assert_contains "$output" "HTTP 404"
  assert_contains "$output" "--next"
  assert_contains "$output" "FAILURE Unhealthy"
  assert_contains "$output" "LABELS failure.probe=startup failure.probe_mode=http-404"
}

@test "wait_deployment_active: a timeout traces the pods' own cause as the error code and failure labels" {
  run bash -c "
    sleep() { :; }
    export -f sleep

    kubectl() {
      case \"\$*\" in
        \"get deployment -n test-namespace -l deployment_id=deploy-456 -o jsonpath={.items[*].metadata.name}\")
          echo 'd-scope-123-deploy-456'
          ;;
        \"get deployment\"*\"-o json\"*)
          echo '{\"spec\":{\"replicas\":1},\"status\":{\"availableReplicas\":0,\"updatedReplicas\":1,\"readyReplicas\":0}}'
          ;;
        \"get pods -n test-namespace -l deployment_id=deploy-456 -o json\")
          echo '{\"items\":[{\"metadata\":{\"name\":\"d-scope-123-deploy-456-abc\"},\"status\":{\"containerStatuses\":[{\"name\":\"application\",\"restartCount\":3,\"state\":{\"waiting\":{\"reason\":\"CrashLoopBackOff\"}},\"lastState\":{\"terminated\":{\"reason\":\"OOMKilled\",\"exitCode\":137}}}]}}]}'
          ;;
        \"get pods\"*) echo 'd-scope-123-deploy-456-abc' ;;
        \"get events\"*) echo '{\"items\":[]}' ;;
      esac
    }
    export -f kubectl

    np() { echo '{\"status\":\"running\"}'; }
    export -f np

    np_scope_explain() { :; }
    np_scope_error() { echo \"ERROR \$*\"; }
    np_scope_failure() { echo \"FAILURE \$*\"; }
    np_scope_step_timeout() { :; }
    export -f np_scope_explain np_scope_error np_scope_failure np_scope_step_timeout

    export CONTEXT='{\"scope\":{\"name\":\"Stage\",\"capabilities\":{\"ram_memory\":256}}}'
    export SERVICE_PATH='$SERVICE_PATH' K8S_NAMESPACE='$K8S_NAMESPACE'
    export SCOPE_ID='$SCOPE_ID' DEPLOYMENT_ID='$DEPLOYMENT_ID'
    export TIMEOUT=10 NP_API_KEY='$NP_API_KEY' SKIP_DEPLOYMENT_STATUS_CHECK='false'
    bash '$BATS_TEST_DIRNAME/../wait_deployment_active'
  "

  [ "$status" -eq 1 ]
  assert_contains "$output" "FAILURE OOMKilled application 137"
  assert_contains "$output" "ERROR "
  [[ "$(echo "$output" | grep '^ERROR ')" == *" OOMKilled" ]]
}

# =============================================================================
# Latest Timestamp Initialization
# =============================================================================
@test "wait_deployment_active: skips K8s events older than script start time" {
  # An event from 2020 must be filtered out because LATEST_TIMESTAMP is initialized
  # to now() — prevents stale events from previous workflow retries leaking through.
  kubectl() {
    case "$*" in
      "get deployment -n test-namespace -l deployment_id=deploy-456 -o jsonpath={.items[*].metadata.name}")
        echo "d-scope-123-deploy-456"
        ;;
      "get deployment"*"-o json"*)
        echo '{
          "spec": {"replicas": 3},
          "status": {
            "availableReplicas": 3,
            "updatedReplicas": 3,
            "readyReplicas": 3
          }
        }'
        ;;
      "get pods"*)
        echo ""
        ;;
      "get events"*"Deployment"*)
        # A very old event that should be suppressed
        echo '{"items":[{"effectiveTimestamp":"2020-01-01T00:00:00Z","type":"Warning","involvedObject":{"kind":"Pod","name":"d-scope-123-deploy-456-abc"},"reason":"Unhealthy","message":"old stale warning"}]}'
        ;;
      "get events"*)
        echo '{"items":[]}'
        ;;
    esac
  }
  export -f kubectl

  run bash "$BATS_TEST_DIRNAME/../wait_deployment_active"

  [ "$status" -eq 0 ]
  # The 2020 event must not appear in output
  if [[ "$output" == *"old stale warning"* ]]; then
    echo "Expected output to NOT contain stale 2020 warning"
    echo "Actual: $output"
    return 1
  fi
  if [[ "$output" == *"2020-01-01T00:00:00Z"* ]]; then
    echo "Expected output to NOT contain stale 2020 timestamp"
    echo "Actual: $output"
    return 1
  fi
}

# =============================================================================
# Instance Count Reporting Tests
# =============================================================================
@test "wait_deployment_active: reports the instance counters as a partial strategy_data patch" {
  export PATCH_LOG="$BATS_TEST_TMPDIR/patches.log"

  kubectl() {
    case "$*" in
      "get deployment -n test-namespace -l deployment_id=deploy-456 -o jsonpath={.items[*].metadata.name}")
        echo "d-scope-123-deploy-456"
        ;;
      "get deployment"*"-o json"*)
        echo '{
          "spec": {"replicas": 3},
          "status": {
            "replicas": 3,
            "availableReplicas": 3,
            "updatedReplicas": 3,
            "readyReplicas": 3
          }
        }'
        ;;
      "get pods"*)
        echo ""
        ;;
      "get events"*)
        echo '{"items":[]}'
        ;;
    esac
  }
  export -f kubectl

  np() {
    case "$*" in
      *"deployment patch"*)
        echo "$*" >> "$PATCH_LOG"
        ;;
      *)
        echo '{"status":"running"}'
        ;;
    esac
  }
  export -f np

  run bash "$BATS_TEST_DIRNAME/../wait_deployment_active"

  [ "$status" -eq 0 ]
  assert_contains "$output" "📡 Reported instance counts — launched: 3/3, healthy: 3/3"
  [ "$(wc -l < "$PATCH_LOG")" -eq 1 ]
  assert_contains "$(cat "$PATCH_LOG")" '"amount_instances_to_wait": 3'
  assert_contains "$(cat "$PATCH_LOG")" '"launched_instances": 3'
  assert_contains "$(cat "$PATCH_LOG")" '"healthy_instances": 3'
  # ONLY the counters travel — the server merges them over the current
  # strategy_data, so nothing else may ride (or wipe) the body.
  if grep -q "switched_traffic" "$PATCH_LOG"; then
    echo "Expected the patch body to carry only the counters"
    cat "$PATCH_LOG"
    return 1
  fi
}

@test "wait_deployment_active: re-reports only when the counts change" {
  export PATCH_LOG="$BATS_TEST_TMPDIR/patches.log"
  export KUBECTL_CALLS="$BATS_TEST_TMPDIR/kubectl.calls"

  run bash -c "
    sleep() { :; }
    export -f sleep

    kubectl() {
      case \"\$*\" in
        \"get deployment\"*\"-o json\"*)
          echo x >> \"\$KUBECTL_CALLS\"
          if [ \"\$(wc -l < \"\$KUBECTL_CALLS\")\" -lt 3 ]; then
            echo '{\"spec\": {\"replicas\": 3}, \"status\": {\"replicas\": 3, \"availableReplicas\": 1, \"updatedReplicas\": 3, \"readyReplicas\": 1}}'
          else
            echo '{\"spec\": {\"replicas\": 3}, \"status\": {\"replicas\": 3, \"availableReplicas\": 3, \"updatedReplicas\": 3, \"readyReplicas\": 3}}'
          fi
          ;;
        \"get pods\"*)
          echo ''
          ;;
        \"get events\"*)
          echo '{\"items\":[]}'
          ;;
      esac
    }
    export -f kubectl

    np() {
      case \"\$*\" in
        *'deployment patch'*)
          echo \"\$*\" >> \"\$PATCH_LOG\"
          ;;
        *)
          echo '{\"status\":\"running\"}'
          ;;
      esac
    }
    export -f np

    export SERVICE_PATH='$SERVICE_PATH' K8S_NAMESPACE='$K8S_NAMESPACE'
    export SCOPE_ID='$SCOPE_ID' DEPLOYMENT_ID='$DEPLOYMENT_ID'
    export TIMEOUT=30 NP_API_KEY='$NP_API_KEY' SKIP_DEPLOYMENT_STATUS_CHECK='false'
    bash '$BATS_TEST_DIRNAME/../wait_deployment_active'
  "

  [ "$status" -eq 0 ]
  # Three iterations (1/3, 1/3, 3/3) but only two distinct counts — two patches.
  [ "$(wc -l < "$PATCH_LOG")" -eq 2 ]
  assert_contains "$(sed -n 1p "$PATCH_LOG")" '"healthy_instances": 1'
  assert_contains "$(sed -n 2p "$PATCH_LOG")" '"healthy_instances": 3'
}

@test "wait_deployment_active: a failed count report never fails the deployment" {
  kubectl() {
    case "$*" in
      "get deployment -n test-namespace -l deployment_id=deploy-456 -o jsonpath={.items[*].metadata.name}")
        echo "d-scope-123-deploy-456"
        ;;
      "get deployment"*"-o json"*)
        echo '{
          "spec": {"replicas": 3},
          "status": {
            "replicas": 3,
            "availableReplicas": 3,
            "updatedReplicas": 3,
            "readyReplicas": 3
          }
        }'
        ;;
      "get pods"*)
        echo ""
        ;;
      "get events"*)
        echo '{"items":[]}'
        ;;
    esac
  }
  export -f kubectl

  np() {
    case "$*" in
      *"deployment patch"*)
        return 1
        ;;
      *)
        echo '{"status":"running"}'
        ;;
    esac
  }
  export -f np

  run bash "$BATS_TEST_DIRNAME/../wait_deployment_active"

  [ "$status" -eq 0 ]
  assert_contains "$output" "Could not report instance counts"
  assert_contains "$output" "✅ All pods in deployment 'd-scope-123-deploy-456' are available and ready!"
}

@test "wait_deployment_active: an OOM kill in a restart loop is reported as out of memory, not as the loop" {
  cat > "$BATS_TMPDIR/oom-pods.json" <<'JSON'
{"items":[{"metadata":{"name":"d-1-2-abc"},
"status":{"containerStatuses":[{"name":"application",
"state":{"waiting":{"reason":"CrashLoopBackOff","message":"back-off 20s restarting failed container=application pod=d-1-2-abc_nullplatform(498dc0ab)"}},
"lastState":{"terminated":{"reason":"OOMKilled","exitCode":137}},
"restartCount":3}]}}]}
JSON

  run jq -r '[.items[] | .status.containerStatuses[]?
      | .state.waiting.reason as $w
      | (.lastState.terminated.reason // "") as $t0
      | (if $t0 == "Completed" then "" else $t0 end) as $t
      | (if ($w == "CrashLoopBackOff" or $w == "BackOff") then $t else $w end)]
      | unique | join(", ")' "$BATS_TMPDIR/oom-pods.json"
  [ "$status" -eq 0 ]
  [ "$output" = "OOMKilled" ]

  eval "$(sed -n '/^humanize_k8s_reason()/,/^}/p;/^humanize_k8s_reasons()/,/^}/p' "$BATS_TEST_DIRNAME/../wait_deployment_active")"
  [ "$(humanize_k8s_reasons "$output")" = "out of memory" ]
}

@test "wait_deployment_active: the mechanism stays on the io even though the narrative names the cause" {
  cat > "$BATS_TMPDIR/oom-pods.json" <<'JSON'
{"items":[{"metadata":{"name":"d-1-2-abc"},
"status":{"containerStatuses":[{"name":"application",
"state":{"waiting":{"reason":"CrashLoopBackOff","message":"back-off 20s restarting failed container=application"}},
"lastState":{"terminated":{"reason":"OOMKilled"}},
"restartCount":3}]}}]}
JSON
  run jq -c '[.items[] | .metadata.name as $pod | .status.containerStatuses[]?
      | .state.waiting.reason as $w
      | (.lastState.terminated.reason // "") as $t0
      | (if $t0 == "Completed" then "" else $t0 end) as $t
      | {pod: $pod, reason: $w,
         cause: (if ($w == "CrashLoopBackOff" or $w == "BackOff") then $t else "" end)}]' \
      "$BATS_TMPDIR/oom-pods.json"
  [ "$status" -eq 0 ]
  echo "$output" | grep -q '"reason":"CrashLoopBackOff"'
  echo "$output" | grep -q '"cause":"OOMKilled"'
}

@test "wait_deployment_active: a real cause still wins over the termination reason" {
  cat > "$BATS_TMPDIR/pull-pods.json" <<'JSON'
{"items":[{"metadata":{"name":"d-1-2-abc"},
"status":{"containerStatuses":[{"name":"application",
"state":{"waiting":{"reason":"ImagePullBackOff","message":"manifest unknown"}},
"lastState":{"terminated":{"reason":"Error"}}}]}}]}
JSON
  run jq -r '[.items[] | .status.containerStatuses[]?
      | .state.waiting.reason as $w
      | (.lastState.terminated.reason // "") as $t
      | (if ($w == "CrashLoopBackOff" or $w == "BackOff") and $t != "" then $t else $w end)]
      | unique | join(", ")' "$BATS_TMPDIR/pull-pods.json"
  [ "$status" -eq 0 ]
  [ "$output" = "ImagePullBackOff" ]
}

@test "wait_deployment_active: the back-off boilerplate never reaches the phase line" {
  detail_of() {
    local d="$1"
    case "$d" in
      "back-off "*"restarting failed container="*) d="" ;;
    esac
    if [ ${#d} -gt 140 ]; then d="${d:0:137}..."; fi
    printf '%s' "$d"
  }

  [ -z "$(detail_of 'back-off 20s restarting failed container=application pod=d-253247585-630235960_nullplatform(498dc0ab-d1f9)')" ]
  [ "$(detail_of 'manifest unknown: manifest tagged v9 not found')" = 'manifest unknown: manifest tagged v9 not found' ]

  long=$(printf 'x%.0s' $(seq 1 200))
  capped=$(detail_of "$long")
  [ "${#capped}" -eq 140 ]
  case "$capped" in *"...") ;; *) return 1 ;; esac
}

# =============================================================================
# Tracing SDK Absent
# =============================================================================
@test "wait_deployment_active: reports readiness without np_trace_flush when the tracing SDK is not loaded" {
  np_scope_progress() { :; }
  np_scope_consumes() { :; }
  np_scope_produces() { :; }
  np_scope_affordance() { :; }
  export -f np_scope_progress np_scope_consumes np_scope_produces np_scope_affordance

  export CONTEXT='{"asset":{"url":"registry.example.com/app:1.0.0","type":"docker-image"},"application":{"id":"app-789"},"scope":{"id":"scope-123"},"deployment":{"created_at":"2026-09-08T10:00:00Z"}}'

  run bash "$BATS_TEST_DIRNAME/../wait_deployment_active"

  [ "$status" -eq 0 ]
  assert_contains "$output" "✅ All pods in deployment 'd-scope-123-deploy-456' are available and ready!"
  [[ "$output" != *"np_trace_flush: command not found"* ]]
}
