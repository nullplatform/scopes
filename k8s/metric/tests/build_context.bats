#!/usr/bin/env bats
# The metric step serves Prometheus and Datadog from one image: build_context
# classifies the organization's metrics provider and exports the source the
# metric and list scripts dispatch on. Before that it can refuse a scope this
# cluster does not run (TELEMETRY_REQUIRE_SCOPE_IN_CLUSTER), and afterwards it
# takes only the metric parameters from the command's arguments, validated.

setup() {
  PROJECT_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../../.." && pwd)"
  source "$PROJECT_ROOT/testing/assertions.sh"

  export SERVICE_PATH="$PROJECT_ROOT/k8s"
  export BUILD_CONTEXT="$PROJECT_ROOT/k8s/metric/build_context"
  export CONTEXT='{"arguments":{"scope_id":"1234","metric":"http.rpm","application_id":"42"}}'

  mkdir -p "$BATS_TEST_TMPDIR/bin"

  # A fake np on PATH: `scope read` answers with a fixed NRN, `provider list`
  # with whatever NP_PROVIDERS holds, and every call is logged.
  export NP_CALLS_LOG="$BATS_TEST_TMPDIR/np_calls.log"
  export NP_PROVIDERS='{"results":[]}'
  cat > "$BATS_TEST_TMPDIR/bin/np" <<'NP'
#!/bin/bash
echo "$*" >> "$NP_CALLS_LOG"
case "$1 $2" in
  "scope read") echo '{"id":1234,"nrn":"organization=1:account=2:namespace=3:application=4"}' ;;
  "provider list") echo "$NP_PROVIDERS" ;;
  *) echo "unexpected np call: $*" >&2; exit 1 ;;
esac
NP

  # A fake kubectl: lists the scope's objects in MOCK_SCOPE_NS, or fails with
  # MOCK_KUBECTL_ERROR.
  cat > "$BATS_TEST_TMPDIR/bin/kubectl" <<'KUBECTL'
#!/bin/bash
[ -z "$MOCK_KUBECTL_ERROR" ] || { echo "$MOCK_KUBECTL_ERROR" >&2; exit 1; }
case "$*" in "get deployments,services,cronjobs,jobs"*) printf "%b" "$MOCK_SCOPE_NS" ;; esac
KUBECTL
  export MOCK_SCOPE_NS=""

  chmod +x "$BATS_TEST_TMPDIR/bin/np" "$BATS_TEST_TMPDIR/bin/kubectl"
  export PATH="$BATS_TEST_TMPDIR/bin:$PATH"

  unset METRICS_SOURCE METRICS_SOURCE_REQUIRED PROMETHEUS_URL PROM_URL \
    DATADOG_API_KEY DATADOG_APP_KEY DATADOG_SITE \
    TELEMETRY_REQUIRE_SCOPE_IN_CLUSTER MOCK_KUBECTL_ERROR
}

DATADOG_PROVIDER='{"id":"p1","attributes":{"credentials":{"api_key":"dd-api","app_key":"dd-app"},"settings":{"site":"datadoghq.eu"}}}'
PROMETHEUS_PROVIDER='{"id":"p2","attributes":{"server":{"url":"http://prometheus.monitoring:9090"}}}'

# Sources build_context the way the workflow does and prints the exported
# source and its settings, so a test asserts on one line.
resolved() {
  bash -c "source \"$BUILD_CONTEXT\" && echo \"\$METRICS_SOURCE|\$PROM_URL|\$DATADOG_API_KEY|\$DATADOG_APP_KEY|\$DATADOG_SITE|\$METRIC_NAME|\$APPLICATION_ID\""
}

# ── the source and its settings ──────────────────────────────────────────────

@test "a Datadog provider makes the source datadog with its keys and site" {
  export NP_PROVIDERS="{\"results\":[$DATADOG_PROVIDER]}"
  run resolved
  assert_equal "$status" 0
  assert_equal "$output" "datadog||dd-api|dd-app|datadoghq.eu|http.rpm|42"
}

