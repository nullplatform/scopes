#!/usr/bin/env bats
# =============================================================================
# Unit tests for deployment/build_context
# Tests validate_status function, replica calculation, and get_config_value usage
# =============================================================================

setup() {
  export PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"
  source "$PROJECT_ROOT/testing/assertions.sh"
  log() { if [ "$1" = "error" ]; then echo "$2" >&2; else echo "$2"; fi; }
  export -f log
  source "$PROJECT_ROOT/k8s/utils/get_config_value"

  # Base CONTEXT for tests
  export CONTEXT='{
    "deployment": {"status": "creating", "id": "deploy-123"},
    "scope": {"id": "scope-456", "capabilities": {"scaling_type": "fixed", "fixed_instances": 2}}
  }'

  # Extract validate_status function from build_context for isolated testing
  eval "$(sed -n '/^validate_status()/,/^}/p' "$PROJECT_ROOT/k8s/deployment/build_context")"
}

teardown() {
  unset -f validate_status 2>/dev/null || true
  unset CONTEXT DEPLOY_STRATEGY POD_DISRUPTION_BUDGET_ENABLED POD_DISRUPTION_BUDGET_MAX_UNAVAILABLE 2>/dev/null || true
  unset TRAFFIC_CONTAINER_IMAGE TRAFFIC_MANAGER_CONFIG_MAP IMAGE_PULL_SECRETS IAM CONTAINER_MEMORY_IN_MEMORY CONTAINER_CPU_IN_MILLICORES MAIN_TRAFFIC_MANAGER_PORT PRESTOP_SLEEP_MODE TRAFFIC_PROXY GATEWAY_TYPE 2>/dev/null || true
}

# =============================================================================
# validate_status Function Tests
# =============================================================================
@test "validate_status: accepts valid statuses for start-initial and start-blue-green" {
  run validate_status "start-initial" "creating"
  [ "$status" -eq 0 ]
  assert_contains "$output" "📝 Running action 'start-initial' (current status: 'creating', expected: creating, waiting_for_instances or running)"

  run validate_status "start-initial" "waiting_for_instances"
  [ "$status" -eq 0 ]

  run validate_status "start-initial" "running"
  [ "$status" -eq 0 ]

  run validate_status "start-blue-green" "creating"
  [ "$status" -eq 0 ]
  assert_contains "$output" "📝 Running action 'start-blue-green' (current status: 'creating', expected: creating, waiting_for_instances or running)"
}

@test "validate_status: rejects invalid statuses for start-initial" {
  run validate_status "start-initial" "deleting"
  [ "$status" -ne 0 ]

  run validate_status "start-initial" "failed"
  [ "$status" -ne 0 ]
}

@test "validate_status: accepts valid statuses for switch-traffic" {
  run validate_status "switch-traffic" "running"
  [ "$status" -eq 0 ]
  assert_contains "$output" "📝 Running action 'switch-traffic' (current status: 'running', expected: running or waiting_for_instances)"

  run validate_status "switch-traffic" "waiting_for_instances"
  [ "$status" -eq 0 ]
}

@test "validate_status: rejects invalid statuses for switch-traffic" {
  run validate_status "switch-traffic" "creating"
  [ "$status" -ne 0 ]
}

@test "validate_status: accepts valid statuses for rollback-deployment" {
  run validate_status "rollback-deployment" "rolling_back"
  [ "$status" -eq 0 ]
  assert_contains "$output" "📝 Running action 'rollback-deployment' (current status: 'rolling_back', expected: rolling_back or cancelling)"

  run validate_status "rollback-deployment" "cancelling"
  [ "$status" -eq 0 ]
}

@test "validate_status: rejects invalid statuses for rollback-deployment" {
  run validate_status "rollback-deployment" "running"
  [ "$status" -ne 0 ]
}

@test "validate_status: accepts valid statuses for finalize-blue-green" {
  run validate_status "finalize-blue-green" "finalizing"
  [ "$status" -eq 0 ]

  run validate_status "finalize-blue-green" "cancelling"
  [ "$status" -eq 0 ]
}

@test "validate_status: rejects invalid statuses for finalize-blue-green" {
  run validate_status "finalize-blue-green" "running"
  [ "$status" -ne 0 ]
}

@test "validate_status: accepts valid statuses for delete-deployment" {
  run validate_status "delete-deployment" "deleting"
  [ "$status" -eq 0 ]
  assert_contains "$output" "📝 Running action 'delete-deployment' (current status: 'deleting', expected: deleting, rolling_back or cancelling)"

  run validate_status "delete-deployment" "cancelling"
  [ "$status" -eq 0 ]

  run validate_status "delete-deployment" "rolling_back"
  [ "$status" -eq 0 ]
}

@test "validate_status: rejects invalid statuses for delete-deployment" {
  run validate_status "delete-deployment" "running"
  [ "$status" -ne 0 ]
}

@test "validate_status: accepts any status for unknown or empty action" {
  run validate_status "custom-action" "any_status"
  [ "$status" -eq 0 ]
  assert_contains "$output" "📝 Running action 'custom-action', any deployment status is accepted"

  run validate_status "" "running"
  [ "$status" -eq 0 ]
  assert_contains "$output" "📝 Running action '', any deployment status is accepted"
}

# =============================================================================
# Replica Calculation Tests
# =============================================================================
@test "replica calculation: MIN_REPLICAS rounds up correctly" {
  # MIN_REPLICAS = ceil(REPLICAS / 10)

  # 15 / 10 = 1.5 -> rounds up to 2
  REPLICAS=15
  MIN_REPLICAS=$(echo "scale=10; $REPLICAS / 10" | bc)
  MIN_REPLICAS=$(echo "$MIN_REPLICAS" | awk '{printf "%d", ($1 == int($1) ? $1 : int($1)+1)}')
  assert_equal "$MIN_REPLICAS" "2"

  # 10 / 10 = 1.0 -> stays 1
  REPLICAS=10
  MIN_REPLICAS=$(echo "scale=10; $REPLICAS / 10" | bc)
  MIN_REPLICAS=$(echo "$MIN_REPLICAS" | awk '{printf "%d", ($1 == int($1) ? $1 : int($1)+1)}')
  assert_equal "$MIN_REPLICAS" "1"

  # 5 / 10 = 0.5 -> rounds up to 1
  REPLICAS=5
  MIN_REPLICAS=$(echo "scale=10; $REPLICAS / 10" | bc)
  MIN_REPLICAS=$(echo "$MIN_REPLICAS" | awk '{printf "%d", ($1 == int($1) ? $1 : int($1)+1)}')
  assert_equal "$MIN_REPLICAS" "1"
}

@test "replica calculation: GREEN_REPLICAS calculates traffic percentage correctly" {
  # 50% of 10 = 5
  REPLICAS=10
  SWITCH_TRAFFIC=50
  GREEN_REPLICAS=$(echo "scale=10; ($REPLICAS * $SWITCH_TRAFFIC) / 100" | bc)
  GREEN_REPLICAS=$(echo "$GREEN_REPLICAS" | awk '{printf "%d", ($1 == int($1) ? $1 : int($1)+1)}')
  assert_equal "$GREEN_REPLICAS" "5"

  # 30% of 7 = 2.1 -> rounds up to 3
  REPLICAS=7
  SWITCH_TRAFFIC=30
  GREEN_REPLICAS=$(echo "scale=10; ($REPLICAS * $SWITCH_TRAFFIC) / 100" | bc)
  GREEN_REPLICAS=$(echo "$GREEN_REPLICAS" | awk '{printf "%d", ($1 == int($1) ? $1 : int($1)+1)}')
  assert_equal "$GREEN_REPLICAS" "3"
}

@test "replica calculation: BLUE_REPLICAS respects minimum" {
  REPLICAS=10
  GREEN_REPLICAS=10
  MIN_REPLICAS=1
  BLUE_REPLICAS=$(( REPLICAS - GREEN_REPLICAS ))
  BLUE_REPLICAS=$(( MIN_REPLICAS > BLUE_REPLICAS ? MIN_REPLICAS : BLUE_REPLICAS ))
  assert_equal "$BLUE_REPLICAS" "1"

  # When remainder is larger than minimum, use remainder
  GREEN_REPLICAS=6
  BLUE_REPLICAS=$(( REPLICAS - GREEN_REPLICAS ))
  BLUE_REPLICAS=$(( MIN_REPLICAS > BLUE_REPLICAS ? MIN_REPLICAS : BLUE_REPLICAS ))
  assert_equal "$BLUE_REPLICAS" "4"
}

@test "replica calculation: GREEN_REPLICAS respects minimum" {
  GREEN_REPLICAS=0
  MIN_REPLICAS=1
  GREEN_REPLICAS=$(( MIN_REPLICAS > GREEN_REPLICAS ? MIN_REPLICAS : GREEN_REPLICAS ))
  assert_equal "$GREEN_REPLICAS" "1"
}

# =============================================================================
# Service Account Name Generation Tests
# =============================================================================
@test "service account: generates name when IAM enabled, empty when disabled" {
  SCOPE_ID="scope-123"

  # IAM enabled
  IAM='{"ENABLED":"true","PREFIX":"np-role"}'
  IAM_ENABLED=$(echo "$IAM" | jq -r .ENABLED)
  SERVICE_ACCOUNT_NAME=""
  if [[ "$IAM_ENABLED" == "true" ]]; then
    SERVICE_ACCOUNT_NAME=$(echo "$IAM" | jq -r .PREFIX)-"$SCOPE_ID"
  fi
  assert_equal "$SERVICE_ACCOUNT_NAME" "np-role-scope-123"

  # IAM disabled
  IAM='{"ENABLED":"false","PREFIX":"np-role"}'
  IAM_ENABLED=$(echo "$IAM" | jq -r .ENABLED)
  SERVICE_ACCOUNT_NAME=""
  if [[ "$IAM_ENABLED" == "true" ]]; then
    SERVICE_ACCOUNT_NAME=$(echo "$IAM" | jq -r .PREFIX)-"$SCOPE_ID"
  fi
  assert_empty "$SERVICE_ACCOUNT_NAME"
}

