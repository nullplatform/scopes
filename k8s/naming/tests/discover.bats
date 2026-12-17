#!/usr/bin/env bats

setup() {
	export PROJECT_ROOT="$(cd "$BATS_TEST_DIRNAME/../../.." && pwd)"
	source "$PROJECT_ROOT/testing/assertions.sh"
	log() { if [ "$1" = "error" ]; then echo "$2" >&2; else echo "$2"; fi; }
	export -f log
	source "$PROJECT_ROOT/k8s/utils/get_config_value"
	source "$PROJECT_ROOT/k8s/naming/resolve_names"

	export CONTEXT="$(cat "$PROJECT_ROOT/k8s/naming/tests/fixtures/context-normal.json")"
	unset NAMING_STRATEGY
	unset NAMING_MAX_LENGTH

	export NP_NAME_SCOPE="production"
	export NP_NAME_APPLICATION="checkout-api"

	GOLDEN_DIR="$PROJECT_ROOT/k8s/naming/tests/goldens/normal"
}

golden_name() {
	yq -N "select(document_index == $2) | .metadata.name" "$GOLDEN_DIR/$1"
}

@test "np_naming_lookup: returns the object name for a deployment id" {
	kubectl() { [ "$1" = "get" ] && [ "$2" = "hpa" ] && echo "hpa-d-123456-789012"; }
	run np_naming_lookup hpa nullplatform 789012
	assert_equal "$output" "hpa-d-123456-789012"
}

@test "np_naming_lookup: not-found returns 2 and stays silent" {
	kubectl() {
		case "$*" in
			*"items[0]"*)
				echo 'error: error executing jsonpath "{.items[0].metadata.name}": array index out of bounds: index 0, length 0'
				return 1
				;;
			*) echo "" ;;
		esac
	}
	run np_naming_lookup hpa nullplatform 789012
	[ "$status" -eq 2 ]
	assert_equal "$output" ""
}

@test "np_naming_lookup: an unregistered resource type is not-found, not a failure" {
	kubectl() { echo "error: the server doesn't have a resource type \"$2\""; return 1; }
	run np_naming_lookup hpa nullplatform 789012
	[ "$status" -eq 2 ]
	assert_equal "$output" ""
}

@test "np_naming_lookup: a failed lookup returns 1, distinct from not-found" {
	kubectl() { echo "Error from server (Forbidden): ..."; return 1; }
	run np_naming_lookup hpa nullplatform 789012
	[ "$status" -eq 1 ]
	assert_equal "$output" ""
}

@test "np_naming_discover_blue: finds the main service by its main port" {
	kubectl() {
		case "$2" in
			service) cat "$PROJECT_ROOT/k8s/naming/tests/fixtures/svc-ids.json" ;;
			deployment) echo '{"items":[]}' ;;
		esac
	}
	result="$(np_naming_discover_blue nullplatform 789011 8080)"
	run jq -r .service <<< "$result"
	assert_equal "$output" "d-123456-789011"
}

@test "np_naming_discover_blue: finds a per-port GRPC service keyed by port number" {
	kubectl() {
		case "$2" in
			service) cat "$PROJECT_ROOT/k8s/naming/tests/fixtures/svc-ids.json" ;;
			deployment) echo '{"items":[]}' ;;
		esac
	}
	result="$(np_naming_discover_blue nullplatform 789011 8080)"
	run jq -r '.ports["9090"]' <<< "$result"
	assert_equal "$output" "d-123456-789011-grpc-9090"
}

@test "np_naming_discover_blue: finds a per-port HTTP service, which carries no port_type label" {
	kubectl() {
		case "$2" in
			service) cat "$PROJECT_ROOT/k8s/naming/tests/fixtures/svc-http-port.json" ;;
			deployment) echo '{"items":[]}' ;;
		esac
	}
	result="$(np_naming_discover_blue nullplatform 789011 8080)"
	run jq -r '.ports["9091"]' <<< "$result"
	assert_equal "$output" "d-123456-789011-http-9091"
}