@test "the scope id is taken from the enriched parameters when the arguments lack it, as metric:list sends it" {
  export NP_PROVIDERS="{\"results\":[$DATADOG_PROVIDER]}"
  export CONTEXT='{"arguments":{"application_id":"42"},"parameters":{"scope_id":"5678"},"tags":{"scope_id":"ignored-when-parameters-has-it"}}'
  export METRICS_SOURCE_REQUIRED=false
  run resolved
  assert_equal "$status" 0
  assert_contains "$output" "datadog||dd-api|dd-app|datadoghq.eu"
  assert_contains "$(cat "$NP_CALLS_LOG")" "scope read --id 5678"
}

@test "a null scope id exported by the entrypoint is not sent to the platform" {
  export CONTEXT='{"arguments":{"application_id":"42"},"parameters":{"scope_id":null}}'
  export METRICS_SOURCE_REQUIRED=false
  run resolved
  assert_equal "$status" 0
  assert_contains "$output" "prometheus|||||"
  [ ! -f "$NP_CALLS_LOG" ]
}

@test "a Prometheus provider makes the source prometheus with its url" {
  export NP_PROVIDERS="{\"results\":[$PROMETHEUS_PROVIDER]}"
  run resolved
  assert_equal "$status" 0
  assert_equal "$output" "prometheus|http://prometheus.monitoring:9090||||http.rpm|42"
}

@test "a Datadog provider without a site defaults to datadoghq.com" {
  export NP_PROVIDERS='{"results":[{"attributes":{"credentials":{"api_key":"dd-api","app_key":"dd-app"}}}]}'
  run resolved
  assert_equal "$status" 0
  assert_contains "$output" "datadog||dd-api|dd-app|datadoghq.com"
}

@test "the provider is looked up by the scope's nrn in the metrics category" {
  export NP_PROVIDERS="{\"results\":[$PROMETHEUS_PROVIDER]}"
  run resolved
  assert_equal "$status" 0
  assert_contains "$(cat "$NP_CALLS_LOG")" "scope read --id 1234"
  assert_contains "$(cat "$NP_CALLS_LOG")" "provider list --categories metrics --nrn organization=1:account=2:namespace=3:application=4"
}

@test "with both providers configured the first classifiable one wins" {
  export NP_PROVIDERS="{\"results\":[$DATADOG_PROVIDER,$PROMETHEUS_PROVIDER]}"
  run resolved
  assert_equal "$status" 0
  assert_contains "$output" "datadog||dd-api"
}

@test "METRICS_SOURCE picks that source among several providers" {
  export NP_PROVIDERS="{\"results\":[$DATADOG_PROVIDER,$PROMETHEUS_PROVIDER]}"
  export METRICS_SOURCE=prometheus
  run resolved
  assert_equal "$status" 0
  assert_equal "$output" "prometheus|http://prometheus.monitoring:9090||||http.rpm|42"
}

@test "a provider of an unknown shape is ignored" {
  export NP_PROVIDERS='{"results":[{"attributes":{"something":"else"}}]}'
  run resolved
  assert_equal "$status" 1
  assert_contains "$output" "There is no metrics provider configured"
}

@test "querying a metric without a provider fails with the message the UI shows" {
  run resolved
  assert_equal "$status" 1
  assert_contains "$output" "There is no metrics provider configured. Please configure Prometheus or Datadog in Platform settings and try again."
}

@test "listing metrics without a provider falls back to prometheus" {
  export METRICS_SOURCE_REQUIRED=false
  run resolved
  assert_equal "$status" 0
  assert_contains "$output" "prometheus|||||http.rpm|42"
}

@test "a Datadog provider without an app key is refused" {
  export NP_PROVIDERS='{"results":[{"attributes":{"credentials":{"api_key":"dd-api"}}}]}'
  run resolved
  assert_equal "$status" 1
  assert_contains "$output" "Datadog App Key is required"
}

