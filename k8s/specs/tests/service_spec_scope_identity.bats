#!/usr/bin/env bats

setup() {
  REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../../.." && pwd)"
  export NRN="organization=1:account=2"

  if ! command -v gomplate >/dev/null 2>&1; then
    skip "gomplate not installed"
  fi
}

scope_identity() {
  gomplate -f "$REPO_ROOT/$1/specs/service-spec.json.tpl" | jq -S '.attributes.schema.properties.scope_identity'
}

@test "service spec: k8s declares scope_identity as a read-only attribute" {
  run scope_identity k8s
  [ "$status" -eq 0 ]
  [ "$(echo "$output" | jq -r .readOnly)" = "true" ]
  [ "$(echo "$output" | jq -r .export)" = "false" ]
  [ "$(echo "$output" | jq -c '.properties | keys')" = '["client_id","name","namespace","principal_id","resource_id"]' ]
}

@test "service spec: scheduled_task declares the same scope_identity as k8s" {
  k8s=$(scope_identity k8s)
  run scope_identity scheduled_task
  [ "$status" -eq 0 ]
  [ "$output" != "null" ]
  [ "$output" = "$k8s" ]
}