@test "np_naming_discover_blue: the istio Service carries a deployment_id label like the plain one" {
	local istio_deployment_id plain_deployment_id
	istio_deployment_id="$(yq -N '.metadata.labels.deployment_id' "$GOLDEN_DIR/k8s-istio-service.yaml")"
	plain_deployment_id="$(yq -N 'select(document_index == 0) | .metadata.labels.deployment_id' "$GOLDEN_DIR/k8s-service.yaml")"
	assert_equal "$istio_deployment_id" "$plain_deployment_id"
}

@test "np_naming_discover_blue: returns empty fields when nothing matches" {
	kubectl() { echo '{"items":[]}'; }
	run np_naming_discover_blue nullplatform 789011 8080
	run jq -r .service <<< "$output"
	assert_equal "$output" ""
}

@test "np_naming_discover_blue: returns empty fields when there is no blue deployment" {
	kubectl() { echo '{"items":[]}'; }
	run np_naming_discover_blue nullplatform '' 8080
	run jq -r .service <<< "$output"
	assert_equal "$output" ""
}

@test "np_naming_discover_blue: finds a blue named by a different strategy" {
	kubectl() {
		case "$2" in
			service) cat "$PROJECT_ROOT/k8s/naming/tests/fixtures/svc-qualified.json" ;;
			deployment) echo '{"items":[]}' ;;
		esac
	}
	result="$(np_naming_discover_blue nullplatform 789011 8080)"
	run jq -r .service <<< "$result"
	assert_equal "$output" "checkout-api-production-789011"
}

@test "np_naming_discover_blue: a found blue resolves with status 0" {
	kubectl() {
		case "$2" in
			service) cat "$PROJECT_ROOT/k8s/naming/tests/fixtures/svc-ids.json" ;;
			deployment) echo '{"items":[]}' ;;
		esac
	}
	run np_naming_discover_blue nullplatform 789011 8080
	[ "$status" -eq 0 ]
}

@test "np_naming_discover_blue: a genuinely absent blue returns status 2, not found" {
	kubectl() { echo '{"items":[]}'; }
	run np_naming_discover_blue nullplatform 789011 8080
	[ "$status" -eq 2 ]
}

@test "np_naming_discover_blue: no active blue deployment returns status 2, not found" {
	kubectl() { echo '{"items":[]}'; }
	run np_naming_discover_blue nullplatform '' 8080
	[ "$status" -eq 2 ]
}

@test "np_naming_discover_blue: a failed service lookup returns status 1, distinct from not-found" {
	kubectl() {
		case "$2" in
			service) echo "Error from server (Forbidden): ..." >&2; return 1 ;;
			deployment) echo '{"items":[]}' ;;
		esac
	}
	run np_naming_discover_blue nullplatform 789011 8080
	[ "$status" -eq 1 ]
}

@test "np_naming_discover_blue: a failed deployment lookup returns status 1, distinct from not-found" {
	kubectl() {
		case "$2" in
			service) echo '{"items":[]}' ;;
			deployment) echo "Error from server (Forbidden): ..." >&2; return 1 ;;
		esac
	}
	run np_naming_discover_blue nullplatform 789011 8080
	[ "$status" -eq 1 ]
}

@test "np_naming_discover_scope: keeps the legacy name when the live Ingress is blue-green shaped" {
	local name; name="$(golden_name k8s-blue-green-ingress.yaml 0)"
	kubectl() { [ "$2" = "ingress" ] && echo "$name"; return 0; }
	run np_naming_discover_scope nullplatform 123456
	assert_equal "$output" "$name"
}

@test "np_naming_discover_scope: keeps the legacy name when the live Ingress is initial shaped" {
	local name; name="$(golden_name k8s-initial-ingress.yaml 0)"
	kubectl() { [ "$2" = "ingress" ] && echo "$name"; return 0; }
	run np_naming_discover_scope nullplatform 123456
	assert_equal "$output" "$name"
}

@test "np_naming_discover_scope: a per-port Ingress existing does not make it the main one, blue-green shape" {
	local port_name; port_name="$(golden_name k8s-blue-green-ingress.yaml 1)"
	kubectl() {
		case "$2" in
			ingress) echo "$port_name" ;;
			httproute) echo "" ;;
		esac
	}
	run np_naming_discover_scope nullplatform 123456
	[ "$status" -eq 2 ]
	assert_equal "$output" ""
}

