set -euo pipefail

STALWART_URL=http://stalwart.mail.svc:8080
export STALWART_URL

curl -fsSLo /tmp/cli.tar.xz "https://github.com/stalwartlabs/cli/releases/download/${CLI_VERSION}/stalwart-cli-x86_64-unknown-linux-musl.tar.xz"
echo "${CLI_SHA256}  /tmp/cli.tar.xz" | sha256sum -c -
tar -xJf /tmp/cli.tar.xz -C /tmp
cli=$(find /tmp -name stalwart-cli -type f | head -n1)

sed "s|\${SMTP2GO_USERNAME}|${SMTP2GO_USERNAME}|g" /plan/plan.ndjson > /tmp/plan.ndjson

wait_ready() {
  until curl -fs -m 5 -o /dev/null "$STALWART_URL/healthz/ready"; do sleep 5; done
}

restart_stalwart() {
  kubectl -n mail rollout restart deployment/stalwart
  kubectl -n mail rollout status deployment/stalwart --timeout=10m
  wait_ready
}

drop_recovery() {
  kubectl -n mail delete secret stalwart-recovery --ignore-not-found
  restart_stalwart
}

if ! kubectl -n mail get secret stalwart-api-key >/dev/null 2>&1; then
  trap drop_recovery EXIT
  recovery_password=$(head -c 32 /dev/urandom | base64 | tr -dc 'A-Za-z0-9')
  kubectl -n mail delete secret stalwart-recovery --ignore-not-found
  kubectl -n mail create secret generic stalwart-recovery --from-literal=STALWART_RECOVERY_ADMIN="admin:${recovery_password}"
  restart_stalwart

  STALWART_USER=admin STALWART_PASSWORD="$recovery_password" "$cli" apply --file /tmp/plan.ndjson
  provisioner_id=$(STALWART_USER=admin STALWART_PASSWORD="$recovery_password" "$cli" query Account --json \
    | jq -r 'select(.emailAddress == "provisioner@mail.luukblankenstijn.nl") | .id')
  api_key=$(curl -fsS -u "admin:${recovery_password}" -H 'Content-Type: application/json' \
    -d "{\"using\":[\"urn:ietf:params:jmap:core\",\"urn:stalwart:jmap\"],\"methodCalls\":[[\"x:ApiKey/set\",{\"accountId\":\"${provisioner_id}\",\"create\":{\"k\":{\"description\":\"Flux plan job\"}}},\"0\"]]}" \
    "$STALWART_URL/jmap" | jq -er '.methodResponses[0][1].created.k.secret')
  kubectl -n mail create secret generic stalwart-api-key --from-literal=token="$api_key"
  trap - EXIT
  kubectl -n mail delete secret stalwart-recovery
fi

STALWART_TOKEN=$(kubectl -n mail get secret stalwart-api-key -o jsonpath='{.data.token}' | base64 -d)
export STALWART_TOKEN
wait_ready
"$cli" apply --file /tmp/plan.ndjson
restart_stalwart
