#!/usr/bin/env bash

set -euo pipefail

REPO_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

EXPECTED_ENDPOINT="badhost:1234"
FLAG_FILE="docker-compose/opentelemetry-demo/src/flagd/demo.flagd.json"

require_command() {
  local command_name="$1"
  if ! command -v "$command_name" >/dev/null 2>&1; then
    printf 'Missing required command: %s\n' "$command_name" >&2
    exit 2
  fi
}

env_value() {
  local key="$1"
  local value

  value="$(sed -n "s/^${key}=//p" .env | tail -1)"
  value="${value#\'}"
  value="${value%\'}"
  value="${value#\"}"
  value="${value%\"}"
  printf '%s' "$value"
}

require_command docker
require_command http
require_command jq
require_command rg

if [[ "$(jq -r '.flags.cartFailure.defaultVariant' "$FLAG_FILE")" != "on" ]]; then
  printf 'cartFailure must be on for this regression test.\n' >&2
  exit 2
fi

docker compose exec -T frontend /nodejs/bin/node -e '
  fetch("http://frontend:8080/api/cart", {
    method: "DELETE",
    headers: {"content-type": "application/json"},
    body: JSON.stringify({userId: "valkey-endpoint-log-regression"})
  }).then(async response => {
    console.log(`HTTP ${response.status}`);
    console.log(await response.text());
  }).catch(error => {
    console.error(error);
    process.exit(1);
  });
'

cart_logs=""
for _attempt in {1..10}; do
  cart_logs="$(docker compose logs --since=15s cart 2>&1)"
  if printf '%s\n' "$cart_logs" | rg -q "$EXPECTED_ENDPOINT"; then
    break
  fi
  sleep 1
done

if ! printf '%s\n' "$cart_logs" | rg -q "$EXPECTED_ENDPOINT"; then
  printf 'FAIL: Cart logs do not identify %s.\n' "$EXPECTED_ENDPOINT" >&2
  printf '%s\n' "$cart_logs" \
    | rg "Wasn't able to connect to Valkey|Can't access cart storage" >&2 || true
  exit 1
fi

printf 'PASS: Cart logs identify %s.\n' "$EXPECTED_ENDPOINT"

opensearch_user="$(env_value OPENSEARCH_USER)"
opensearch_password="$(env_value OPENSEARCH_PASSWORD)"
opensearch_port="$(env_value OPENSEARCH_PORT)"
search_url="https://localhost:${opensearch_port}/logs-otel-v1-*/_search"
search_payload="$(
  jq -cn '
    {
      size: 50,
      sort: [{time: {order: "desc"}}],
      query: {
        match_phrase: {
          "resource.attributes.service.name": "cart"
        }
      }
    }
  '
)"

for _attempt in {1..20}; do
  search_response="$(
    http \
      --verify=no \
      --check-status \
      --ignore-stdin \
      --body \
      --auth "${opensearch_user}:${opensearch_password}" \
      --raw "$search_payload" \
      POST "$search_url"
  )"

  if jq -e \
    --arg endpoint "$EXPECTED_ENDPOINT" \
    '.hits.hits[]._source | select(.attributes.valkeyEndpoints == $endpoint)' \
    >/dev/null <<<"$search_response"; then
    indexed_log="$(
      jq -r \
        --arg endpoint "$EXPECTED_ENDPOINT" \
        '
          .hits.hits[]._source
          | select(.attributes.valkeyEndpoints == $endpoint)
          | "\(.body) | endpoint=\(.attributes.valkeyEndpoints)"
        ' \
        <<<"$search_response" \
        | head -1
    )"
    printf 'PASS: OpenSearch indexed structured log: %s\n' "$indexed_log"
    exit 0
  fi

  sleep 2
done

printf 'FAIL: OpenSearch did not index attributes.valkeyEndpoints=%s.\n' \
  "$EXPECTED_ENDPOINT" >&2
exit 1
