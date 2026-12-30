#!/usr/bin/env bats

setup() {
  export PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../../../../.." && pwd)"
  source "$PROJECT_ROOT/testing/assertions.sh"
  log() { if [ "$1" = "error" ]; then echo "$2" >&2; else echo "$2"; fi; }
  export -f log

  export SCRIPT="$PROJECT_ROOT/k8s/deployment/networking/gateway/cleanup_service_to_service"
  export KUBECTL_LOG="$BATS_TEST_TMPDIR/kubectl.log"
  export EXISTING_FIXTURE=""
  export LIST_FAILS=""
  export DELETE_FAILS=""
  export INGRESS_FILE="$BATS_TEST_TMPDIR/ingress.yaml"
  printf 'kind: HTTPRoute\n' > "$INGRESS_FILE"

  export CONTEXT='{
    "k8s_namespace": "apps",
    "scope": {"id": 123, "capabilities": {"additional_ports": [{"port": 8081, "type": "HTTP"}]}},
    "main_http_port": 8080,
    "names": {"stable_service": "checkout-api-production"},
    "service_to_service": {"enabled": true}
  }'

  kubectl() {
    echo "$*" >> "$KUBECTL_LOG"
    case "$1" in
      get)
        [ -n "$LIST_FAILS" ] && { echo "Warning: client-side throttling"; echo "${LIST_ERROR:-Error from server (Forbidden): httproutes is forbidden}" >&2; return 1; }
        [ -n "$EXISTING_FIXTURE" ] && printf '%s\n' $EXISTING_FIXTURE
        return 0 ;;
      delete)
        [ -n "$DELETE_FAILS" ] && { echo "Error from server (Forbidden): cannot delete" >&2; return 1; }
        shift
        local object
        for object in "$@"; do
          case "$object" in
            service/*) echo "service \"${object#*/}\" deleted" ;;
            httproute/*) echo "httproute.gateway.networking.k8s.io \"${object#*/}\" deleted" ;;
          esac
        done ;;
    esac
  }
  export -f kubectl

  for helper in np_scope_step_begin np_scope_step_end np_scope_failure np_scope_k8s_deleted; do
    eval "$helper() { :; }"
    export -f "$helper"
  done
}

mock_tracing() {
  export TRACE_LOG="$BATS_TEST_TMPDIR/trace.log"
  for helper in np_scope_step_begin np_scope_step_end np_scope_failure np_scope_k8s_deleted; do
    eval "$helper() { echo \"$helper \$*\" >> \"\$TRACE_LOG\"; }"
    export -f "$helper"
  done
}

@test "cleanup_service_to_service: lists the scope's objects by label and deletes nothing when they are all rendered" {
  export EXISTING_FIXTURE="Service/checkout-api-production HTTPRoute/checkout-api-production-http-8080 HTTPRoute/checkout-api-production-http-8081"

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 0 ]
  assert_equal "$(cat "$KUBECTL_LOG")" 'get service,httproute -n apps -l nullplatform.io/stable-service=true,scope_id=123 -o jsonpath={range .items[*]}{.kind}/{.metadata.name}{"\n"}{end}'
  assert_equal "$output" ""
}

@test "cleanup_service_to_service: does nothing when the scope never had the objects" {
  export CONTEXT=$(echo "$CONTEXT" | jq 'del(.service_to_service)')

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 0 ]
  assert_equal "$(cat "$KUBECTL_LOG")" 'get service,httproute -n apps -l nullplatform.io/stable-service=true,scope_id=123 -o jsonpath={range .items[*]}{.kind}/{.metadata.name}{"\n"}{end}'
}

@test "cleanup_service_to_service: deletes every object once the feature is disabled" {
  export CONTEXT=$(echo "$CONTEXT" | jq 'del(.service_to_service)')
  export EXISTING_FIXTURE="Service/checkout-api-production HTTPRoute/checkout-api-production-http-8080"

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 0 ]
  local expected
  expected=$(cat <<'EOF'
get service,httproute -n apps -l nullplatform.io/stable-service=true,scope_id=123 -o jsonpath={range .items[*]}{.kind}/{.metadata.name}{"\n"}{end}
delete service/checkout-api-production httproute/checkout-api-production-http-8080 -n apps --ignore-not-found
EOF
)
  assert_equal "$(cat "$KUBECTL_LOG")" "$expected"
  expected=$(cat <<'EOF'
⚠️  Cluster-local URLs are off for this scope, but it still has: service/checkout-api-production httproute/checkout-api-production-http-8080
📝 Removing cluster-local URL objects this scope no longer renders: service/checkout-api-production httproute/checkout-api-production-http-8080
✅ Removed stale cluster-local URL objects: service/checkout-api-production httproute/checkout-api-production-http-8080
EOF
)
  assert_equal "$output" "$expected"
}

