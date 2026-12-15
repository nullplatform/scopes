#!/usr/bin/env bats

setup() {
  export PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"
  source "$PROJECT_ROOT/testing/assertions.sh"
  export DATADOG_API_KEY="api-key"
  export DATADOG_APP_KEY="app-key"
  export DATADOG_SITE="datadoghq.com"
}

run_build_context() {
  export CONTEXT="$1"
  run bash -c 'source "$1"; printf "DATADOG_SITE=%s\nDATADOG_API_KEY=%s\nMETRIC_NAME=%s\n" "$DATADOG_SITE" "$DATADOG_API_KEY" "$METRIC_NAME"' _ "$PROJECT_ROOT/datadog/metric/build_context"
}

@test "datadog metric build_context: rejects a metric name with characters outside the allowed set" {
  run_build_context '{"arguments":{"metric":"http rpm"}}'

  [ "$status" -eq 1 ]
  assert_contains "$output" "Invalid metric argument METRIC: 'http rpm'"
}

@test "datadog metric build_context: only the metric parameters are taken from the arguments" {
  run_build_context '{"arguments":{"metric":"http.rpm","datadog_site":"datadoghq.eu","datadog_api_key":"other-key"}}'

  [ "$status" -eq 0 ]
  assert_contains "$output" "DATADOG_SITE=datadoghq.com"
  assert_contains "$output" "DATADOG_API_KEY=api-key"
  assert_contains "$output" "METRIC_NAME=http.rpm"
}

@test "datadog metric build_context: rejects a period that is not a number" {
  run_build_context '{"arguments":{"metric":"http.rpm","period":"five"}}'

  [ "$status" -eq 1 ]
  assert_contains "$output" "Invalid metric argument PERIOD: 'five'"
}
