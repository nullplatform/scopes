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

run_with_context() {
  export CONTEXT="$1"
  run bash -c 'source "$1"; printf "PROM_URL=%s\nMETRIC_NAME=%s\nGROUP_BY=%s\nSTART_TIME=%s\nPATH_IS_SET=%s\n" "$PROM_URL" "$METRIC_NAME" "$GROUP_BY" "$START_TIME" "${PATH:+yes}"' _ "$BUILD_CONTEXT"
}

@test "build_context: exports the metric arguments" {
  run_with_context '{"arguments":{"scope_id":"7","metric":"http.rpm","group_by":["scope_id","instance_id"],"start_time":"2026-11-28T00:00:00Z"}}'

  [ "$status" -eq 0 ]
  assert_contains "$output" "METRIC_NAME=http.rpm"
  assert_contains "$output" "GROUP_BY=scope_id,instance_id"
  assert_contains "$output" "START_TIME=2026-11-28T00:00:00Z"
}

@test "build_context: only the metric parameters are taken from the arguments" {
  run_with_context '{"arguments":{"metric":"http.rpm","prom_url":"http://other.example.com","path":""}}'

  [ "$status" -eq 0 ]
  assert_contains "$output" "PROM_URL=http://prometheus.example.com"
  assert_contains "$output" "PATH_IS_SET=yes"
}

@test "build_context: rejects a metric name with characters outside the allowed set" {
  run_with_context '{"arguments":{"metric":"http rpm"}}'

  [ "$status" -eq 1 ]
  assert_contains "$output" "Invalid metric argument METRIC: 'http rpm'"
}

@test "build_context: rejects a period that is not a number" {
  run_with_context '{"arguments":{"metric":"http.rpm","period":"five"}}'

  [ "$status" -eq 1 ]
  assert_contains "$output" "Invalid metric argument PERIOD: 'five'"
}

@test "build_context: rejects a time range that is not an amount of time" {
  run_with_context '{"arguments":{"metric":"http.rpm","time_range":"an hour"}}'

  [ "$status" -eq 1 ]
  assert_contains "$output" "Invalid metric argument TIME_RANGE: 'an hour'"
}

@test "build_context: rejects an id that is not a plain identifier" {
  run_with_context '{"arguments":{"metric":"http.rpm","application_id":"26611171,26611172"}}'

  [ "$status" -eq 1 ]
  assert_contains "$output" "Invalid metric argument APPLICATION_ID"
}

@test "build_context: accepts the formats the metric scripts expect" {
  run_with_context '{"arguments":{"metric":"system.cpu_usage_percentage","period":"60","interval":"5m","time_range":"1h","start_time":"2026-11-28T00:00:00.000Z","end_time":"2026-11-28T01:00:00Z","application_id":"26611171","scope_id":"2075362883","deployment_id":"null","group_by":["scope_id","instance_id"]}}'

  [ "$status" -eq 0 ]
  assert_contains "$output" "METRIC_NAME=system.cpu_usage_percentage"
}