@test "cleanup_service_to_service: deletes only the route of a removed port" {
  export EXISTING_FIXTURE="Service/checkout-api-production HTTPRoute/checkout-api-production-http-8080 HTTPRoute/checkout-api-production-http-8081 HTTPRoute/checkout-api-production-http-9000"

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 0 ]
  local expected
  expected=$(cat <<'EOF'
📝 Removing cluster-local URL objects this scope no longer renders: httproute/checkout-api-production-http-9000
✅ Removed stale cluster-local URL objects: httproute/checkout-api-production-http-9000
EOF
)
  assert_equal "$output" "$expected"
  expected=$(cat <<'EOF'
get service,httproute -n apps -l nullplatform.io/stable-service=true,scope_id=123 -o jsonpath={range .items[*]}{.kind}/{.metadata.name}{"\n"}{end}
delete httproute/checkout-api-production-http-9000 -n apps --ignore-not-found
EOF
)
  assert_equal "$(cat "$KUBECTL_LOG")" "$expected"
}

@test "cleanup_service_to_service: keeps the grpc route of a GRPC port and deletes its old http route" {
  export CONTEXT=$(echo "$CONTEXT" | jq '.scope.capabilities.additional_ports += [{"port": 9090, "type": "GRPC"}]')
  export EXISTING_FIXTURE="Service/checkout-api-production HTTPRoute/checkout-api-production-http-8080 HTTPRoute/checkout-api-production-http-8081 HTTPRoute/checkout-api-production-grpc-9090 HTTPRoute/checkout-api-production-http-9090"

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 0 ]
  local expected
  expected=$(cat <<'EOF'
📝 Removing cluster-local URL objects this scope no longer renders: httproute/checkout-api-production-http-9090
✅ Removed stale cluster-local URL objects: httproute/checkout-api-production-http-9090
EOF
)
  assert_equal "$output" "$expected"
  expected=$(cat <<'EOF'
get service,httproute -n apps -l nullplatform.io/stable-service=true,scope_id=123 -o jsonpath={range .items[*]}{.kind}/{.metadata.name}{"\n"}{end}
delete httproute/checkout-api-production-http-9090 -n apps --ignore-not-found
EOF
)
  assert_equal "$(cat "$KUBECTL_LOG")" "$expected"
}

@test "cleanup_service_to_service: a failed listing only warns" {
  export LIST_FAILS=1

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 0 ]
  local expected
  expected=$(cat <<'EOF'
⚠️  Could not list the scope's cluster-local URL objects, skipping their cleanup: Error from server (Forbidden): httproutes is forbidden
EOF
)
  assert_equal "$output" "$expected"
}

@test "cleanup_service_to_service: a failed delete fails the deployment with hints" {
  export EXISTING_FIXTURE="HTTPRoute/checkout-api-production-http-9000"
  export DELETE_FAILS=1

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 1 ]
  local expected
  expected=$(cat <<'EOF'
📝 Removing cluster-local URL objects this scope no longer renders: httproute/checkout-api-production-http-9000
❌ Could not remove the stale cluster-local URL objects: Error from server (Forbidden): cannot delete
💡 Possible causes:
   - The cluster API server is unreachable
   - RBAC denies deleting services or httproutes in namespace 'apps'
🔧 How to fix:
   - Verify RBAC: kubectl auth can-i delete httproutes -n apps
   - Delete them by hand: kubectl delete httproute/checkout-api-production-http-9000 -n apps
EOF
)
  assert_equal "$output" "$expected"
}

@test "cleanup_service_to_service: traces the removal in its own step" {
  mock_tracing
  export EXISTING_FIXTURE="HTTPRoute/checkout-api-production-http-9000"

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 0 ]
  local expected
  expected=$(cat <<'EOF'
📝 Removing cluster-local URL objects this scope no longer renders: httproute/checkout-api-production-http-9000
✅ Removed stale cluster-local URL objects: httproute/checkout-api-production-http-9000
EOF
)
  assert_equal "$output" "$expected"
  assert_equal "$(cat "$TRACE_LOG")" 'np_scope_step_begin remove-stale-service-to-service --title Remove stale cluster-local URL objects