# Runs the real service account block extracted from deployment/build_context
run_service_account_block() {
  local block
  block=$(sed -n '/^IAM_ENABLED=/,/^resolve_traffic_proxy()/p' "$PROJECT_ROOT/k8s/deployment/build_context" | sed '$d')
  [ -n "$block" ] || { echo "service account block not found in deployment/build_context" >&2; return 1; }
  run bash -c "log() { echo \"\$1: \$2\" >&2; }; source '$PROJECT_ROOT/k8s/utils/resolve_iam_role_name'; $block; echo \"SA=[\$SERVICE_ACCOUNT_NAME]\""
}

@test "service account: per-scope SA name is used when enabled and IAM is off" {
  export SCOPE_ID="scope-123" IAM='{"ENABLED":false}' SERVICE_ACCOUNT_ENABLED="true" SERVICE_ACCOUNT_NAME_RESOLVED="np-scope-123"
  run_service_account_block
  [ "$status" -eq 0 ] || false
  assert_contains "$output" "SA=[np-scope-123]"
}

@test "service account: IAM and per-scope SA enabled together fails in strict mode" {
  export SCOPE_ID="scope-123" IAM='{"ENABLED":true,"PREFIX":"np-role"}' SERVICE_ACCOUNT_ENABLED="true" SERVICE_ACCOUNT_NAME_RESOLVED="np-scope-123" STRICT_PLACEHOLDERS="true"
  run_service_account_block
  [ "$status" -ne 0 ] || false
  assert_contains "$output" "IAM and service_account_enabled"
}

@test "service account: IAM and per-scope SA enabled together warns and keeps the IAM name outside strict mode" {
  export SCOPE_ID="scope-123" IAM='{"ENABLED":true,"PREFIX":"np-role"}' SERVICE_ACCOUNT_ENABLED="true" SERVICE_ACCOUNT_NAME_RESOLVED="np-scope-123" STRICT_PLACEHOLDERS="false"
  run_service_account_block
  [ "$status" -eq 0 ] || false
  assert_contains "$output" "warn:"
  assert_contains "$output" "SA=[np-role-scope-123]"
}

@test "service account: empty when IAM and per-scope SA are both off" {
  export SCOPE_ID="scope-123" IAM='{"ENABLED":false}' SERVICE_ACCOUNT_ENABLED="false" SERVICE_ACCOUNT_NAME_RESOLVED=""
  run_service_account_block
  [ "$status" -eq 0 ] || false
  assert_contains "$output" "SA=[]"
}

@test "service account: IAM only keeps the <prefix>-<scope_id> name" {
  export SCOPE_ID="scope-123" IAM='{"ENABLED":true,"PREFIX":"np-role"}' SERVICE_ACCOUNT_ENABLED="false" SERVICE_ACCOUNT_NAME_RESOLVED=""
  run_service_account_block
  [ "$status" -eq 0 ] || false
  assert_contains "$output" "SA=[np-role-scope-123]"
}

# =============================================================================
# Traffic Container Image Version Tests
# =============================================================================
# Loads the real version helpers from build_context, so the tests cannot drift from the script.
load_traffic_version_helpers() {
  eval "$(sed -n '/^TRAFFIC_MANAGER_WEBSOCKET_MIN_VERSION=/p;/^TRAFFIC_MANAGER_LEGACY_WEBSOCKET_VERSION=/p' "$PROJECT_ROOT/k8s/deployment/build_context")"
  eval "$(sed -n '/^traffic_manager_version_below()/,/^}/p' "$PROJECT_ROOT/k8s/deployment/build_context")"
  eval "$(sed -n '/^resolve_traffic_container_version()/,/^}/p' "$PROJECT_ROOT/k8s/deployment/build_context")"
  eval "$(sed -n '/^warn_traffic_manager_legacy_websocket()/,/^}/p' "$PROJECT_ROOT/k8s/deployment/build_context")"
}

configured_traffic_manager_version() {
  get_config_value \
    --provider '.providers["container-orchestration"].traffic_manager.version' \
    --default "latest"
}

@test "traffic container: http and web_sockets default to latest when no version is configured" {
  load_traffic_version_helpers

  result=$(resolve_traffic_container_version "http" "$(configured_traffic_manager_version)")
  assert_equal "$result" "latest"

  result=$(resolve_traffic_container_version "web_sockets" "$(configured_traffic_manager_version)")
  assert_equal "$result" "latest"
}

@test "traffic container: http protocol uses container-orchestration provider version when set" {
  load_traffic_version_helpers
  export CONTEXT=$(echo "$CONTEXT" | jq '.providers["container-orchestration"] = {"traffic_manager": {"version": "1.8.0"}}')

  result=$(resolve_traffic_container_version "http" "$(configured_traffic_manager_version)")
  assert_equal "$result" "1.8.0"
}

@test "traffic container: web_sockets protocol uses the provider version when it supports WebSocket" {
  load_traffic_version_helpers

  for version in "1.8.0" "1.8.1" "v1.9.1" "2.0.0" "1.10.0" "beta" "my-custom-tag"; do
    result=$(resolve_traffic_container_version "web_sockets" "$version")
    assert_equal "$result" "$version"
  done
}

@test "traffic container: web_sockets protocol keeps websocket2 for a version without WebSocket support" {
  load_traffic_version_helpers

  for version in "1.7.1" "1.7.0" "v1.5.0" "1.1.1" "0.9.9"; do
    result=$(resolve_traffic_container_version "web_sockets" "$version")
    assert_equal "$result" "websocket2"
  done
}

@test "traffic container: http protocol never falls back to websocket2" {
  load_traffic_version_helpers

  for version in "1.7.1" "1.1.1" "latest"; do
    result=$(resolve_traffic_container_version "http" "$version")
    assert_equal "$result" "$version"
  done
}

@test "traffic container: warns when a web_sockets scope stays on the legacy websocket2 build" {
  load_traffic_version_helpers

  run warn_traffic_manager_legacy_websocket "public.ecr.aws/nullplatform/k8s-traffic-manager:websocket2" "1.7.1"
  [ "$status" -eq 0 ]
  assert_contains "$output" "The traffic manager sidecar is using the legacy 'websocket2' build, which no longer gets security fixes"
  assert_contains "$output" "The configured version '1.7.1' does not proxy WebSocket connections"
  assert_contains "$output" "Set 'traffic_manager.version' in the container-orchestration provider to 1.8.0 or newer"
}

@test "traffic container: no legacy websocket warning for a current version or a custom image" {
  load_traffic_version_helpers

  for image in \
    "public.ecr.aws/nullplatform/k8s-traffic-manager:v1.9.1" \
    "public.ecr.aws/nullplatform/k8s-traffic-manager:latest" \
    "custom.ecr.aws/traffic:websocket2"; do
    run warn_traffic_manager_legacy_websocket "$image" "1.7.1"
    [ "$status" -eq 0 ]
    assert_empty "$output"
  done
}

@test "traffic container: provider version flows into the default image when no full-image override is set" {
  export CONTEXT=$(echo "$CONTEXT" | jq '.providers["container-orchestration"] = {"traffic_manager": {"version": "1.8.0"}}')
  unset TRAFFIC_CONTAINER_IMAGE

  load_traffic_version_helpers
  TRAFFIC_CONTAINER_VERSION=$(resolve_traffic_container_version "http" "$(configured_traffic_manager_version)")
  result=$(get_config_value \
    --env TRAFFIC_CONTAINER_IMAGE \
    --provider '.providers["scope-configurations"].deployment.traffic_container_image' \
    --default "public.ecr.aws/nullplatform/k8s-traffic-manager:$TRAFFIC_CONTAINER_VERSION"
  )
  assert_equal "$result" "public.ecr.aws/nullplatform/k8s-traffic-manager:1.8.0"
}

@test "traffic container: warns when the default image is left on latest" {
  eval "$(sed -n '/^warn_traffic_manager_latest()/,/^}/p' "$PROJECT_ROOT/k8s/deployment/build_context")"

  run warn_traffic_manager_latest "public.ecr.aws/nullplatform/k8s-traffic-manager:latest"
  [ "$status" -eq 0 ]
  assert_contains "$output" "The traffic manager sidecar is using the 'latest' tag because no version is configured"
  assert_contains "$output" "Set 'traffic_manager.version' in the container-orchestration provider to pin it"
}

@test "traffic container: no warning for a pinned version, websocket2 or a custom image" {
  eval "$(sed -n '/^warn_traffic_manager_latest()/,/^}/p' "$PROJECT_ROOT/k8s/deployment/build_context")"

  for image in \
    "public.ecr.aws/nullplatform/k8s-traffic-manager:1.8.0" \
    "public.ecr.aws/nullplatform/k8s-traffic-manager:websocket2" \
    "custom.ecr.aws/traffic:latest"; do
    run warn_traffic_manager_latest "$image"
    [ "$status" -eq 0 ]
    assert_empty "$output"
  done
}

# =============================================================================
# Image Pull Secrets Tests
# =============================================================================
@test "image pull secrets: PULL_SECRETS takes precedence over IMAGE_PULL_SECRETS" {
  PULL_SECRETS='["secret1"]'
  IMAGE_PULL_SECRETS="{}"

  if [[ -n "$PULL_SECRETS" ]]; then
    IMAGE_PULL_SECRETS=$PULL_SECRETS
  fi

  assert_equal "$IMAGE_PULL_SECRETS" '["secret1"]'
}

# =============================================================================
# get_config_value Tests - DEPLOY_STRATEGY
# =============================================================================
@test "get_config_value: DEPLOY_STRATEGY priority - provider > env > default" {
  # Default when nothing set
  unset DEPLOY_STRATEGY
  result=$(get_config_value \
    --env DEPLOY_STRATEGY \
    --provider '.providers["scope-configurations"].deployment.deployment_strategy' \
    --default "blue-green"
  )
  assert_equal "$result" "blue-green"

  # Env var when no provider
  export DEPLOY_STRATEGY="rolling"
  result=$(get_config_value \
    --env DEPLOY_STRATEGY \
    --provider '.providers["scope-configurations"].deployment.deployment_strategy' \
    --default "blue-green"
  )
  assert_equal "$result" "rolling"

  # Provider wins over env var
  export CONTEXT=$(echo "$CONTEXT" | jq '.providers["scope-configurations"] = {"deployment": {"deployment_strategy": "canary"}}')
  result=$(get_config_value \
    --env DEPLOY_STRATEGY \
    --provider '.providers["scope-configurations"].deployment.deployment_strategy' \
    --default "blue-green"
  )
  assert_equal "$result" "canary"
}