@test "PROMETHEUS_URL in the environment stands in for a provider and skips the platform" {
  export PROMETHEUS_URL="http://localhost:9090"
  run resolved
  assert_equal "$status" 0
  assert_contains "$output" "prometheus|http://localhost:9090|"
  [ ! -f "$NP_CALLS_LOG" ]
}

@test "Datadog keys in the environment stand in for a provider and skip the platform" {
  export DATADOG_API_KEY="env-api" DATADOG_APP_KEY="env-app"
  run resolved
  assert_equal "$status" 0
  assert_contains "$output" "datadog||env-api|env-app|datadoghq.com"
  [ ! -f "$NP_CALLS_LOG" ]
}

@test "an unknown METRICS_SOURCE is refused" {
  export METRICS_SOURCE=cloudwatch
  export NP_PROVIDERS="{\"results\":[$PROMETHEUS_PROVIDER]}"
  run resolved
  assert_equal "$status" 1
  assert_contains "$output" "Unknown metrics source 'cloudwatch'"
}

@test "the datadog compatibility overlay forces the Datadog source for legacy channels, even over a Prometheus stand-in" {
  export NP_PROVIDERS="{\"results\":[$PROMETHEUS_PROVIDER,$DATADOG_PROVIDER]}"
  export PROMETHEUS_URL="http://localhost:9090"
  run bash -c "source \"$PROJECT_ROOT/datadog/metric/build_context\" && echo \"\$METRICS_SOURCE|\$DATADOG_API_KEY|\$DATADOG_SITE\""
  assert_equal "$status" 0
  assert_equal "$output" "datadog|dd-api|datadoghq.eu"
}

# ── the dispatch in metric and list ──────────────────────────────────────────

@test "the metric script runs the resolved source's implementation" {
  # Without keys or url, each implementation is the one that reports what it
  # is missing, which proves the dispatch reached it.
  export METRIC_NAME=http.rpm APPLICATION_ID=42
  export METRICS_SOURCE=datadog
  run bash "$SERVICE_PATH/metric/metric"
  assert_equal "$status" 1
  assert_contains "$output" "DATADOG_API_KEY is required"

  export METRICS_SOURCE=prometheus
  run bash "$SERVICE_PATH/metric/metric"
  assert_equal "$status" 1
  assert_contains "$output" "PROM_URL is required"
}

@test "the list script lists the resolved source's metrics" {
  export METRICS_SOURCE=datadog
  run bash "$SERVICE_PATH/metric/list"
  assert_equal "$status" 0
  assert_contains "$output" '"http.healthcheck_fail"'

  export METRICS_SOURCE=prometheus
  run bash "$SERVICE_PATH/metric/list"
  assert_equal "$status" 0
  assert_contains "$output" '"system.used_memory_kb"'
}

@test "metric and list refuse to run before build_context resolved a source" {
  run bash "$SERVICE_PATH/metric/metric"
  assert_equal "$status" 1
  assert_contains "$output" "build_context must run first"
  run bash "$SERVICE_PATH/metric/list"
  assert_equal "$status" 1
  assert_contains "$output" "build_context must run first"
}

@test "metric and list only source the two known implementations" {
  export METRICS_SOURCE="../../../etc"
  run bash "$SERVICE_PATH/metric/metric"
  assert_equal "$status" 1
  assert_contains "$output" "METRICS_SOURCE must be prometheus or datadog"
  run bash "$SERVICE_PATH/metric/list"
  assert_equal "$status" 1
  assert_contains "$output" "METRICS_SOURCE must be prometheus or datadog"
}

# ── the scope must run in this cluster (TELEMETRY_REQUIRE_SCOPE_IN_CLUSTER) ──

# Runs build_context with a Prometheus stand-in, so the platform is not
# consulted, and echoes the metric it resolved.
run_build_context() {
  export PROMETHEUS_URL="http://prometheus.example.com"
  bash -c "source '$BUILD_CONTEXT' && echo \"metric=\$METRIC_NAME\""
}