np_scope_k8s_deleted apps httproute.gateway.networking.k8s.io "checkout-api-production-http-9000" deleted
np_scope_step_end 0'
}

@test "cleanup_service_to_service: opens no trace step when there is nothing to remove" {
  mock_tracing

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 0 ]
  [ ! -f "$TRACE_LOG" ]
}

@test "cleanup_service_to_service: a deployment delete removes every object, even with the feature enabled" {
  export EXISTING_FIXTURE="Service/checkout-api-production HTTPRoute/checkout-api-production-http-8080"
  export SERVICE_TO_SERVICE_REMOVE_ALL=true

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 0 ]
  local expected
  expected=$(cat <<'EOF'
📝 Removing cluster-local URL objects this scope no longer renders: service/checkout-api-production httproute/checkout-api-production-http-8080
✅ Removed stale cluster-local URL objects: service/checkout-api-production httproute/checkout-api-production-http-8080
EOF
)
  assert_equal "$output" "$expected"
  expected=$(cat <<'EOF'
get service,httproute -n apps -l nullplatform.io/stable-service=true,scope_id=123 -o jsonpath={range .items[*]}{.kind}/{.metadata.name}{"\n"}{end}
delete service/checkout-api-production httproute/checkout-api-production-http-8080 -n apps --ignore-not-found
EOF
)
  assert_equal "$(cat "$KUBECTL_LOG")" "$expected"
}

@test "cleanup_service_to_service: the delete workflow runs it in remove-all mode" {
  run yq -r '.steps[] | select(.file == "$SERVICE_PATH/deployment/networking/gateway/cleanup_service_to_service") | .configuration.SERVICE_TO_SERVICE_REMOVE_ALL' "$PROJECT_ROOT/k8s/deployment/workflows/delete.yaml"

  [ "$status" -eq 0 ]
  assert_equal "$output" "true"
}

@test "cleanup_service_to_service: keeps stale objects while blue still serves, warning when the feature is off" {
  export CONTEXT=$(echo "$CONTEXT" | jq 'del(.service_to_service)')
  export EXISTING_FIXTURE="Service/checkout-api-production HTTPRoute/checkout-api-production-http-8080"
  export SERVICE_TO_SERVICE_KEEP_PREVIOUS=true

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 0 ]
  assert_equal "$(cat "$KUBECTL_LOG")" 'get service,httproute -n apps -l nullplatform.io/stable-service=true,scope_id=123 -o jsonpath={range .items[*]}{.kind}/{.metadata.name}{"\n"}{end}'
  local expected
  expected=$(cat <<'EOF'
⚠️  Cluster-local URLs are off for this scope, but it still has: service/checkout-api-production httproute/checkout-api-production-http-8080
📋 Keeping service/checkout-api-production httproute/checkout-api-production-http-8080 until finalize or rollback, the previous deployment still serves through them
EOF
)
  assert_equal "$output" "$expected"
}

@test "cleanup_service_to_service: keeps the route of a removed port while blue still serves" {
  export EXISTING_FIXTURE="Service/checkout-api-production HTTPRoute/checkout-api-production-http-8080 HTTPRoute/checkout-api-production-http-8081 HTTPRoute/checkout-api-production-http-9000"
  export SERVICE_TO_SERVICE_KEEP_PREVIOUS=true

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 0 ]
  assert_equal "$(cat "$KUBECTL_LOG")" 'get service,httproute -n apps -l nullplatform.io/stable-service=true,scope_id=123 -o jsonpath={range .items[*]}{.kind}/{.metadata.name}{"\n"}{end}'
  assert_equal "$output" '📋 Keeping httproute/checkout-api-production-http-9000 until finalize or rollback, the previous deployment still serves through them'
}