# =============================================================================
# get_config_value Tests - PDB Configuration
# =============================================================================
@test "get_config_value: PDB_ENABLED priority - provider > env > default" {
  # Default
  unset POD_DISRUPTION_BUDGET_ENABLED
  result=$(get_config_value \
    --env POD_DISRUPTION_BUDGET_ENABLED \
    --provider '.providers["scope-configurations"].deployment.pod_disruption_budget_enabled' \
    --default "false"
  )
  assert_equal "$result" "false"

  # Env var
  export POD_DISRUPTION_BUDGET_ENABLED="true"
  result=$(get_config_value \
    --env POD_DISRUPTION_BUDGET_ENABLED \
    --provider '.providers["scope-configurations"].deployment.pod_disruption_budget_enabled' \
    --default "false"
  )
  assert_equal "$result" "true"

  # Provider wins
  export CONTEXT=$(echo "$CONTEXT" | jq '.providers["scope-configurations"] = {"deployment": {"pod_disruption_budget_enabled": "false"}}')
  result=$(get_config_value \
    --env POD_DISRUPTION_BUDGET_ENABLED \
    --provider '.providers["scope-configurations"].deployment.pod_disruption_budget_enabled' \
    --default "false"
  )
  assert_equal "$result" "false"
}

@test "get_config_value: PDB_MAX_UNAVAILABLE priority - provider > env > default" {
  # Default
  unset POD_DISRUPTION_BUDGET_MAX_UNAVAILABLE
  result=$(get_config_value \
    --env POD_DISRUPTION_BUDGET_MAX_UNAVAILABLE \
    --provider '.providers["scope-configurations"].deployment.pod_disruption_budget_max_unavailable' \
    --default "25%"
  )
  assert_equal "$result" "25%"

  # Env var
  export POD_DISRUPTION_BUDGET_MAX_UNAVAILABLE="2"
  result=$(get_config_value \
    --env POD_DISRUPTION_BUDGET_MAX_UNAVAILABLE \
    --provider '.providers["scope-configurations"].deployment.pod_disruption_budget_max_unavailable' \
    --default "25%"
  )
  assert_equal "$result" "2"

  # Provider wins
  export CONTEXT=$(echo "$CONTEXT" | jq '.providers["scope-configurations"] = {"deployment": {"pod_disruption_budget_max_unavailable": "75%"}}')
  result=$(get_config_value \
    --env POD_DISRUPTION_BUDGET_MAX_UNAVAILABLE \
    --provider '.providers["scope-configurations"].deployment.pod_disruption_budget_max_unavailable' \
    --default "25%"
  )
  assert_equal "$result" "75%"
}

# =============================================================================
# get_config_value Tests - TRAFFIC_CONTAINER_IMAGE
# =============================================================================
@test "get_config_value: TRAFFIC_CONTAINER_IMAGE priority - provider > env > default" {
  # Default
  unset TRAFFIC_CONTAINER_IMAGE
  result=$(get_config_value \
    --env TRAFFIC_CONTAINER_IMAGE \
    --provider '.providers["scope-configurations"].deployment.traffic_container_image' \
    --default "public.ecr.aws/nullplatform/k8s-traffic-manager:latest"
  )
  assert_equal "$result" "public.ecr.aws/nullplatform/k8s-traffic-manager:latest"

  # Env var
  export TRAFFIC_CONTAINER_IMAGE="env.ecr.aws/traffic:custom"
  result=$(get_config_value \
    --env TRAFFIC_CONTAINER_IMAGE \
    --provider '.providers["scope-configurations"].deployment.traffic_container_image' \
    --default "public.ecr.aws/nullplatform/k8s-traffic-manager:latest"
  )
  assert_equal "$result" "env.ecr.aws/traffic:custom"

  # Provider wins
  export CONTEXT=$(echo "$CONTEXT" | jq '.providers["scope-configurations"] = {"deployment": {"traffic_container_image": "provider.ecr.aws/traffic:v3.0"}}')
  result=$(get_config_value \
    --env TRAFFIC_CONTAINER_IMAGE \
    --provider '.providers["scope-configurations"].deployment.traffic_container_image' \
    --default "public.ecr.aws/nullplatform/k8s-traffic-manager:latest"
  )
  assert_equal "$result" "provider.ecr.aws/traffic:v3.0"
}

# =============================================================================
# get_config_value Tests - TRAFFIC_MANAGER_CONFIG_MAP
# =============================================================================
@test "get_config_value: TRAFFIC_MANAGER_CONFIG_MAP priority - provider > env > default" {
  # Default (empty)
  unset TRAFFIC_MANAGER_CONFIG_MAP
  result=$(get_config_value \
    --env TRAFFIC_MANAGER_CONFIG_MAP \
    --provider '.providers["scope-configurations"].deployment.traffic_manager_config_map' \
    --default ""
  )
  assert_empty "$result"

  # Env var
  export TRAFFIC_MANAGER_CONFIG_MAP="env-traffic-config"
  result=$(get_config_value \
    --env TRAFFIC_MANAGER_CONFIG_MAP \
    --provider '.providers["scope-configurations"].deployment.traffic_manager_config_map' \
    --default ""
  )
  assert_equal "$result" "env-traffic-config"

  # Provider wins
  export CONTEXT=$(echo "$CONTEXT" | jq '.providers["scope-configurations"] = {"deployment": {"traffic_manager_config_map": "provider-traffic-config"}}')
  result=$(get_config_value \
    --env TRAFFIC_MANAGER_CONFIG_MAP \
    --provider '.providers["scope-configurations"].deployment.traffic_manager_config_map' \
    --default ""
  )
  assert_equal "$result" "provider-traffic-config"
}

# =============================================================================
# get_config_value Tests - IMAGE_PULL_SECRETS
# =============================================================================
@test "get_config_value: IMAGE_PULL_SECRETS reads from provider" {
  export CONTEXT=$(echo "$CONTEXT" | jq '.providers["scope-configurations"] = {
    "security": {
      "image_pull_secrets_enabled": true,
      "image_pull_secrets": ["custom-secret", "ecr-secret"]
    }
  }')

  enabled=$(get_config_value \
    --provider '.providers["scope-configurations"].security.image_pull_secrets_enabled' \
    --default "false"
  )
  secrets=$(get_config_value \
    --provider '.providers["scope-configurations"].security.image_pull_secrets | @json' \
    --default "[]"
  )

  assert_equal "$enabled" "true"
  assert_contains "$secrets" "custom-secret"
  assert_contains "$secrets" "ecr-secret"
}

# =============================================================================
# get_config_value Tests - IAM Configuration
# =============================================================================
@test "get_config_value: IAM reads from provider" {
  export CONTEXT=$(echo "$CONTEXT" | jq '.providers["scope-configurations"] = {
    "security": {
      "iam_enabled": true,
      "iam_prefix": "custom-prefix",
      "iam_policies": ["arn:aws:iam::123:policy/test"],
      "iam_boundary_arn": "arn:aws:iam::123:policy/boundary"
    }
  }')

  enabled=$(get_config_value \
    --provider '.providers["scope-configurations"].security.iam_enabled' \
    --default "false"
  )
  prefix=$(get_config_value \
    --provider '.providers["scope-configurations"].security.iam_prefix' \
    --default ""
  )
  policies=$(get_config_value \
    --provider '.providers["scope-configurations"].security.iam_policies | @json' \
    --default "[]"
  )
  boundary=$(get_config_value \
    --provider '.providers["scope-configurations"].security.iam_boundary_arn' \
    --default ""
  )

  assert_equal "$enabled" "true"
  assert_equal "$prefix" "custom-prefix"
  assert_contains "$policies" "arn:aws:iam::123:policy/test"
  assert_equal "$boundary" "arn:aws:iam::123:policy/boundary"
}

@test "get_config_value: IAM uses defaults when not configured" {
  enabled=$(get_config_value \
    --provider '.providers["scope-configurations"].security.iam_enabled' \
    --default "false"
  )
  prefix=$(get_config_value \
    --provider '.providers["scope-configurations"].security.iam_prefix' \
    --default ""
  )

  assert_equal "$enabled" "false"
  assert_empty "$prefix"
}

# =============================================================================
# get_config_value Tests - Complete Configuration Hierarchy
# =============================================================================
@test "get_config_value: complete deployment configuration from provider" {
  export CONTEXT=$(echo "$CONTEXT" | jq '.providers["scope-configurations"] = {
    "deployment": {
      "traffic_container_image": "custom.ecr.aws/traffic:v1",
      "pod_disruption_budget_enabled": "true",
      "pod_disruption_budget_max_unavailable": "1",
      "traffic_manager_config_map": "my-config-map",
      "deployment_strategy": "rolling"
    }
  }')

  unset TRAFFIC_CONTAINER_IMAGE POD_DISRUPTION_BUDGET_ENABLED POD_DISRUPTION_BUDGET_MAX_UNAVAILABLE
  unset TRAFFIC_MANAGER_CONFIG_MAP DEPLOY_STRATEGY

  traffic_image=$(get_config_value \
    --env TRAFFIC_CONTAINER_IMAGE \
    --provider '.providers["scope-configurations"].deployment.traffic_container_image' \
    --default "public.ecr.aws/nullplatform/k8s-traffic-manager:latest"
  )
  assert_equal "$traffic_image" "custom.ecr.aws/traffic:v1"

  pdb_enabled=$(get_config_value \
    --env POD_DISRUPTION_BUDGET_ENABLED \
    --provider '.providers["scope-configurations"].deployment.pod_disruption_budget_enabled' \
    --default "false"
  )
  assert_equal "$pdb_enabled" "true"

  pdb_max=$(get_config_value \
    --env POD_DISRUPTION_BUDGET_MAX_UNAVAILABLE \
    --provider '.providers["scope-configurations"].deployment.pod_disruption_budget_max_unavailable' \
    --default "25%"
  )
  assert_equal "$pdb_max" "1"

  config_map=$(get_config_value \
    --env TRAFFIC_MANAGER_CONFIG_MAP \
    --provider '.providers["scope-configurations"].deployment.traffic_manager_config_map' \
    --default ""
  )
  assert_equal "$config_map" "my-config-map"

  strategy=$(get_config_value \
    --env DEPLOY_STRATEGY \
    --provider '.providers["scope-configurations"].deployment.deployment_strategy' \
    --default "blue-green"
  )
  assert_equal "$strategy" "rolling"
}

