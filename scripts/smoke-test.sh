#!/usr/bin/env bash
# S5 smoke test for Shlink behind Nomad + Consul.
# Run it after deploy and after every failure drill.
set -u

H="${SHLINK_URL:-http://localhost:8080}"
KEY="${SHLINK_API_KEY:-intern-dev-api-key-0001}"
CONSUL="${CONSUL_URL:-http://localhost:8500}"
SLUG="${SMOKE_SLUG:-smoke}"
FAIL=0

pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; FAIL=1; }

echo "== 1. Consul health =="
critical=$(curl -s "$CONSUL/v1/health/state/critical")
if [ "$critical" = "[]" ] || [ -z "$critical" ]; then
  pass "no critical checks in Consul"
else
  fail "critical checks found: $critical"
fi

app_status=$(curl -s "$CONSUL/v1/health/checks/shlink-app" \
  | grep -oE '"Status":[[:space:]]*"[a-z]+"' | head -n1 | cut -d'"' -f4)
if [ "$app_status" = "passing" ]; then
  pass "shlink-app check is passing"
else
  fail "shlink-app check is '${app_status:-unknown}'"
fi

echo "== 2. App health endpoint =="
health=$(curl -s "$H/rest/health")
echo "$health"
if echo "$health" | grep -q '"status":"pass"'; then
  pass "/rest/health returns pass"
else
  fail "/rest/health did not return pass"
fi

echo "== 3. Create short URL '$SLUG' =="
create=$(curl -s -w '\n%{http_code}' -X POST "$H/rest/v3/short-urls" \
  -H "X-Api-Key: $KEY" -H "Content-Type: application/json" \
  -d "{\"longUrl\":\"https://example.com\",\"customSlug\":\"$SLUG\"}")
body=$(echo "$create" | sed '$d')
code=$(echo "$create" | tail -n1)
echo "HTTP $code: $body"
if [ "$code" = "200" ] || echo "$body" | grep -qiE 'already exists|already in use|non-unique-slug'; then
  pass "short URL '$SLUG' exists"
else
  fail "could not create short URL '$SLUG'"
fi

echo "== 4. Redirect =="
redirect=$(curl -s -o /dev/null -w '%{http_code} %{redirect_url}' "$H/$SLUG")
echo "$redirect"
if echo "$redirect" | grep -q '^302 https://example.com'; then
  pass "short URL redirects to https://example.com"
else
  fail "short URL did not redirect with 302"
fi

echo "== 5. Visits =="
visits=$(curl -s -H "X-Api-Key: $KEY" "$H/rest/v3/short-urls/$SLUG/visits")
echo "$visits"
total=$(echo "$visits" | grep -o '"totalItems":[0-9]*' | head -n1 | cut -d: -f2)
if [ -n "$total" ] && [ "$total" -ge 1 ]; then
  pass "visits totalItems = $total"
else
  fail "visits totalItems is missing or 0"
fi

echo
if [ "$FAIL" -eq 0 ]; then
  echo "SMOKE TEST: ALL PASSED"
else
  echo "SMOKE TEST: SOME CHECKS FAILED"
fi
exit "$FAIL"