@test "np_naming_discover_scope: a per-port Ingress existing does not make it the main one, initial shape" {
	local port_name; port_name="$(golden_name k8s-initial-ingress.yaml 1)"
	kubectl() {
		case "$2" in
			ingress) echo "$port_name" ;;
			httproute) echo "" ;;
		esac
	}
	run np_naming_discover_scope nullplatform 123456
	[ "$status" -eq 2 ]
	assert_equal "$output" ""
}

@test "np_naming_discover_scope: the main Ingress is picked out from among its own per-port siblings" {
	local main_name port_name
	main_name="$(golden_name k8s-blue-green-ingress.yaml 0)"
	port_name="$(golden_name k8s-blue-green-ingress.yaml 1)"
	kubectl() { [ "$2" = "ingress" ] && echo "$port_name $main_name"; return 0; }
	run np_naming_discover_scope nullplatform 123456
	assert_equal "$output" "$main_name"
}

@test "np_naming_discover_scope: a per-port Ingress named after the current pattern does not make it the main one" {
	local current="checkout-api-production-123456"
	local port_name="$current-grpc-9090"
	kubectl() {
		case "$2" in
			ingress) echo "$port_name" ;;
			httproute) echo "" ;;
		esac
	}
	run np_naming_discover_scope nullplatform 123456
	[ "$status" -eq 2 ]
	assert_equal "$output" ""
}

@test "np_naming_discover_scope: an orphaned per-port Ingress, no longer in additional_ports, does not become the main one" {
	local orphan_name; orphan_name="$(golden_name k8s-blue-green-ingress.yaml 2)"
	kubectl() {
		case "$2" in
			ingress) echo "$orphan_name" ;;
			httproute) echo "" ;;
		esac
	}
	run np_naming_discover_scope nullplatform 123456
	[ "$status" -eq 2 ]
	assert_equal "$output" ""
}

@test "np_naming_discover_scope: the main Ingress is picked out from an orphaned per-port sibling" {
	local main_name orphan_name
	main_name="$(golden_name k8s-blue-green-ingress.yaml 0)"
	orphan_name="$(golden_name k8s-blue-green-ingress.yaml 2)"
	kubectl() { [ "$2" = "ingress" ] && echo "$orphan_name $main_name"; return 0; }
	run np_naming_discover_scope nullplatform 123456
	assert_equal "$output" "$main_name"
}

@test "np_naming_discover_scope: an orphaned grpc port with no visibility suffix does not become the main one" {
	local current="checkout-api-production-123456"
	local orphan_name="$current-grpc-9999"
	kubectl() {
		case "$2" in
			ingress) echo "$orphan_name" ;;
			httproute) echo "" ;;
		esac
	}
	run np_naming_discover_scope nullplatform 123456
	[ "$status" -eq 2 ]
	assert_equal "$output" ""
}

@test "np_naming_is_port_name: matches a currently declared http per-port name" {
	run np_naming_is_port_name "k-8-s-production-123456-http-8081-internet-facing"
	[ "$status" -eq 0 ]
}

@test "np_naming_is_port_name: matches a currently declared grpc per-port name" {
	run np_naming_is_port_name "k-8-s-production-123456-grpc-9090-internet-facing"
	[ "$status" -eq 0 ]
}

@test "np_naming_is_port_name: matches an orphaned http per-port name with no visibility suffix" {
	run np_naming_is_port_name "k-8-s-production-123456-http-7777"
	[ "$status" -eq 0 ]
}

@test "np_naming_is_port_name: matches an orphaned grpc per-port name with a visibility suffix" {
	run np_naming_is_port_name "k-8-s-production-123456-grpc-7777-internal"
	[ "$status" -eq 0 ]
}

@test "np_naming_is_port_name: does not misclassify a main Ingress name" {
	run np_naming_is_port_name "k-8-s-production-123456-internet-facing"
	[ "$status" -eq 1 ]
}

@test "np_naming_is_port_name: a scope slug containing a hyphen and digits is not misclassified" {
	run np_naming_is_port_name "k-8-s-api-v2-123456-internet-facing"
	[ "$status" -eq 1 ]
}