# =============================================================================
# Error Handling Tests
# =============================================================================
@test "error: invalid deployment status shows full troubleshooting info" {
  local test_script="$BATS_TEST_TMPDIR/test_invalid_status.sh"

  cat > "$test_script" << 'SCRIPT'
#!/bin/bash
export SERVICE_PATH="$1"
export SERVICE_ACTION="start-initial"
export CONTEXT='{"deployment":{"status":"failed"}}'

# Mock scope/build_context that sources get_config_value
mkdir -p "$SERVICE_PATH/scope"
cat > "$SERVICE_PATH/scope/build_context" << 'MOCK_SCOPE'
source "$SERVICE_PATH/utils/get_config_value"
MOCK_SCOPE

source "$SERVICE_PATH/deployment/build_context"
SCRIPT
  chmod +x "$test_script"

  local mock_service="$BATS_TEST_TMPDIR/mock_k8s"
  mkdir -p "$mock_service/deployment" "$mock_service/utils" "$mock_service/naming"
  cp "$PROJECT_ROOT/k8s/deployment/build_context" "$mock_service/deployment/"
  cp "$PROJECT_ROOT/k8s/utils/get_config_value" "$PROJECT_ROOT/k8s/utils/resolve_iam_role_name" "$mock_service/utils/"
  cp "$PROJECT_ROOT/k8s/naming/resolve_names" "$mock_service/naming/"

  run "$test_script" "$mock_service"

  [ "$status" -ne 0 ]
  assert_contains "$output" "❌ Invalid deployment status 'failed' for action 'start-initial'"
  assert_contains "$output" "💡 Possible causes:"
  assert_contains "$output" "Deployment status changed during workflow execution"
  assert_contains "$output" "Another action is already running on this deployment"
  assert_contains "$output" "Deployment was modified externally"
  assert_contains "$output" "🔧 How to fix:"
  assert_contains "$output" "Wait for any in-progress actions to complete"
  assert_contains "$output" "Check the deployment status in the nullplatform dashboard"
  assert_contains "$output" "Retry the action once the deployment is in the expected state"
}

@test "error: ConfigMap not found shows full troubleshooting info" {
  local test_script="$BATS_TEST_TMPDIR/test_configmap_error.sh"

  cat > "$test_script" << 'SCRIPT'
#!/bin/bash
export SERVICE_PATH="$1"
export SERVICE_ACTION="start-initial"
export TRAFFIC_MANAGER_CONFIG_MAP="test-config"
export K8S_NAMESPACE="test-ns"
export CONTEXT='{
  "deployment":{"status":"creating","id":"deploy-123"},
  "scope":{"capabilities":{"scaling_type":"fixed","fixed_instances":1}}
}'

# Mock scope/build_context that sources get_config_value
mkdir -p "$SERVICE_PATH/scope"
cat > "$SERVICE_PATH/scope/build_context" << 'MOCK_SCOPE'
source "$SERVICE_PATH/utils/get_config_value"
MOCK_SCOPE

kubectl() {
  return 1
}
export -f kubectl

source "$SERVICE_PATH/deployment/build_context"
SCRIPT
  chmod +x "$test_script"

  local mock_service="$BATS_TEST_TMPDIR/mock_k8s"
  mkdir -p "$mock_service/deployment" "$mock_service/utils" "$mock_service/naming"
  cp "$PROJECT_ROOT/k8s/deployment/build_context" "$mock_service/deployment/"
  cp "$PROJECT_ROOT/k8s/utils/get_config_value" "$PROJECT_ROOT/k8s/utils/resolve_iam_role_name" "$mock_service/utils/"
  cp "$PROJECT_ROOT/k8s/naming/resolve_names" "$mock_service/naming/"

  run "$test_script" "$mock_service"

  [ "$status" -ne 0 ]
  assert_contains "$output" "🔍 Validating ConfigMap 'test-config' in namespace 'test-ns'"
  assert_contains "$output" "❌ ConfigMap 'test-config' does not exist in namespace 'test-ns'"
  assert_contains "$output" "💡 Possible causes:"
  assert_contains "$output" "ConfigMap was not created before deployment"
  assert_contains "$output" "ConfigMap name is misspelled in values.yaml"
  assert_contains "$output" "ConfigMap was deleted or exists in a different namespace"
  assert_contains "$output" "🔧 How to fix:"
  assert_contains "$output" "Create the ConfigMap: kubectl create configmap test-config -n test-ns --from-file=nginx.conf --from-file=default.conf"
  assert_contains "$output" "Verify the ConfigMap name in your scope configuration"
}

# =============================================================================
# CONTAINER_MEMORY_IN_MEMORY Tests (read from ConfigMap)
# =============================================================================
@test "container_memory_in_memory: uses values.yaml default when no ConfigMap is configured" {
  export CONTAINER_MEMORY_IN_MEMORY="64"
  assert_equal "$CONTAINER_MEMORY_IN_MEMORY" "64"
}

@test "container_memory_in_memory: reads value from ConfigMap when key exists" {
  unset CONTAINER_MEMORY_IN_MEMORY
  CONFIGMAP_KEYS=$'nginx.conf\ndefault.conf\ncontainer_memory_in_memory'

  kubectl() {
    if [[ "$*" == *"go-template"* && "$*" == *"container_memory_in_memory"* ]]; then
      echo "128"
      return 0
    fi
  }
  export -f kubectl

  if echo "$CONFIGMAP_KEYS" | grep -qx "container_memory_in_memory"; then
    CONTAINER_MEMORY_IN_MEMORY=$(kubectl get configmap "test-cm" -n "test-ns" -o go-template='{{ index .data "container_memory_in_memory" }}')
  fi
  CONTAINER_MEMORY_IN_MEMORY=${CONTAINER_MEMORY_IN_MEMORY:-64}

  assert_equal "$CONTAINER_MEMORY_IN_MEMORY" "128"
}

@test "container_memory_in_memory: keeps values.yaml default when ConfigMap exists but key is missing" {
  export CONTAINER_MEMORY_IN_MEMORY="64"
  CONFIGMAP_KEYS=$'nginx.conf\ndefault.conf'

  if echo "$CONFIGMAP_KEYS" | grep -qx "container_memory_in_memory"; then
    CONTAINER_MEMORY_IN_MEMORY="should-not-reach"
  fi

  assert_equal "$CONTAINER_MEMORY_IN_MEMORY" "64"
}

# =============================================================================
# CONTAINER_CPU_IN_MILLICORES Tests (read from ConfigMap)
# =============================================================================
@test "container_cpu_in_millicores: uses values.yaml default when no ConfigMap is configured" {
  export CONTAINER_CPU_IN_MILLICORES="93"
  assert_equal "$CONTAINER_CPU_IN_MILLICORES" "93"
}

@test "container_cpu_in_millicores: reads value from ConfigMap when key exists" {
  unset CONTAINER_CPU_IN_MILLICORES
  CONFIGMAP_KEYS=$'nginx.conf\ndefault.conf\ncontainer_cpu_in_millicores'

  kubectl() {
    if [[ "$*" == *"go-template"* && "$*" == *"container_cpu_in_millicores"* ]]; then
      echo "200"
      return 0
    fi
  }
  export -f kubectl

  if echo "$CONFIGMAP_KEYS" | grep -qx "container_cpu_in_millicores"; then
    CONTAINER_CPU_IN_MILLICORES=$(kubectl get configmap "test-cm" -n "test-ns" -o go-template='{{ index .data "container_cpu_in_millicores" }}')
  fi
  CONTAINER_CPU_IN_MILLICORES=${CONTAINER_CPU_IN_MILLICORES:-93}

  assert_equal "$CONTAINER_CPU_IN_MILLICORES" "200"
}

@test "container_cpu_in_millicores: keeps values.yaml default when ConfigMap exists but key is missing" {
  export CONTAINER_CPU_IN_MILLICORES="93"
  CONFIGMAP_KEYS=$'nginx.conf\ndefault.conf'

  if echo "$CONFIGMAP_KEYS" | grep -qx "container_cpu_in_millicores"; then
    CONTAINER_CPU_IN_MILLICORES="should-not-reach"
  fi

  assert_equal "$CONTAINER_CPU_IN_MILLICORES" "93"
}

# =============================================================================
# Blue Additional Port Services Detection Tests
# =============================================================================
@test "blue additional port services: empty map when no BLUE_DEPLOYMENT_ID" {
  BLUE_DEPLOYMENT_ID=""
  BLUE_ADDITIONAL_PORT_SERVICES="{}"
  if [ -n "$BLUE_DEPLOYMENT_ID" ] && [ "$BLUE_DEPLOYMENT_ID" != "null" ]; then
    BLUE_ADDITIONAL_PORT_SERVICES='{"grpc-9014": true}'
  fi
  assert_equal "$BLUE_ADDITIONAL_PORT_SERVICES" "{}"
}

@test "blue additional port services: empty map when BLUE_DEPLOYMENT_ID is null" {
  BLUE_DEPLOYMENT_ID="null"
  BLUE_ADDITIONAL_PORT_SERVICES="{}"
  if [ -n "$BLUE_DEPLOYMENT_ID" ] && [ "$BLUE_DEPLOYMENT_ID" != "null" ]; then
    BLUE_ADDITIONAL_PORT_SERVICES='{"grpc-9014": true}'
  fi
  assert_equal "$BLUE_ADDITIONAL_PORT_SERVICES" "{}"
}

