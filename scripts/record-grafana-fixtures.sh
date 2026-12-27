#!/bin/bash
# record-grafana-fixtures.sh [tag, default 13.4.1]: what a real Grafana answers when a silence is made, looked for, read
# and ended, recorded for the tests of GrafanaClient. It starts a throwaway Grafana in Docker on 127.0.0.1, with a
# made-up admin password and a made-up label, and removes it at the end. Then it runs GrafanaLiveTests against the
# same Grafana, and exits with that test's result. Needs docker, curl and jq, and for the test Xcode: where xcode-select
# doesn't point at it, call this with DEVELOPER_DIR set, as docs/ARCHITECTURE.md says under "Build and signing".
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
TAG=${1:-13.4.1}
OUT=Core/Tests/ResticBarCoreTests/Fixtures
NAME=resticbar-grafana-fixtures-$$
W=$(mktemp -d)
ADMIN=made-up-$RANDOM$RANDOM
trap 'docker rm --force --volumes "$NAME" >/dev/null 2>&1; rm -r "$W"' EXIT
docker run --detach --rm --name "$NAME" --publish 127.0.0.1::3000 --env GF_SECURITY_ADMIN_USER=admin \
  --env "GF_SECURITY_ADMIN_PASSWORD=$ADMIN" "grafana/grafana:$TAG" >/dev/null || { echo "RECORD: docker run failed"; exit 1; }
URL=http://$(docker port "$NAME" 3000/tcp | head -n 1)
API=$URL/api/alertmanager/grafana/api/v2
admin() { curl -sS --max-time 20 -u "admin:$ADMIN" -H 'Content-Type: application/json' "$@"; }
# Until the part of Grafana that keeps silences answers, which can be a moment after its health page does.
for _ in $(seq 150); do [ "$(admin -o /dev/null -w '%{http_code}' "$API/silences" 2>/dev/null)" = 200 ] && break; sleep 0.4; done
curl -fsS --max-time 5 "$URL/api/health" | jq -r '"RECORD: Grafana " + .version' || { echo "RECORD: Grafana didn't answer"; exit 1; }
ACCOUNT=$(admin -X POST --data '{"name": "fixtures", "role": "Editor"}' "$URL/api/serviceaccounts" | jq -r .id)
admin -X POST --data '{"name": "fixtures"}' "$URL/api/serviceaccounts/$ACCOUNT/tokens" | jq -r .key > "$W/token"
case $(cat "$W/token") in glsa_*) ;; *) echo "RECORD: no token"; exit 1 ;; esac
printf 'Authorization: Bearer %s\n' "$(cat "$W/token")" > "$W/header"
at() { date -u -v "+${1}M" +%Y-%m-%dT%H:%M:%SZ; }
record() { # a name, then curl's arguments: the answer's body goes to <name>.json and its status to <name>.status
  local name=$1; shift
  curl -sS --max-time 20 -H @"$W/header" -H 'Content-Type: application/json' -o "$W/$name.json" -w '%{http_code}\n' "$@" > "$W/$name.status" \
    || { echo "RECORD: $name: no answer"; exit 1; }
  echo "RECORD: $name: $(cat "$W/$name.status")"
}
BODY=$(jq -n --arg from "$(at 0)" --arg to "$(at 5)" '{matchers: [{name: "resticbar_fixture", value: "made-up", isRegex: false, isEqual: true}],
  startsAt: $from, endsAt: $to, createdBy: "ResticBar", comment: "Backups paused in ResticBar on example-mac until 2026-01-08 15:00 UTC"}')
NOBODY=00000000-0000-4000-8000-000000000000
record grafana-silence-made -X POST --data "$BODY" "$API/silences"
SILENCE=$(jq -r .silenceID "$W/grafana-silence-made.json")
record grafana-silences-list "$API/silences"
record grafana-silence-active "$API/silence/$SILENCE"
record grafana-silence-ended -X DELETE "$API/silence/$SILENCE"
record grafana-silence-expired "$API/silence/$SILENCE"
record grafana-silence-ended-again -X DELETE "$API/silence/$SILENCE"
record grafana-silence-unknown -X DELETE "$API/silence/$NOBODY"
record grafana-silence-unknown-read "$API/silence/$NOBODY"
printf 'Authorization: Bearer glsa_made_up\n' > "$W/header"
record grafana-wrong-token "$API/silences"
[ "$(cat "$W/grafana-silence-made.status")" = 202 ] && [ "$(cat "$W/grafana-silence-ended.status")" = 200 ] \
  && [ "$(cat "$W/grafana-silences-list.status")" = 200 ] && [ "$(cat "$W/grafana-wrong-token.status")" = 401 ] \
  || { echo "RECORD: an answer isn't what the client is built for. Nothing was copied"; exit 1; }
if grep -l -F -e "$(cat "$W/token")" -e "$ADMIN" "$W"/grafana-*; then echo "RECORD: a recording holds the token or the password. Nothing was copied"; exit 1; fi
cp "$W"/grafana-*.json "$W"/grafana-*.status "$OUT/" && echo "RECORD: copied $(ls "$W"/grafana-*.json | wc -l | tr -d ' ') answers"
RESTICBAR_LIVE_GRAFANA=$URL RESTICBAR_LIVE_GRAFANA_TOKEN_FILE=$W/token swift test --package-path Core --filter GrafanaLiveTests > "$W/live.log" 2>&1
LIVE=$?
echo "RECORD: live test exit=$LIVE, $(grep -E 'Executed [0-9]+ tests?' "$W/live.log" | tail -n 1)"
[ "$LIVE" -eq 0 ] || grep -E 'error|failed' "$W/live.log" | head -n 20
exit "$LIVE"