@test "np_naming_discover_scope: falls through to HTTPRoute when the Ingress does not exist" {
	local name; name="$(golden_name k8s-istio-initial-httproute.yaml 0)"
	kubectl() {
		case "$2" in
			ingress) echo "" ;;
			httproute) echo "$name" ;;
		esac
	}
	run np_naming_discover_scope nullplatform 123456
	assert_equal "$output" "$name"
}

@test "np_naming_discover_scope: returns not-found when neither Ingress nor HTTPRoute exist" {
	kubectl() { echo ""; }
	run np_naming_discover_scope nullplatform 123456
	[ "$status" -eq 2 ]
	assert_equal "$output" ""
}

@test "np_naming_discover_scope: fails loudly when the Ingress lookup fails, instead of computing a fresh name" {
	kubectl() { [ "$2" = "ingress" ] && { echo "Error from server (Forbidden): ..."; return 1; }; }
	run np_naming_discover_scope nullplatform 123456
	[ "$status" -eq 1 ]
	assert_equal "$output" ""
}

@test "np_naming_discover_scope: fails loudly when the HTTPRoute lookup fails, instead of computing a fresh name" {
	kubectl() {
		case "$2" in
			ingress) echo "" ;;
			httproute) echo "Error from server (Forbidden): ..."; return 1 ;;
		esac
	}
	run np_naming_discover_scope nullplatform 123456
	[ "$status" -eq 1 ]
	assert_equal "$output" ""
}

@test "np_naming_discover_scope: an unregistered HTTPRoute type is not-found, not a failure" {
	kubectl() {
		case "$2" in
			ingress) echo "" ;;
			httproute) echo "error: the server doesn't have a resource type \"httproute\""; return 1 ;;
		esac
	}
	run np_naming_discover_scope nullplatform 123456
	[ "$status" -eq 2 ]
	assert_equal "$output" ""
}

@test "np_naming_discover_dns: keeps the legacy DNSEndpoint name from the golden" {
	local name; name="$(golden_name k8s-dns-endpoint.yaml 0)"
	kubectl() { [ "$2" = "dnsendpoint" ] && echo "$name"; return 0; }
	run np_naming_discover_dns nullplatform 123456
	assert_equal "$output" "$name"
}

@test "np_naming_discover_dns: returns not-found when nothing matches" {
	kubectl() {
		case "$*" in
			*"items[0]"*)
				echo 'error: error executing jsonpath "{.items[0].metadata.name}": array index out of bounds: index 0, length 0'
				return 1
				;;
			*) echo "" ;;
		esac
	}
	run np_naming_discover_dns nullplatform 123456
	[ "$status" -eq 2 ]
	assert_equal "$output" ""
}

@test "np_naming_discover_dns: fails loudly when kubectl fails, instead of computing a fresh name" {
	kubectl() { echo "Error from server (Forbidden): ..."; return 1; }
	run np_naming_discover_dns nullplatform 123456
	[ "$status" -eq 1 ]
	assert_equal "$output" ""
}

@test "np_naming_discover_dns: an unregistered DNSEndpoint type is not-found, not a failure" {
	kubectl() { echo "error: the server doesn't have a resource type \"dnsendpoint\""; return 1; }
	run np_naming_discover_dns nullplatform 123456
	[ "$status" -eq 2 ]
	assert_equal "$output" ""
}

@test "qualified: keeps an existing scope ingress name instead of renaming it" {
	export NAMING_STRATEGY=qualified
	local name; name="$(golden_name k8s-blue-green-ingress.yaml 0)"
	kubectl() { [ "$2" = "ingress" ] && echo "$name"; return 0; }
	names="$(np_naming_resolve 2>/dev/null)"
	run jq -r .scope_ingress <<< "$names"
	assert_equal "$output" "$name"
}

@test "qualified: keeps a custom-era ingress name when the strategy changes to qualified" {
	export NAMING_STRATEGY=qualified
	local custom_name="payments-checkout-api-123456"
	kubectl() { [ "$2" = "ingress" ] && echo "$custom_name"; return 0; }
	names="$(np_naming_resolve 2>/dev/null)"
	run jq -r .scope_ingress <<< "$names"
	assert_equal "$output" "$custom_name"
}