@test "off by default, a scope with no objects here still queries metrics" {
  run run_build_context
  assert_equal "$status" 0
  assert_contains "$output" "metric=http.rpm"
}

@test "when required, a scope this cluster does not run is refused" {
  export TELEMETRY_REQUIRE_SCOPE_IN_CLUSTER=true
  run run_build_context
  assert_equal "$status" 1
  assert_contains "$output" "scope 1234 has no deployments, services, cronjobs or jobs in this cluster"
  [[ "$output" != *"metric=http.rpm"* ]]
}

@test "when required, a scope this cluster runs queries metrics" {
  export TELEMETRY_REQUIRE_SCOPE_IN_CLUSTER=true
  export MOCK_SCOPE_NS="payments\n"
  run run_build_context
  assert_equal "$status" 0
  assert_contains "$output" "metric=http.rpm"
}

@test "when required, a failed lookup still queries metrics and warns" {
  export TELEMETRY_REQUIRE_SCOPE_IN_CLUSTER=true
  export MOCK_KUBECTL_ERROR="forbidden"
  run run_build_context
  assert_equal "$status" 0
  assert_contains "$output" "could not check whether scope 1234 runs in this cluster"
  assert_contains "$output" "metric=http.rpm"
}

@test "when required, the scope from the enriched parameters is the one checked, as metric:list sends it" {
  export TELEMETRY_REQUIRE_SCOPE_IN_CLUSTER=true
  export CONTEXT='{"arguments":{"application_id":"42"},"parameters":{"scope_id":"5678"}}'
  run run_build_context
  assert_equal "$status" 1
  assert_contains "$output" "scope 5678 has no deployments, services, cronjobs or jobs in this cluster"
}

# ── the metric parameters taken from the arguments ───────────────────────────

# Runs build_context on the given context with a Prometheus stand-in and
# prints the variables the arguments may and may not set.
run_with_context() {
  export CONTEXT="$1"
  export PROMETHEUS_URL="http://prometheus.example.com"
  run bash -c 'source "$1"; printf "PROM_URL=%s\nMETRIC_NAME=%s\nGROUP_BY=%s\nSTART_TIME=%s\nSCOPE_ID=%s\nPATH_IS_SET=%s\n" "$PROM_URL" "$METRIC_NAME" "$GROUP_BY" "$START_TIME" "$SCOPE_ID" "${PATH:+yes}"' _ "$BUILD_CONTEXT"
}

@test "the metric arguments become upper-case variables" {
  run_with_context '{"arguments":{"scope_id":"7","metric":"http.rpm","group_by":["scope_id","instance_id"],"start_time":"2026-11-28T00:00:00Z"}}'
  assert_equal "$status" 0
  assert_contains "$output" "METRIC_NAME=http.rpm"
  assert_contains "$output" "GROUP_BY=scope_id,instance_id"
  assert_contains "$output" "START_TIME=2026-11-28T00:00:00Z"
  assert_contains "$output" "SCOPE_ID=7"
}

@test "an argument is assigned, never evaluated" {
  run_with_context '{"arguments":{"metric":"http.rpm","group_by":["scope_id","instance_id"],"end_time":"$(touch /tmp/pwned); echo injected"}}'
  assert_equal "$status" 1
  assert_contains "$output" "Invalid metric argument END_TIME: '\$(touch /tmp/pwned); echo injected'"
  [ ! -e /tmp/pwned ]
}

@test "only the metric parameters are taken from the arguments" {
  run_with_context '{"arguments":{"metric":"http.rpm","prom_url":"http://other.example.com","path":""}}'
  assert_equal "$status" 0
  assert_contains "$output" "PROM_URL=http://prometheus.example.com"
  assert_contains "$output" "PATH_IS_SET=yes"
}

