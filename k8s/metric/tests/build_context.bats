#!/usr/bin/env bats
# =============================================================================
# Unit tests for metric/build_context
# Tests the scope check before querying Prometheus (TELEMETRY_REQUIRE_SCOPE_IN_CLUSTER)
# =============================================================================

setup() {
  export PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"
  source "$PROJECT_ROOT/testing/assertions.sh"
  BUILD_CONTEXT="$PROJECT_ROOT/k8s/metric/build_context"

  export SERVICE_PATH="$PROJECT_ROOT/k8s"
  export PROMETHEUS_URL="http://prometheus.example.com"
  export CONTEXT='{"arguments":{"scope_id":"2075362883","application_id":"26611171","metric":"http.rpm"}}'

  # kubectl lists the scope's objects in MOCK_SCOPE_NS, or fails with MOCK_KUBECTL_ERROR
  STUB_BIN="$(mktemp -d)"
  printf '#!/usr/bin/env bash\n[ -z "$MOCK_KUBECTL_ERROR" ] || { echo "$MOCK_KUBECTL_ERROR" >&2; exit 1; }\ncase "$*" in "get deployments,services,cronjobs,jobs"*) printf "%%b" "$MOCK_SCOPE_NS" ;; esac\n' > "$STUB_BIN/kubectl"
  chmod +x "$STUB_BIN/kubectl"
  export PATH="$STUB_BIN:$PATH"
  export MOCK_SCOPE_NS=""
  unset MOCK_KUBECTL_ERROR
  unset TELEMETRY_REQUIRE_SCOPE_IN_CLUSTER
}

teardown() {
  rm -rf "$STUB_BIN"
  unset SERVICE_PATH PROMETHEUS_URL CONTEXT MOCK_SCOPE_NS TELEMETRY_REQUIRE_SCOPE_IN_CLUSTER
}

# Runs build_context and echoes the metric it resolved.
run_build_context() {
  bash -c "source '$BUILD_CONTEXT' && echo \"metric=\$METRIC_NAME\""
}

@test "build_context: off by default, a scope with no objects here still queries metrics" {
  run run_build_context
  [ "$status" -eq 0 ]
  assert_contains "$output" "metric=http.rpm"
}

@test "build_context: when required, fails for a scope this cluster does not run" {
  export TELEMETRY_REQUIRE_SCOPE_IN_CLUSTER=true

  run run_build_context
  [ "$status" -eq 1 ]
  assert_contains "$output" "scope 2075362883 has no deployments, services, cronjobs or jobs in this cluster"
  [[ "$output" != *"metric=http.rpm"* ]]
}

@test "build_context: when required, queries metrics for a scope this cluster runs" {
  export TELEMETRY_REQUIRE_SCOPE_IN_CLUSTER=true
  export MOCK_SCOPE_NS="payments\n"

  run run_build_context
  [ "$status" -eq 0 ]
  assert_contains "$output" "metric=http.rpm"
}

@test "build_context: when required, a failed lookup still queries metrics and warns" {
  export TELEMETRY_REQUIRE_SCOPE_IN_CLUSTER=true
  export MOCK_KUBECTL_ERROR="forbidden"

  run run_build_context
  [ "$status" -eq 0 ]
  assert_contains "$output" "could not check whether scope 2075362883 runs in this cluster"
  assert_contains "$output" "metric=http.rpm"
}