@test "custom: keeps a qualified-era ingress name when the strategy changes to custom" {
	export NAMING_STRATEGY=custom
	export NAMING_SCOPE_PATTERN="{.namespace.slug}-{.scope.slug}-{.scope.id}"
	local qualified_name="checkout-api-production-123456"
	kubectl() { [ "$2" = "ingress" ] && echo "$qualified_name"; return 0; }
	names="$(np_naming_resolve 2>/dev/null)"
	run jq -r .scope_ingress <<< "$names"
	assert_equal "$output" "$qualified_name"
}

@test "qualified: keeps an existing per-port ingress name instead of renaming it" {
	export NAMING_STRATEGY=qualified
	local legacy_port_name="k-8-s-production-123456-grpc-9090-internet-facing"
	kubectl() { [ "$2" = "ingress" ] && echo "$legacy_port_name"; return 0; }
	names="$(np_naming_resolve 2>/dev/null)"
	run jq -r '.additional_ports[0].ingress_name' <<< "$names"
	assert_equal "$output" "$legacy_port_name"
}

@test "ids: keeps a qualified-era scope ingress name when the strategy changes back to ids" {
	export NAMING_STRATEGY=ids
	local qualified_name="checkout-api-production-123456"
	kubectl() { [ "$2" = "ingress" ] && echo "$qualified_name"; return 0; }
	names="$(np_naming_resolve 2>/dev/null)"
	run jq -r .scope_ingress <<< "$names"
	assert_equal "$output" "$qualified_name"
}

@test "ids: keeps a qualified-era per-port ingress name when the strategy changes back to ids" {
	export NAMING_STRATEGY=ids
	kubectl() { [ "$2" = "ingress" ] && echo "checkout-api-production-123456 checkout-api-production-123456-grpc-9090"; return 0; }
	names="$(np_naming_resolve 2>/dev/null)"
	run jq -r '.additional_ports[0].ingress_name' <<< "$names"
	assert_equal "$output" "checkout-api-production-123456-grpc-9090"
}

@test "ids: keeps a qualified-era DNSEndpoint name when the strategy changes back to ids" {
	export NAMING_STRATEGY=ids
	export DNS_TYPE=external_dns
	kubectl() {
		case "$2" in
			dnsendpoint) echo "checkout-api-production-123456-dns" ;;
			ingress) echo "checkout-api-production-123456" ;;
		esac
	}
	names="$(np_naming_resolve 2>/dev/null)"
	run jq -r .scope_dns <<< "$names"
	assert_equal "$output" "checkout-api-production-123456-dns"
}

@test "ids: a visibility change still renames the scope ingress, as the ids formula dictates" {
	export NAMING_STRATEGY=ids
	kubectl() { [ "$2" = "ingress" ] && echo "k-8-s-production-123456-internal"; return 0; }
	names="$(np_naming_resolve 2>/dev/null)"
	run jq -r .scope_ingress <<< "$names"
	assert_equal "$output" "k-8-s-production-123456-internet-facing"
}

@test "ids: an ids-era name from another visibility does not freeze the per-port ingress either" {
	export NAMING_STRATEGY=ids
	kubectl() { [ "$2" = "ingress" ] && echo "k-8-s-production-123456-internal k-8-s-production-123456-grpc-9090-internal"; return 0; }
	names="$(np_naming_resolve 2>/dev/null)"
	run jq -r '.additional_ports[0].ingress_name' <<< "$names"
	assert_equal "$output" "k-8-s-production-123456-grpc-9090-internet-facing"
}

@test "ids: computes the formula names when the cluster has no scope objects" {
	export NAMING_STRATEGY=ids
	kubectl() { echo ""; }
	names="$(np_naming_resolve)"
	assert_equal "$(jq -r .scope_ingress <<< "$names")" "k-8-s-production-123456-internet-facing"
	assert_equal "$(jq -r '.additional_ports[0].ingress_name' <<< "$names")" "k-8-s-production-123456-grpc-9090-internet-facing"
	assert_equal "$(jq -r .deployment <<< "$names")" "d-123456-789012"
}