@test "cleanup_service_to_service: a renamed stable name deletes every object of the old name" {
  export CONTEXT=$(echo "$CONTEXT" | jq '.names.stable_service = "checkout"')
  export EXISTING_FIXTURE="Service/checkout HTTPRoute/checkout-http-8080 HTTPRoute/checkout-http-8081 Service/checkout-api-production HTTPRoute/checkout-api-production-http-8080 HTTPRoute/checkout-api-production-http-8081"

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 0 ]
  local expected
  expected=$(cat <<'EOF'
📝 Removing cluster-local URL objects this scope no longer renders: service/checkout-api-production httproute/checkout-api-production-http-8080 httproute/checkout-api-production-http-8081
✅ Removed stale cluster-local URL objects: service/checkout-api-production httproute/checkout-api-production-http-8080 httproute/checkout-api-production-http-8081
EOF
)
  assert_equal "$output" "$expected"
  expected=$(cat <<'EOF'
get service,httproute -n apps -l nullplatform.io/stable-service=true,scope_id=123 -o jsonpath={range .items[*]}{.kind}/{.metadata.name}{"\n"}{end}
delete service/checkout-api-production httproute/checkout-api-production-http-8080 httproute/checkout-api-production-http-8081 -n apps --ignore-not-found
EOF
)
  assert_equal "$(cat "$KUBECTL_LOG")" "$expected"
}

@test "cleanup_service_to_service: a renamed stable name keeps the old objects while blue still serves" {
  export CONTEXT=$(echo "$CONTEXT" | jq '.names.stable_service = "checkout"')
  export EXISTING_FIXTURE="Service/checkout HTTPRoute/checkout-http-8080 HTTPRoute/checkout-http-8081 Service/checkout-api-production HTTPRoute/checkout-api-production-http-8080 HTTPRoute/checkout-api-production-http-8081"
  export SERVICE_TO_SERVICE_KEEP_PREVIOUS=true

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 0 ]
  assert_equal "$output" '📋 Keeping service/checkout-api-production httproute/checkout-api-production-http-8080 httproute/checkout-api-production-http-8081 until finalize or rollback, the previous deployment still serves through them'
  assert_equal "$(cat "$KUBECTL_LOG")" 'get service,httproute -n apps -l nullplatform.io/stable-service=true,scope_id=123 -o jsonpath={range .items[*]}{.kind}/{.metadata.name}{"\n"}{end}'
}

@test "cleanup_service_to_service: a deployment delete fails when it cannot list the objects, so the name is not left taken" {
  export SERVICE_TO_SERVICE_REMOVE_ALL=true
  export LIST_FAILS=1

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 1 ]
  local expected
  expected=$(cat <<'EOF'
❌ Could not list the scope's cluster-local URL objects: Error from server (Forbidden): httproutes is forbidden
💡 Possible causes:
   - The cluster API server is unreachable
   - RBAC denies listing services or httproutes in namespace 'apps'
🔧 How to fix:
   - Verify RBAC: kubectl auth can-i list httproutes -n apps
   - Or delete them by hand: kubectl delete service,httproute -n apps -l nullplatform.io/stable-service=true,scope_id=123
EOF
)
  assert_equal "$output" "$expected"
}

@test "cleanup_service_to_service: a deployment delete without the HTTPRoute CRD has nothing to remove" {
  export SERVICE_TO_SERVICE_REMOVE_ALL=true
  export LIST_FAILS=1
  export LIST_ERROR='error: the server doesn'"'"'t have a resource type "httproute"'

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 0 ]
  assert_equal "$output" ""
}

@test "cleanup_service_to_service: a rollback only warns when the delete fails" {
  export EXISTING_FIXTURE="HTTPRoute/checkout-api-production-http-9000"
  export DELETE_FAILS=1
  export SERVICE_TO_SERVICE_WARN_ONLY=true

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 0 ]
  local expected
  expected=$(cat <<'EOF'
📝 Removing cluster-local URL objects this scope no longer renders: httproute/checkout-api-production-http-9000
⚠️  Could not remove the stale cluster-local URL objects, continuing the rollback: Error from server (Forbidden): cannot delete
EOF
)
  assert_equal "$output" "$expected"
}

@test "cleanup_service_to_service: does nothing for an Ingress scope" {
  printf 'kind: Ingress\n' > "$INGRESS_FILE"
  export EXISTING_FIXTURE="HTTPRoute/checkout-api-production-http-9000"

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 0 ]
  [ ! -f "$KUBECTL_LOG" ]
}

@test "cleanup_service_to_service: finds the manifest once apply_templates moved it to apply/" {
  mkdir -p "$BATS_TEST_TMPDIR/apply"
  mv "$INGRESS_FILE" "$BATS_TEST_TMPDIR/apply/"
  export EXISTING_FIXTURE="HTTPRoute/checkout-api-production-http-9000"

  run bash -c 'source "$SCRIPT"'

  [ "$status" -eq 0 ]
  assert_contains "$output" "✅ Removed stale cluster-local URL objects: httproute/checkout-api-production-http-9000"
}