@test "blue additional port services: empty map when no additional_ports in capabilities" {
  BLUE_DEPLOYMENT_ID="deploy-old-456"
  export CONTEXT='{"scope":{"capabilities":{}}}'
  ADDITIONAL_PORTS=$(echo "$CONTEXT" | jq -c '.scope.capabilities.additional_ports // []')
  assert_equal "$ADDITIONAL_PORTS" "[]"
}

@test "blue additional port services: detects existing service via kubectl" {
  kubectl() {
    if [[ "$1" == "get" && "$2" == "service" && "$3" == "d-scope-456-deploy-old-789-grpc-9014" ]]; then
      return 0
    fi
    return 1
  }
  export -f kubectl

  SCOPE_ID="scope-456"
  BLUE_DEPLOYMENT_ID="deploy-old-789"
  K8S_NAMESPACE="test-ns"
  service_name="d-${SCOPE_ID}-${BLUE_DEPLOYMENT_ID}-grpc-9014"

  if kubectl get service "$service_name" -n "$K8S_NAMESPACE" &>/dev/null; then
    result="true"
  else
    result="false"
  fi

  assert_equal "$result" "true"
}

@test "blue additional port services: detects missing service via kubectl" {
  kubectl() { return 1; }
  export -f kubectl

  SCOPE_ID="scope-456"
  BLUE_DEPLOYMENT_ID="deploy-old-789"
  K8S_NAMESPACE="test-ns"
  service_name="d-${SCOPE_ID}-${BLUE_DEPLOYMENT_ID}-grpc-9014"

  if kubectl get service "$service_name" -n "$K8S_NAMESPACE" &>/dev/null; then
    result="true"
  else
    result="false"
  fi

  assert_equal "$result" "false"
}

@test "blue additional port services: builds correct map for mixed existing/missing ports" {
  kubectl() {
    if [[ "$3" == "d-scope-456-deploy-old-789-grpc-9014" ]]; then
      return 0  # exists
    fi
    return 1  # doesn't exist
  }
  export -f kubectl

  SCOPE_ID="scope-456"
  BLUE_DEPLOYMENT_ID="deploy-old-789"
  K8S_NAMESPACE="test-ns"
  BLUE_ADDITIONAL_PORT_SERVICES="{}"

  ADDITIONAL_PORTS='[{"port":9014,"type":"GRPC"},{"port":8081,"type":"HTTP"}]'
  while IFS= read -r port_config; do
    port=$(echo "$port_config" | jq -r '.port')
    type_raw=$(echo "$port_config" | jq -r '.type')
    type_lower=$(echo "$type_raw" | tr '[:upper:]' '[:lower:]')
    service_name="d-${SCOPE_ID}-${BLUE_DEPLOYMENT_ID}-${type_lower}-${port}"
    key="${type_lower}-${port}"
    if kubectl get service "$service_name" -n "$K8S_NAMESPACE" &>/dev/null; then
      BLUE_ADDITIONAL_PORT_SERVICES=$(echo "$BLUE_ADDITIONAL_PORT_SERVICES" | jq --arg key "$key" '. + {($key): true}')
    else
      BLUE_ADDITIONAL_PORT_SERVICES=$(echo "$BLUE_ADDITIONAL_PORT_SERVICES" | jq --arg key "$key" '. + {($key): false}')
    fi
  done < <(echo "$ADDITIONAL_PORTS" | jq -c '.[]')

  grpc_exists=$(echo "$BLUE_ADDITIONAL_PORT_SERVICES" | jq -r '.["grpc-9014"]')
  http_exists=$(echo "$BLUE_ADDITIONAL_PORT_SERVICES" | jq -r '.["http-8081"]')

  assert_equal "$grpc_exists" "true"
  assert_equal "$http_exists" "false"
}

# =============================================================================
# main_http_port extraction tests (CLIEN-739)
# =============================================================================

@test "main_http_port: defaults to 8080 when capability missing" {
  CONTEXT='{"scope":{"capabilities":{}}}'
  result=$(echo "$CONTEXT" | jq -r '.scope.capabilities.main_http_port // 8080')
  assert_equal "$result" "8080"
}

@test "main_http_port: defaults to 8080 when capability is null" {
  CONTEXT='{"scope":{"capabilities":{"main_http_port":null}}}'
  result=$(echo "$CONTEXT" | jq -r '.scope.capabilities.main_http_port // 8080')
  assert_equal "$result" "8080"
}

@test "main_http_port: respects explicit value when set" {
  CONTEXT='{"scope":{"capabilities":{"main_http_port":9090}}}'
  result=$(echo "$CONTEXT" | jq -r '.scope.capabilities.main_http_port // 8080')
  assert_equal "$result" "9090"
}

@test "main_http_port: jq cast to number preserves integer type for templates" {
  MAIN_HTTP_PORT="9090"
  result=$(echo '{}' | jq --arg main_http_port "$MAIN_HTTP_PORT" '. + {main_http_port: ($main_http_port | tonumber)} | .main_http_port')
  assert_equal "$result" "9090"
}

# =============================================================================
# additional_ports enrichment: traffic_manager_port = port + 10000
# These tests source the real deployment/build_context and assert on the
# resulting CONTEXT, so the entire pipeline (scope/build_context -> deployment
# enrichment) is exercised.
# =============================================================================

# Stages the full environment needed to source deployment/build_context:
# external commands (kubectl, aws) mocked, required env vars set, and CONTEXT
# pre-populated with a deployment that satisfies validate_status. The caller
# patches CONTEXT.scope.capabilities.additional_ports for the case under test.
setup_full_build_context() {
  export SERVICE_PATH="$PROJECT_ROOT/k8s"
  export SCRIPT="$PROJECT_ROOT/k8s/deployment/build_context"
  export NP_OUTPUT_DIR="$(mktemp -d)"
  export SERVICE_ACTION="start-initial"
  # Skip the route53 / additional-balancer code paths that would call `aws`.
  export DNS_TYPE="external_dns"

  kubectl() {
    case "$1 $2" in
      "get namespace") return 0 ;;
      "get service")   return 1 ;;  # no blue services -> empty map, harmless
      *)               return 0 ;;
    esac
  }
  export -f kubectl

  export CONTEXT='{
    "scope": {
      "id": "test-scope-123",
      "nrn": "nrn:organization=100:account=200:namespace=300:application=400",
      "domain": "test.nullapps.io",
      "capabilities": {
        "visibility": "public",
        "scaling_type": "fixed",
        "fixed_instances": 2,
        "protocol": "http"
      }
    },
    "namespace": {"slug": "test-namespace"},
    "application": {"slug": "test-app"},
    "deployment": {"id": "deploy-123", "status": "creating"},
    "providers": {
      "cloud-providers": {"account": {"region": "us-east-1"}, "networking": {"domain_name": "nullapps.io"}},
      "container-orchestration": {
        "cluster": {"namespace": "default-namespace"},
        "gateway": {"public_name": "gw-pub", "private_name": "gw-priv"},
        "balancer": {"public_name": "alb-pub", "private_name": "alb-priv"}
      }
    }
  }'
}

# Patches CONTEXT.scope.capabilities.additional_ports with the given JSON
# fragment (raw jq value, e.g. '[{"port":8081,"type":"HTTP"}]' or 'null').
set_additional_ports() {
  CONTEXT=$(echo "$CONTEXT" | jq --argjson v "$1" '.scope.capabilities.additional_ports = $v')
}

@test "traffic_manager_port: derived as port + 10000 for every additional_ports entry" {
  setup_full_build_context
  set_additional_ports '[{"port":8081,"type":"HTTP"},{"port":9014,"type":"GRPC"}]'

  source "$SCRIPT"

  assert_equal "$(echo "$CONTEXT" | jq -r '.scope.capabilities.additional_ports[0].traffic_manager_port')" "18081"
  assert_equal "$(echo "$CONTEXT" | jq -r '.scope.capabilities.additional_ports[1].traffic_manager_port')" "19014"
}

@test "traffic_manager_port: preserves original port and type fields" {
  setup_full_build_context
  set_additional_ports '[{"port":8081,"type":"HTTP"}]'

  source "$SCRIPT"

  assert_equal "$(echo "$CONTEXT" | jq -r '.scope.capabilities.additional_ports[0].port')" "8081"
  assert_equal "$(echo "$CONTEXT" | jq -r '.scope.capabilities.additional_ports[0].type')" "HTTP"
}

@test "traffic_manager_port: emitted as JSON number (not string) for Go template consumption" {
  setup_full_build_context
  set_additional_ports '[{"port":8081,"type":"HTTP"}]'

  source "$SCRIPT"

  local jq_type
  jq_type=$(echo "$CONTEXT" | jq -r '.scope.capabilities.additional_ports[0].traffic_manager_port | type')
  assert_equal "$jq_type" "number"
}

@test "traffic_manager_port: noop when additional_ports is absent" {
  setup_full_build_context
  CONTEXT=$(echo "$CONTEXT" | jq 'del(.scope.capabilities.additional_ports)')

  source "$SCRIPT"

  assert_equal "$(echo "$CONTEXT" | jq -r '.scope.capabilities.additional_ports')" "null"
}

@test "traffic_manager_port: noop when additional_ports is null" {
  setup_full_build_context
  set_additional_ports 'null'

  source "$SCRIPT"

  assert_equal "$(echo "$CONTEXT" | jq -r '.scope.capabilities.additional_ports')" "null"
}

@test "traffic_manager_port: noop when additional_ports is empty array" {
  setup_full_build_context
  set_additional_ports '[]'

  source "$SCRIPT"

  assert_equal "$(echo "$CONTEXT" | jq -c '.scope.capabilities.additional_ports')" "[]"
}

# -----------------------------------------------------------------------------
# Additional port ceiling: port + 10000 has to stay a valid TCP port.
# -----------------------------------------------------------------------------

@test "additional port ceiling: rejects a port whose sidecar would exceed 65535" {
  setup_full_build_context
  set_additional_ports '[{"port":60000,"type":"HTTP"}]'

  run source "$SCRIPT"

  [ "$status" -ne 0 ]
  local expected
  expected=$(cat <<'EOF'
❌ Additional port 60000 is too high: its traffic-manager sidecar would need port 70000

💡 Possible causes:
   - Every additional port reserves both <port> (application) and <port>+10000 (its sidecar)
   - Ports above 55535 push the sidecar past the maximum TCP port 65535

🔧 How to fix:
   • Choose an additional port of 55535 or lower
EOF
)
  assert_contains "$output" "$expected"
}

