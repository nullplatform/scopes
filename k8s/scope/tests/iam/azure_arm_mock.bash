#!/bin/bash
# Mock of curl for the Azure token endpoint and Azure Resource Manager, for the
# IAM.MODE azure tests.
#
#   azure_mock_setup                       call from setup()
#   azure_mock_route METHOD REGEX STATUS [BODY] [once]
#                                          answer requests whose ARM path matches
#                                          REGEX; the first matching route wins,
#                                          and a route marked once is used once
#   azure_mock_calls                       the ARM requests made, one per line:
#                                          "METHOD PATH BODY"
#
# A request no route matches gets a 404. The token endpoint always answers.

azure_mock_setup() {
  export AZURE_MOCK_DIR="$BATS_TEST_TMPDIR/azure-mock"
  mkdir -p "$AZURE_MOCK_DIR"
  : > "$AZURE_MOCK_DIR/routes"
  : > "$AZURE_MOCK_DIR/calls"

  export AZURE_TENANT_ID="tenant-0"
  export AZURE_CLIENT_ID="agent-client-id"
  export AZURE_CLIENT_SECRET=""
  export AZURE_MOCK_ISSUER="https://oidc.example.com/cluster-0/"

  # A workload identity token whose claims carry the cluster's issuer.
  local claims
  claims=$(printf '{"iss":"%s","sub":"system:serviceaccount:nullplatform-tools:nullplatform-agent"}' "$AZURE_MOCK_ISSUER" |
    base64 | tr -d '=\n' | tr '/+' '_-')
  export AZURE_FEDERATED_TOKEN_FILE="$AZURE_MOCK_DIR/token"
  printf 'e30.%s.signature' "$claims" > "$AZURE_FEDERATED_TOKEN_FILE"

  export AZURE_MI_CONFLICT_DELAY=0
  export -f curl
}

azure_mock_route() {
  printf '%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "${4:-}" "${5:-}" >> "$AZURE_MOCK_DIR/routes"
}

azure_mock_calls() {
  cat "$AZURE_MOCK_DIR/calls"
}

curl() {
  local method=GET url="" data=""
  while [ $# -gt 0 ]; do
    case "$1" in
      -X) method="$2"; shift 2 ;;
      --data-binary) data="$2"; shift 2 ;;
      -d | --data-urlencode | -H | -w) shift 2 ;;
      -K) [ "$2" = "-" ] && cat > "$AZURE_MOCK_DIR/last-config"; shift 2 ;;
      http*) url="$1"; shift ;;
      *) shift ;;
    esac
  done

  if [[ "$url" == *"/oauth2/v2.0/token" ]]; then
    printf '{"access_token":"arm-token"}\n200'
    return 0
  fi

  local path="${url#https://management.azure.com}" n=0 m re status body once
  printf '%s %s %s\n' "$method" "$path" "$data" >> "$AZURE_MOCK_DIR/calls"
  while IFS=$'\t' read -r m re status body once; do
    n=$((n + 1))
    if [[ "$m" == "$method" && "$path" =~ $re ]]; then
      if [[ "$once" == "once" ]]; then
        sed -i.bak "${n}d" "$AZURE_MOCK_DIR/routes"
      fi
      printf '%s\n%s' "$body" "$status"
      return 0
    fi
  done < "$AZURE_MOCK_DIR/routes"

  printf '{"error":{"code":"ResourceNotFound","message":"The resource was not found."}}\n404'
}