@test "ids: a frozen ingress name does not freeze the deployment or the cert name" {
	export NAMING_STRATEGY=ids
	kubectl() { [ "$2" = "ingress" ] && echo "checkout-api-production-123456"; return 0; }
	names="$(np_naming_resolve 2>/dev/null)"
	assert_equal "$(jq -r .deployment <<< "$names")" "d-123456-789012"
	assert_equal "$(jq -r .serving_cert <<< "$names")" "d-123456"
}

@test "qualified: computes a scope ingress name when none exists" {
	export NAMING_STRATEGY=qualified
	kubectl() { echo ""; }
	names="$(np_naming_resolve)"
	run jq -r .scope_ingress <<< "$names"
	assert_equal "$output" "checkout-api-production-123456"
}

@test "qualified: a frozen ingress name does not freeze the deployment name" {
	export NAMING_STRATEGY=qualified
	local name; name="$(golden_name k8s-blue-green-ingress.yaml 0)"
	kubectl() { [ "$2" = "ingress" ] && echo "$name"; return 0; }
	names="$(np_naming_resolve 2>/dev/null)"
	run jq -r .deployment <<< "$names"
	assert_equal "$output" "checkout-api-production-789012"
}

@test "qualified: DNS_TYPE route53 never queries the DNSEndpoint" {
	export NAMING_STRATEGY=qualified
	export DNS_TYPE=route53
	local calls="$BATS_TEST_TMPDIR/kubectl.log"
	: > "$calls"
	kubectl() {
		echo "$*" >> "$calls"
		echo ""
	}
	run np_naming_resolve
	[ "$status" -eq 0 ]
	run grep -c dnsendpoint "$calls"
	assert_equal "$output" "0"
}

@test "qualified: unset DNS_TYPE never queries the DNSEndpoint" {
	export NAMING_STRATEGY=qualified
	unset DNS_TYPE
	local calls="$BATS_TEST_TMPDIR/kubectl.log"
	: > "$calls"
	kubectl() {
		echo "$*" >> "$calls"
		echo ""
	}
	run np_naming_resolve
	[ "$status" -eq 0 ]
	run grep -c dnsendpoint "$calls"
	assert_equal "$output" "0"
}

@test "qualified: keeps an existing DNSEndpoint name instead of renaming it" {
	export NAMING_STRATEGY=qualified
	export DNS_TYPE=external_dns
	local dns_name; dns_name="$(golden_name k8s-dns-endpoint.yaml 0)"
	kubectl() {
		case "$2" in
			ingress) echo "" ;;
			dnsendpoint) echo "$dns_name" ;;
		esac
	}
	names="$(np_naming_resolve 2>/dev/null)"
	run jq -r .scope_dns <<< "$names"
	assert_equal "$output" "$dns_name"
}

@test "qualified: computes a scope dns name when none exists" {
	export NAMING_STRATEGY=qualified
	export DNS_TYPE=external_dns
	kubectl() { echo ""; }
	names="$(np_naming_resolve)"
	run jq -r .scope_dns <<< "$names"
	assert_equal "$output" "checkout-api-production-123456-dns"
}

@test "qualified: keeping an existing name is logged" {
	export NAMING_STRATEGY=qualified
	local name; name="$(golden_name k8s-initial-ingress.yaml 0)"
	kubectl() { [ "$2" = "ingress" ] && echo "$name"; return 0; }
	run np_naming_resolve
	assert_contains "$output" "✅ Keeping the existing scope object name '$name'"
}

@test "qualified: keeping an existing DNS name is logged" {
	export NAMING_STRATEGY=qualified
	export DNS_TYPE=external_dns
	local dns_name; dns_name="$(golden_name k8s-dns-endpoint.yaml 0)"
	kubectl() {
		case "$2" in
			ingress) echo "" ;;
			dnsendpoint) echo "$dns_name" ;;
		esac
	}
	run np_naming_resolve
	assert_contains "$output" "✅ Keeping the existing scope DNS object name '$dns_name'"
}

@test "qualified: the resolved JSON on stdout stays valid when an existing name is kept" {
	export NAMING_STRATEGY=qualified
	export DNS_TYPE=external_dns
	local name dns_name
	name="$(golden_name k8s-initial-ingress.yaml 0)"
	dns_name="$(golden_name k8s-dns-endpoint.yaml 0)"
	kubectl() {
		case "$2" in
			ingress) echo "$name" ;;
			dnsendpoint) echo "$dns_name" ;;
		esac
	}
	names="$(np_naming_resolve 2>/dev/null)"
	run jq -e . <<< "$names"
	[ "$status" -eq 0 ]
}