@test "additional port ceiling: applies to GRPC entries too" {
  setup_full_build_context
  set_additional_ports '[{"port":9090,"type":"HTTP"},{"port":60001,"type":"GRPC"}]'

  run source "$SCRIPT"

  [ "$status" -ne 0 ]
  assert_contains "$output" "❌ Additional port 60001 is too high: its traffic-manager sidecar would need port 70001"
}

@test "additional port ceiling: accepts the boundary value 55535" {
  setup_full_build_context
  set_additional_ports '[{"port":55535,"type":"GRPC"}]'

  source "$SCRIPT"

  assert_equal "$(echo "$CONTEXT" | jq -r '.scope.capabilities.additional_ports[0].traffic_manager_port')" "65535"
}

# =============================================================================
# Capability limits normalization
# These tests source the real deployment/build_context and assert on the
# resulting CONTEXT, exercising the full pipeline. Limits default to their
# corresponding request value when missing or explicitly null; explicit values
# pass through.
# =============================================================================

# Patches CONTEXT.scope.capabilities with the given JSON fragment (merged into
# the existing capabilities object).
set_capabilities() {
  CONTEXT=$(echo "$CONTEXT" | jq --argjson v "$1" '.scope.capabilities = (.scope.capabilities + $v)')
}

@test "capability limits: cpu limit defaults to cpu_millicores when absent" {
  setup_full_build_context
  set_capabilities '{"cpu_millicores":500,"ram_memory":1024,"ram_memory_limit":2048}'

  source "$SCRIPT"

  assert_equal "$(echo "$CONTEXT" | jq -r '.scope.capabilities.cpu_millicores_limit')" "500"
}

@test "capability limits: ram limit defaults to ram_memory when absent" {
  setup_full_build_context
  set_capabilities '{"cpu_millicores":500,"cpu_millicores_limit":1000,"ram_memory":1024}'

  source "$SCRIPT"

  assert_equal "$(echo "$CONTEXT" | jq -r '.scope.capabilities.ram_memory_limit')" "1024"
}

@test "capability limits: both limits default to their requests when both absent" {
  setup_full_build_context
  set_capabilities '{"cpu_millicores":500,"ram_memory":1024}'

  source "$SCRIPT"

  assert_equal "$(echo "$CONTEXT" | jq -r '.scope.capabilities.cpu_millicores_limit')" "500"
  assert_equal "$(echo "$CONTEXT" | jq -r '.scope.capabilities.ram_memory_limit')" "1024"
}

@test "capability limits: explicit null limits fall back to their requests" {
  setup_full_build_context
  set_capabilities '{"cpu_millicores":500,"cpu_millicores_limit":null,"ram_memory":1024,"ram_memory_limit":null}'

  source "$SCRIPT"

  assert_equal "$(echo "$CONTEXT" | jq -r '.scope.capabilities.cpu_millicores_limit')" "500"
  assert_equal "$(echo "$CONTEXT" | jq -r '.scope.capabilities.ram_memory_limit')" "1024"
}

@test "capability limits: explicit non-null limits pass through unchanged" {
  setup_full_build_context
  set_capabilities '{"cpu_millicores":500,"cpu_millicores_limit":2000,"ram_memory":1024,"ram_memory_limit":4096}'

  source "$SCRIPT"

  assert_equal "$(echo "$CONTEXT" | jq -r '.scope.capabilities.cpu_millicores_limit')" "2000"
  assert_equal "$(echo "$CONTEXT" | jq -r '.scope.capabilities.ram_memory_limit')" "4096"
}

@test "capability limits: cpu limit below request is clamped up to request" {
  setup_full_build_context
  set_capabilities '{"cpu_millicores":500,"cpu_millicores_limit":100,"ram_memory":1024,"ram_memory_limit":2048}'

  source "$SCRIPT"

  assert_equal "$(echo "$CONTEXT" | jq -r '.scope.capabilities.cpu_millicores_limit')" "500"
  assert_equal "$(echo "$CONTEXT" | jq -r '.scope.capabilities.ram_memory_limit')" "2048"
}

@test "capability limits: ram limit below request is clamped up to request" {
  setup_full_build_context
  set_capabilities '{"cpu_millicores":500,"cpu_millicores_limit":1000,"ram_memory":1024,"ram_memory_limit":64}'

  source "$SCRIPT"

  assert_equal "$(echo "$CONTEXT" | jq -r '.scope.capabilities.cpu_millicores_limit')" "1000"
  assert_equal "$(echo "$CONTEXT" | jq -r '.scope.capabilities.ram_memory_limit')" "1024"
}

@test "capability limits: both limits below their requests are clamped up" {
  setup_full_build_context
  set_capabilities '{"cpu_millicores":500,"cpu_millicores_limit":100,"ram_memory":1024,"ram_memory_limit":64}'

  source "$SCRIPT"

  assert_equal "$(echo "$CONTEXT" | jq -r '.scope.capabilities.cpu_millicores_limit')" "500"
  assert_equal "$(echo "$CONTEXT" | jq -r '.scope.capabilities.ram_memory_limit')" "1024"
}

# =============================================================================
# main_traffic_manager_port resolution and validation
# The main traffic-manager sidecar's listener port. Default 80; operators move
# it to a non-privileged port when their cluster does not allow pod-to-pod
# traffic on 80.
# =============================================================================

@test "main_traffic_manager_port: defaults to 80 when nothing is configured" {
  setup_full_build_context

  source "$SCRIPT"

  assert_equal "$(echo "$CONTEXT" | jq -r '.main_traffic_manager_port')" "80"
}

@test "main_traffic_manager_port: emitted as JSON number for Go template consumption" {
  setup_full_build_context

  source "$SCRIPT"

  assert_equal "$(echo "$CONTEXT" | jq -r '.main_traffic_manager_port | type')" "number"
}

@test "main_traffic_manager_port: read from container-orchestration provider" {
  setup_full_build_context
  CONTEXT=$(echo "$CONTEXT" | jq '.providers["container-orchestration"].traffic_manager.port = 10080')

  source "$SCRIPT"

  assert_equal "$(echo "$CONTEXT" | jq -r '.main_traffic_manager_port')" "10080"
}

@test "main_traffic_manager_port: scope-configurations takes priority over container-orchestration" {
  setup_full_build_context
  CONTEXT=$(echo "$CONTEXT" | jq '
    .providers["container-orchestration"].traffic_manager.port = 10080
    | .providers["scope-configurations"].deployment.main_traffic_manager_port = 11080
  ')

  source "$SCRIPT"

  assert_equal "$(echo "$CONTEXT" | jq -r '.main_traffic_manager_port')" "11080"
}

@test "main_traffic_manager_port: MAIN_TRAFFIC_MANAGER_PORT env var honoured when no provider set" {
  setup_full_build_context
  export MAIN_TRAFFIC_MANAGER_PORT=10080

  source "$SCRIPT"

  assert_equal "$(echo "$CONTEXT" | jq -r '.main_traffic_manager_port')" "10080"
}

@test "main_traffic_manager_port: rejects non-numeric value" {
  setup_full_build_context
  CONTEXT=$(echo "$CONTEXT" | jq '.providers["container-orchestration"].traffic_manager.port = "not-a-port"')

  run source "$SCRIPT"

  [ "$status" -ne 0 ]
  local expected
  expected=$(cat <<'EOF'
❌ MAIN_TRAFFIC_MANAGER_PORT must be a numeric value, got: 'not-a-port'

🔧 How to fix:
   • Set a numeric value in values.yaml, the scope-configurations provider, or the container-orchestration provider
EOF
)
  assert_contains "$output" "$expected"
}

@test "main_traffic_manager_port: accepts a privileged port other than 80" {
  setup_full_build_context
  CONTEXT=$(echo "$CONTEXT" | jq '.providers["container-orchestration"].traffic_manager.port = 90')

  source "$SCRIPT"

  assert_equal "$(echo "$CONTEXT" | jq -r '.main_traffic_manager_port')" "90"
}

@test "main_traffic_manager_port: rejects port above 65535" {
  setup_full_build_context
  CONTEXT=$(echo "$CONTEXT" | jq '.providers["container-orchestration"].traffic_manager.port = 70000')

  run source "$SCRIPT"

  [ "$status" -ne 0 ]
  local expected
  expected=$(cat <<'EOF'
❌ MAIN_TRAFFIC_MANAGER_PORT must be in the range 1-65535, got: '70000'

🔧 How to fix:
   • Set a valid TCP port; 10080 is the recommended value when moving off the default 80
EOF
)
  assert_contains "$output" "$expected"
}

@test "main_traffic_manager_port: rejects port 0" {
  setup_full_build_context
  CONTEXT=$(echo "$CONTEXT" | jq '.providers["container-orchestration"].traffic_manager.port = 0')

  run source "$SCRIPT"

  [ "$status" -ne 0 ]
  local expected
  expected=$(cat <<'EOF'
❌ MAIN_TRAFFIC_MANAGER_PORT must be in the range 1-65535, got: '0'

🔧 How to fix:
   • Set a valid TCP port; 10080 is the recommended value when moving off the default 80
EOF
)
  assert_contains "$output" "$expected"
}

@test "main_traffic_manager_port: rejects collision with main_http_port" {
  setup_full_build_context
  CONTEXT=$(echo "$CONTEXT" | jq '
    .scope.capabilities.main_http_port = 10080
    | .providers["container-orchestration"].traffic_manager.port = 10080
  ')

  run source "$SCRIPT"

  [ "$status" -ne 0 ]
  local expected
  expected=$(cat <<'EOF'
❌ MAIN_TRAFFIC_MANAGER_PORT (10080) collides with main_http_port (10080)

💡 Possible causes:
   - The sidecar and the application share the pod network namespace and cannot both bind the same port
🔧 How to fix:
   • Choose a different MAIN_TRAFFIC_MANAGER_PORT, or change the main_http_port capability
EOF
)
  assert_contains "$output" "$expected"
}

@test "main_traffic_manager_port: rejects collision with an additional port" {
  setup_full_build_context
  set_additional_ports '[{"port":10080,"type":"HTTP"}]'
  CONTEXT=$(echo "$CONTEXT" | jq '.providers["container-orchestration"].traffic_manager.port = 10080')

  run source "$SCRIPT"

  [ "$status" -ne 0 ]
  local expected
  expected=$(cat <<'EOF'
❌ MAIN_TRAFFIC_MANAGER_PORT (10080) collides with additional port 10080

💡 Possible causes:
   - Additional port 10080 occupies both 10080 (application) and 20080 (its sidecar)
🔧 How to fix:
   • Choose a MAIN_TRAFFIC_MANAGER_PORT that matches neither value, or remove the additional port
EOF
)
  assert_contains "$output" "$expected"
}

@test "main_traffic_manager_port: rejects collision with an additional port's sidecar port" {
  setup_full_build_context
  set_additional_ports '[{"port":8081,"type":"HTTP"}]'
  CONTEXT=$(echo "$CONTEXT" | jq '.providers["container-orchestration"].traffic_manager.port = 18081')

  run source "$SCRIPT"

  [ "$status" -ne 0 ]
  local expected
  expected=$(cat <<'EOF'
❌ MAIN_TRAFFIC_MANAGER_PORT (18081) collides with additional port 8081

💡 Possible causes:
   - Additional port 8081 occupies both 8081 (application) and 18081 (its sidecar)
🔧 How to fix:
   • Choose a MAIN_TRAFFIC_MANAGER_PORT that matches neither value, or remove the additional port
EOF
)
  assert_contains "$output" "$expected"
}

@test "main_traffic_manager_port: accepts 10080 alongside unrelated additional ports" {
  setup_full_build_context
  set_additional_ports '[{"port":9090,"type":"HTTP"},{"port":9014,"type":"GRPC"}]'
  CONTEXT=$(echo "$CONTEXT" | jq '.providers["container-orchestration"].traffic_manager.port = 10080')

  source "$SCRIPT"

  assert_equal "$(echo "$CONTEXT" | jq -r '.main_traffic_manager_port')" "10080"
}

@test "blue discovery: overwrites blue deployment and service names when found" {
  setup_full_build_context
  CONTEXT=$(echo "$CONTEXT" | jq '.scope.current_active_deployment = "789011"')

  kubectl() {
    case "$1 $2" in
      "get namespace")  return 0 ;;
      "get deployment") echo '{"items":[{"metadata":{"name":"discovered-blue-dep"}}]}' ;;
      "get service")    echo '{"items":[{"metadata":{"name":"discovered-blue-svc"},"spec":{"ports":[{"port":8080}]}}]}' ;;
      *)                return 0 ;;
    esac
  }
  export -f kubectl

  source "$SCRIPT"

  assert_equal "$(echo "$CONTEXT" | jq -r '.names.blue_deployment')" "discovered-blue-dep"
  assert_equal "$(echo "$CONTEXT" | jq -r '.names.blue_service')" "discovered-blue-svc"
}