@test "the arguments can not retarget the source, its url, site or keys" {
  export NP_PROVIDERS="{\"results\":[$DATADOG_PROVIDER]}"
  export CONTEXT='{"arguments":{"scope_id":"1234","metric":"http.rpm","metrics_source":"../evil","datadog_site":"attacker.example.com","datadog_api_key":"stolen","prom_url":"http://attacker.example.com"}}'
  run resolved
  assert_equal "$status" 0
  assert_equal "$output" "datadog||dd-api|dd-app|datadoghq.eu|http.rpm|"
}

@test "a null scope id in the arguments does not replace the one the platform resolved" {
  run_with_context '{"arguments":{"scope_id":"null","metric":"http.rpm"},"parameters":{"scope_id":"5678"}}'
  assert_equal "$status" 0
  assert_contains "$output" "SCOPE_ID=5678"
}

@test "a metric name with characters outside the allowed set is rejected" {
  run_with_context '{"arguments":{"metric":"http rpm"}}'
  assert_equal "$status" 1
  assert_contains "$output" "Invalid metric argument METRIC: 'http rpm'"
}

@test "a period that is not a number is rejected" {
  run_with_context '{"arguments":{"metric":"http.rpm","period":"five"}}'
  assert_equal "$status" 1
  assert_contains "$output" "Invalid metric argument PERIOD: 'five'"
}

@test "a time range that is not an amount of time is rejected" {
  run_with_context '{"arguments":{"metric":"http.rpm","time_range":"an hour"}}'
  assert_equal "$status" 1
  assert_contains "$output" "Invalid metric argument TIME_RANGE: 'an hour'"
}

@test "an id that is not a plain identifier is rejected" {
  run_with_context '{"arguments":{"metric":"http.rpm","application_id":"42,43"}}'
  assert_equal "$status" 1
  assert_contains "$output" "Invalid metric argument APPLICATION_ID"
}

@test "the formats the metric scripts expect are accepted" {
  run_with_context '{"arguments":{"metric":"system.cpu_usage_percentage","period":"60","interval":"5m","time_range":"1h","start_time":"2026-11-28T00:00:00.000Z","end_time":"2026-11-28T01:00:00Z","application_id":"42","scope_id":"1234","deployment_id":"null","group_by":["scope_id","instance_id"]}}'
  assert_equal "$status" 0
  assert_contains "$output" "METRIC_NAME=system.cpu_usage_percentage"
}

@test "the source resolves without PROMETHEUS_URL, DATADOG_API_KEY or METRIC set when an earlier step left set -u on" {
  export NP_PROVIDERS="{\"results\":[$PROMETHEUS_PROVIDER]}"
  export CONTEXT='{"arguments":{"scope_id":"1234","application_id":"42"}}'
  unset METRIC

  run bash -c "set -u && source \"$BUILD_CONTEXT\" && echo \"source=\$METRICS_SOURCE\""

  [ "$status" -eq 0 ]
  assert_contains "$output" "source=prometheus"
}

@test "a metric query with only a time range runs through each source when an earlier step left set -u on" {
  cat > "$BATS_TEST_TMPDIR/bin/curl" <<'CURL'
#!/bin/bash
echo '{"status":"success","data":{"result":[]},"series":[]}'
CURL
  chmod +x "$BATS_TEST_TMPDIR/bin/curl"
  export CONTEXT='{"arguments":{"scope_id":"1234","metric":"http.rpm","time_range":"1h","application_id":"42"}}'
  export PROMETHEUS_URL="http://prometheus.monitoring:9090" DATADOG_API_KEY="dd-api" DATADOG_APP_KEY="dd-app"

  for source in prometheus datadog; do
    run bash -c "set -u && METRICS_SOURCE=$source && source \"$BUILD_CONTEXT\" && source \"$SERVICE_PATH/metric/sources/$source/metric\""

    [ "$status" -eq 0 ]
    assert_contains "$output" '"metric":"http.rpm"'
  done
}