@test "qualified: a failed ingress lookup fails resolve instead of computing a fresh name" {
	export NAMING_STRATEGY=qualified
	kubectl() { [ "$2" = "ingress" ] && { echo "Error from server (Forbidden): ..."; return 1; }; }
	run np_naming_resolve
	[ "$status" -eq 1 ]
	assert_contains "$output" "❌ Could not check the cluster for the scope's existing Kubernetes object name"
	assert_contains "$output" "💡 Possible causes:"
	assert_contains "$output" "   - The cluster API server is unreachable"
	assert_contains "$output" "   - RBAC denies reading ingress/httproute in namespace 'nullplatform'"
	assert_contains "$output" "🔧 How to fix:"
	assert_contains "$output" "   • Verify cluster connectivity and RBAC for ingress/httproute"
}

@test "qualified: a failed dnsendpoint lookup fails resolve instead of computing a fresh name" {
	export NAMING_STRATEGY=qualified
	export DNS_TYPE=external_dns
	kubectl() {
		case "$2" in
			ingress) echo "" ;;
			dnsendpoint) echo "Error from server (Forbidden): ..."; return 1 ;;
		esac
	}
	run np_naming_resolve
	[ "$status" -eq 1 ]
	assert_contains "$output" "❌ Could not check the cluster for the scope's existing DNSEndpoint name"
	assert_contains "$output" "💡 Possible causes:"
	assert_contains "$output" "   - The cluster API server is unreachable"
	assert_contains "$output" "   - RBAC denies reading dnsendpoint in namespace 'nullplatform'"
	assert_contains "$output" "🔧 How to fix:"
	assert_contains "$output" "   • Verify cluster connectivity and RBAC for dnsendpoint"
}

@test "np_naming_discover_service_account: returns the service account labelled with the scope id" {
	kubectl() { [ "$2" = "serviceaccount" ] && [[ "$*" == *"scope_id=123456"* ]] && echo "nullplatform-scopes-123456"; return 0; }
	run np_naming_discover_service_account nullplatform 123456
	[ "$status" -eq 0 ]
	assert_equal "$output" "nullplatform-scopes-123456"
}

@test "np_naming_discover_service_account: returns not-found when no service account carries the label" {
	kubectl() { echo ""; }
	run np_naming_discover_service_account nullplatform 123456
	[ "$status" -eq 2 ]
	assert_equal "$output" ""
}

@test "np_naming_discover_service_account: a failed lookup returns 1, distinct from not-found" {
	kubectl() { echo "Error from server (Forbidden): ..."; return 1; }
	run np_naming_discover_service_account nullplatform 123456
	[ "$status" -eq 1 ]
}

@test "np_naming_resolve: ids keeps the name of an existing service account of the scope" {
	kubectl() { [ "$2" = "serviceaccount" ] && echo "nullplatform-scopes-123456"; return 0; }
	names="$(np_naming_resolve)"
	run jq -r '.service_account' <<< "$names"
	assert_equal "$output" "nullplatform-scopes-123456"
}

@test "np_naming_resolve: qualified keeps the name of an existing service account of the scope" {
	export NAMING_STRATEGY=qualified
	kubectl() { [ "$2" = "serviceaccount" ] && echo "nullplatform-scopes-123456"; return 0; }
	names="$(np_naming_resolve)"
	run jq -r '.service_account, .scope_ingress' <<< "$names"
	assert_equal "$(echo "$output" | sed -n 1p)" "nullplatform-scopes-123456"
	assert_equal "$(echo "$output" | sed -n 2p)" "checkout-api-production-123456"
}

@test "np_naming_resolve: fails loudly when the service account lookup fails, instead of computing a fresh name" {
	kubectl() { if [ "$2" = "serviceaccount" ]; then echo "Error from server (Forbidden): ..."; return 1; fi; echo ""; }
	run np_naming_resolve
	[ "$status" -ne 0 ]
	assert_contains "$output" "serviceaccount"
}