@test "blue discovery: leaves the formula's names intact when discovery finds nothing" {
  setup_full_build_context
  CONTEXT=$(echo "$CONTEXT" | jq '.scope.current_active_deployment = "789011"')

  kubectl() {
    case "$1 $2" in
      "get namespace")  return 0 ;;
      "get deployment") echo '{"items":[]}' ;;
      "get service")    echo '{"items":[]}' ;;
      *)                return 0 ;;
    esac
  }
  export -f kubectl

  source "$SCRIPT"

  assert_equal "$(echo "$CONTEXT" | jq -r '.names.blue_deployment')" "d-test-scope-123-789011"
  assert_equal "$(echo "$CONTEXT" | jq -r '.names.blue_service')" "d-test-scope-123-789011"
}

@test "blue discovery: aborts instead of falling back to the ids name when kubectl fails" {
  setup_full_build_context
  CONTEXT=$(echo "$CONTEXT" | jq '.scope.current_active_deployment = "789011"')

  kubectl() {
    case "$1 $2" in
      "get namespace")  return 0 ;;
      "get deployment") echo '{"items":[]}' ;;
      "get service")    echo "Error from server (Forbidden): ..." >&2; return 1 ;;
      *)                return 0 ;;
    esac
  }
  export -f kubectl

  run source "$SCRIPT"

  [ "$status" -eq 1 ]
  local expected
  expected=$(cat <<'EOF'
❌ Could not check the cluster for the existing blue deployment and service names

💡 Possible causes:
   - The cluster API server is unreachable
   - RBAC denies reading service/deployment in namespace 'default-namespace'
🔧 How to fix:
   • Verify cluster connectivity and RBAC: kubectl get deployment -n default-namespace -l deployment_id=789011
   • Verify cluster connectivity and RBAC: kubectl get service -n default-namespace -l deployment_id=789011
EOF
)
  assert_contains "$output" "$expected"
}

@test "blue discovery: overwrites a per-port blue_service_name when its service is found" {
  setup_full_build_context
  set_additional_ports '[{"port":9014,"type":"GRPC"}]'
  CONTEXT=$(echo "$CONTEXT" | jq '.scope.current_active_deployment = "789011"')

  kubectl() {
    case "$1 $2" in
      "get namespace")  return 0 ;;
      "get deployment") echo '{"items":[]}' ;;
      "get service")    echo '{"items":[
        {"metadata":{"name":"main-blue-svc"},"spec":{"ports":[{"port":8080}]}},
        {"metadata":{"name":"grpc-blue-svc"},"spec":{"ports":[{"port":9014}]}}
      ]}' ;;
      *)                return 0 ;;
    esac
  }
  export -f kubectl

  source "$SCRIPT"

  assert_equal "$(echo "$CONTEXT" | jq -r '.scope.capabilities.additional_ports[0].blue_service_name')" "grpc-blue-svc"
  assert_equal "$(echo "$CONTEXT" | jq -r '.blue_additional_port_services["grpc-9014"]')" "true"
}

@test "blue discovery: finds an HTTP additional port's blue service, which carries no port_type label" {
  setup_full_build_context
  set_additional_ports '[{"port":9015,"type":"HTTP"}]'
  CONTEXT=$(echo "$CONTEXT" | jq '.scope.current_active_deployment = "789011"')

  kubectl() {
    case "$1 $2" in
      "get namespace")  return 0 ;;
      "get deployment") echo '{"items":[]}' ;;
      "get service")    echo '{"items":[
        {"metadata":{"name":"main-blue-svc"},"spec":{"ports":[{"port":8080}]}},
        {"metadata":{"name":"http-blue-svc"},"spec":{"ports":[{"port":9015}]}}
      ]}' ;;
      *)                return 0 ;;
    esac
  }
  export -f kubectl

  source "$SCRIPT"

  assert_equal "$(echo "$CONTEXT" | jq -r '.scope.capabilities.additional_ports[0].blue_service_name')" "http-blue-svc"
  assert_equal "$(echo "$CONTEXT" | jq -r '.blue_additional_port_services["http-9015"]')" "true"
}

@test "blue discovery: per-port blue_service_name is untouched and the port is marked absent when not found" {
  setup_full_build_context
  set_additional_ports '[{"port":9014,"type":"GRPC"}]'
  CONTEXT=$(echo "$CONTEXT" | jq '.scope.current_active_deployment = "789011"')

  kubectl() {
    case "$1 $2" in
      "get namespace")  return 0 ;;
      "get deployment") echo '{"items":[]}' ;;
      "get service")    echo '{"items":[{"metadata":{"name":"main-blue-svc"},"spec":{"ports":[{"port":8080}]}}]}' ;;
      *)                return 0 ;;
    esac
  }
  export -f kubectl

  local log_output
  { source "$SCRIPT"; } > "$BATS_TEST_TMPDIR/blue_discovery.log"
  log_output="$(cat "$BATS_TEST_TMPDIR/blue_discovery.log")"

  assert_equal "$(echo "$CONTEXT" | jq -r '.scope.capabilities.additional_ports[0].blue_service_name')" ""
  assert_equal "$(echo "$CONTEXT" | jq -r '.blue_additional_port_services["grpc-9014"]')" "false"
  assert_contains "$log_output" "🔍 No blue deployment service for additional port grpc-9014 — its traffic will route entirely to the green deployment"
}

@test "blue discovery: blue_additional_port_services is empty without an active blue deployment" {
  setup_full_build_context
  set_additional_ports '[{"port":9014,"type":"GRPC"}]'

  source "$SCRIPT"

  assert_equal "$(echo "$CONTEXT" | jq -c '.blue_additional_port_services')" '{"grpc-9014":false}'
  assert_equal "$(echo "$CONTEXT" | jq -r '.names.blue_deployment')" ""
}

# =============================================================================
# prestop_sleep_mode resolution
# =============================================================================

@test "prestop_sleep_mode: defaults to exec so existing scopes keep /bin/sleep" {
  setup_full_build_context

  source "$SCRIPT"

  assert_equal "$(echo "$CONTEXT" | jq -r '.prestop_sleep_mode')" "exec"
}

@test "prestop_sleep_mode: native from scope-configurations" {
  setup_full_build_context
  CONTEXT=$(echo "$CONTEXT" | jq '.providers["scope-configurations"].deployment.prestop_sleep_mode = "native"')

  source "$SCRIPT"

  assert_equal "$(echo "$CONTEXT" | jq -r '.prestop_sleep_mode')" "native"
}

@test "prestop_sleep_mode: PRESTOP_SLEEP_MODE env var honoured" {
  setup_full_build_context
  export PRESTOP_SLEEP_MODE=native

  source "$SCRIPT"

  assert_equal "$(echo "$CONTEXT" | jq -r '.prestop_sleep_mode')" "native"
}

@test "prestop_sleep_mode: scope-configurations wins over the env var" {
  setup_full_build_context
  export PRESTOP_SLEEP_MODE=native
  CONTEXT=$(echo "$CONTEXT" | jq '.providers["scope-configurations"].deployment.prestop_sleep_mode = "exec"')

  source "$SCRIPT"

  assert_equal "$(echo "$CONTEXT" | jq -r '.prestop_sleep_mode')" "exec"
}

@test "prestop_sleep_mode: rejects unknown values" {
  setup_full_build_context
  export PRESTOP_SLEEP_MODE=auto

  run source "$SCRIPT"

  [ "$status" -ne 0 ]
  assert_contains "$output" "❌ PRESTOP_SLEEP_MODE must be native or exec, got: 'auto'"
}

@test "traffic_proxy: default es nginx cuando no está configurado" {
  eval "$(sed -n '/^resolve_traffic_proxy()/,/^}/p' "$PROJECT_ROOT/k8s/deployment/build_context")"
  unset TRAFFIC_PROXY
  export CONTEXT='{}'

  run resolve_traffic_proxy
  [ "$status" -eq 0 ]
  [ "$output" = "nginx" ]
}

@test "traffic_proxy: acepta istio" {
  eval "$(sed -n '/^resolve_traffic_proxy()/,/^}/p' "$PROJECT_ROOT/k8s/deployment/build_context")"
  export TRAFFIC_PROXY=istio
  export CONTEXT='{}'

  run resolve_traffic_proxy
  [ "$status" -eq 0 ]
  [ "$output" = "istio" ]
}

@test "traffic_proxy: rechaza un valor desconocido" {
  eval "$(sed -n '/^resolve_traffic_proxy()/,/^}/p' "$PROJECT_ROOT/k8s/deployment/build_context")"
  export TRAFFIC_PROXY=envoy
  export CONTEXT='{}'

  run resolve_traffic_proxy
  [ "$status" -ne 0 ]
  assert_contains "$output" "TRAFFIC_PROXY"
}

@test "traffic_proxy: rechaza istio en clusters ARO, que no pasan por el gateway de Istio" {
  eval "$(sed -n '/^resolve_traffic_proxy()/,/^}/p' "$PROJECT_ROOT/k8s/deployment/build_context")"
  export TRAFFIC_PROXY=istio
  export GATEWAY_TYPE=aro_cluster
  export CONTEXT='{}'

  run resolve_traffic_proxy
  [ "$status" -ne 0 ]
  assert_contains "$output" "aro_cluster"
}

@test "traffic_proxy: nginx sigue permitido en clusters ARO" {
  eval "$(sed -n '/^resolve_traffic_proxy()/,/^}/p' "$PROJECT_ROOT/k8s/deployment/build_context")"
  unset TRAFFIC_PROXY
  export GATEWAY_TYPE=aro_cluster
  export CONTEXT='{}'

  run resolve_traffic_proxy
  [ "$status" -eq 0 ]
  [ "$output" = "nginx" ]
}

@test "traffic_proxy: an invalid value aborts the full build_context, not just the isolated function" {
  setup_full_build_context
  export TRAFFIC_PROXY=envoy

  run source "$SCRIPT"

  [ "$status" -ne 0 ]
  local expected
  expected=$(cat <<'EOF'
❌ TRAFFIC_PROXY must be 'nginx' or 'istio', got: 'envoy'

💡 Possible causes:
   - Typo in the configured value (e.g. 'Istio' or 'envoy')
🔧 How to fix:
   • Set TRAFFIC_PROXY to one of: nginx, istio
EOF
)
  assert_contains "$output" "$expected"
}

@test "traffic_proxy: rechaza istio cuando la ingress no es el gateway de Istio (ALB)" {
  eval "$(sed -n '/^resolve_traffic_proxy()/,/^}/p' "$PROJECT_ROOT/k8s/deployment/build_context")"
  export TRAFFIC_PROXY=istio
  export INITIAL_INGRESS_PATH='$SERVICE_PATH/deployment/templates/initial-ingress.yaml.tpl'
  export CONTEXT='{}'

  run resolve_traffic_proxy
  [ "$status" -ne 0 ]
  assert_contains "$output" "needs the Istio gateway ingress"
}

@test "traffic_proxy: acepta istio con la ingress HTTPRoute de istio" {
  eval "$(sed -n '/^resolve_traffic_proxy()/,/^}/p' "$PROJECT_ROOT/k8s/deployment/build_context")"
  export TRAFFIC_PROXY=istio
  export INITIAL_INGRESS_PATH='$SERVICE_PATH/deployment/templates/istio/initial-httproute.yaml.tpl'
  export CONTEXT='{}'

  run resolve_traffic_proxy
  [ "$status" -eq 0 ]
  [ "$output" = "istio" ]
}

@test "traffic_proxy: acepta istio con puertos adicionales" {
  eval "$(sed -n '/^resolve_traffic_proxy()/,/^}/p' "$PROJECT_ROOT/k8s/deployment/build_context")"
  export TRAFFIC_PROXY=istio
  export CONTEXT='{"scope":{"capabilities":{"additional_ports":[{"port":9090,"type":"GRPC"}]}}}'

  run resolve_traffic_proxy
  [ "$status" -eq 0 ]
  [ "$output" = "istio" ]
}

@test "traffic_proxy: rechaza istio con TRAFFIC_MANAGER_CONFIG_MAP" {
  setup_full_build_context
  export TRAFFIC_PROXY=istio
  export TRAFFIC_MANAGER_CONFIG_MAP=custom-nginx

  run source "$SCRIPT"

  [ "$status" -ne 0 ]
  assert_contains "$output" "TRAFFIC_MANAGER_CONFIG_MAP 'custom-nginx' is set but TRAFFIC_PROXY is 'istio'"
}

@test "traffic_proxy: en istio no aplica la colisión del puerto del sidecar con main_http_port" {
  setup_full_build_context
  export TRAFFIC_PROXY=istio
  CONTEXT=$(echo "$CONTEXT" | jq '.scope.capabilities.main_http_port = 80')
  export MAIN_TRAFFIC_MANAGER_PORT=80

  run source "$SCRIPT"

  [ "$status" -eq 0 ] || { echo "$output"; false; }
}

@test "traffic_proxy: en istio no avisa sobre la versión del sidecar" {
  setup_full_build_context
  export TRAFFIC_PROXY=istio
  export TRAFFIC_CONTAINER_IMAGE="public.ecr.aws/nullplatform/k8s-traffic-manager:latest"

  run source "$SCRIPT"

  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [[ "$output" != *"traffic manager sidecar is using"* ]] || { echo "$output"; false; }
}

@test "traffic_proxy: en nginx avisa cuando el sidecar usa latest" {
  setup_full_build_context
  export TRAFFIC_CONTAINER_IMAGE="public.ecr.aws/nullplatform/k8s-traffic-manager:latest"

  run source "$SCRIPT"

  [ "$status" -eq 0 ] || { echo "$output"; false; }
  assert_contains "$output" "The traffic manager sidecar is using the 'latest' tag"
}

@test "service account: a patterned IAM prefix is rendered by the naming engine" {
  local test_script="$BATS_TEST_TMPDIR/test_iam_prefix.sh"

  cat > "$test_script" << 'SCRIPT'
#!/bin/bash
export SERVICE_PATH="$1"
export SERVICE_ACTION="start-initial"
export K8S_NAMESPACE="test-ns"
export SCOPE_ID="123"
export IAM='{"ENABLED":"true","PREFIX":"{.account.slug | ascii}"}'
export CONTEXT='{
  "deployment":{"status":"creating","id":"deploy-123"},
  "scope":{"id":"123","capabilities":{"scaling_type":"fixed","fixed_instances":1}}
}'

mkdir -p "$SERVICE_PATH/scope"
cat > "$SERVICE_PATH/scope/build_context" << 'MOCK_SCOPE'
source "$SERVICE_PATH/utils/get_config_value"
MOCK_SCOPE

kubectl() {
  return 0
}
export -f kubectl

source "$SERVICE_PATH/deployment/build_context"
SCRIPT
  chmod +x "$test_script"

  local mock_service="$BATS_TEST_TMPDIR/mock_k8s"
  mkdir -p "$mock_service/deployment" "$mock_service/utils" "$mock_service/naming"
  cp "$PROJECT_ROOT/k8s/deployment/build_context" "$mock_service/deployment/"
  cp "$PROJECT_ROOT/k8s/utils/get_config_value" "$PROJECT_ROOT/k8s/utils/resolve_iam_role_name" "$mock_service/utils/"
  cp "$PROJECT_ROOT/k8s/naming/resolve_names" "$mock_service/naming/"

  run "$test_script" "$mock_service"

  [ "$status" -ne 0 ]
  assert_contains "$output" "❌ Could not render the IAM role name from prefix '{.account.slug | ascii}'"
}

@test "service account: gke runs the pods under the application and environment service account" {
  setup_full_build_context
  export IAM='{"ENABLED":"true","PREFIX":"np-role","MODE":"gke"}'
  CONTEXT=$(echo "$CONTEXT" | jq '.application.id = 400 | .scope.dimensions = {"environment": "QA-1"}')
  export AWS_LOG="$NP_OUTPUT_DIR/aws.log"
  aws() { echo "$*" >> "$AWS_LOG"; return 1; }
  export -f aws

  source "$SCRIPT"

  assert_equal "$(echo "$CONTEXT" | jq -r '.service_account_name')" "np-400-qa-1"
  assert_empty "$(cat "$AWS_LOG" 2>/dev/null)"
}

@test "service account: gke fails the deployment when the scope has no environment dimension" {
  setup_full_build_context
  export IAM='{"ENABLED":"true","MODE":"gke"}'
  CONTEXT=$(echo "$CONTEXT" | jq '.application.id = 400')

  run source "$SCRIPT"

  [ "$status" -ne 0 ]
  assert_contains "$output" "IAM.MODE gke needs the scope's 'environment' dimension"
}

@test "service account: gke takes the environment from IAM.DIMENSION" {
  setup_full_build_context
  export IAM='{"ENABLED":"true","MODE":"gke","DIMENSION":"env"}'
  CONTEXT=$(echo "$CONTEXT" | jq '.application.id = 400 | .scope.dimensions = {"environment": "production", "env": "dev"}')

  source "$SCRIPT"

  assert_equal "$(echo "$CONTEXT" | jq -r '.service_account_name')" "np-400-dev"
}
