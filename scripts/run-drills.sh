#!/usr/bin/env bash
# Runs failure drills 1-3 from DRILLS.md on the Shlink Nomad VM.
# Saves the raw output to results/drill-<n>-<timestamp>.txt.
# After it finishes, fill the "Actual" and "Recovery time" columns in DRILLS.md.
set -u

CONSUL="${CONSUL_URL:-http://localhost:8500}"
SHLINK="${SHLINK_URL:-http://localhost:8080}"
KEY="${SHLINK_API_KEY:-intern-dev-api-key-0001}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RESULTS_DIR="${RESULTS_DIR:-$SCRIPT_DIR/../results}"
STAMP="$(date +%Y%m%d-%H%M%S)"
mkdir -p "$RESULTS_DIR"

have() { command -v "$1" >/dev/null 2>&1; }

check_status() {
  curl -s "$CONSUL/v1/health/checks/$1" \
    | grep -oE '"Status":[[:space:]]*"[a-z]+"' | head -n1 | cut -d'"' -f4
}

container() {
  docker ps -q --filter "name=$1" | head -n1
}

# wait_for <seconds> <service> <status>: waits until the check matches.
# Prints elapsed seconds. Returns 1 on timeout.
wait_for() {
  local limit="$1" service="$2" want="$3" start now status
  start=$(date +%s)
  while :; do
    status=$(check_status "$service")
    if [ "$status" = "$want" ]; then
      now=$(date +%s)
      echo $((now - start))
      return 0
    fi
    now=$(date +%s)
    if [ $((now - start)) -ge "$limit" ]; then
      echo "timeout after ${limit}s (status=$status)"
      return 1
    fi
    sleep 2
  done
}

snapshot() {
  echo "--- Consul critical checks ---"
  curl -s "$CONSUL/v1/health/state/critical"
  echo
  echo "--- Check statuses ---"
  for s in shlink-db shlink-redis shlink-app shlink-web; do
    echo "$s: $(check_status "$s")"
  done
  echo "--- Docker containers ---"
  docker ps --filter name=shlink- --format 'table {{.Names}}\t{{.Status}}'
  echo "--- Nomad job status ---"
  if have nomad; then
    nomad job status shlink
  else
    echo "nomad CLI not found"
  fi
}

finish_drill() {
  local file="$1"
  echo
  echo "Saved output: $file"
}

# Drill 1: alive but unresponsive (paused containers). No Nomad restart expected.
drill1() {
  local file="$RESULTS_DIR/drill-1-$STAMP.txt" t_crit t_rec ids
  echo "=== Drill 1: paused containers ===" | tee "$file"
  ids=$(docker ps -q --filter name=shlink-)
  if [ -z "$ids" ]; then
    echo "No shlink containers are running. Deploy the job first." | tee -a "$file"
    return 1
  fi
  echo "Pausing containers: $ids" | tee -a "$file"
  # shellcheck disable=SC2086
  docker pause $ids >/dev/null

  t_crit=$(wait_for 40 shlink-app critical)
  echo "Time to critical: ${t_crit}s" | tee -a "$file"
  echo "Waiting 30s total, as in DRILLS.md..." | tee -a "$file"
  sleep 30
  snapshot | tee -a "$file"

  echo "--- Unpausing containers ---" | tee -a "$file"
  # shellcheck disable=SC2086
  docker unpause $ids >/dev/null
  t_rec=$(wait_for 60 shlink-app passing)
  echo "Recovery time after unpause: ${t_rec}s" | tee -a "$file"
  finish_drill "$file"
}

# Drill 2: stop Postgres. Nomad must restart it; app must recover by itself.
drill2() {
  local file="$RESULTS_DIR/drill-2-$STAMP.txt" t_db_crit t_app_crit t_db_rec t_app_rec db
  echo "=== Drill 2: database down ===" | tee "$file"
  db=$(container shlink-db)
  if [ -z "$db" ]; then
    echo "No shlink-db container is running. Deploy the job first." | tee -a "$file"
    return 1
  fi
  echo "Stopping DB container: $db" | tee -a "$file"
  docker stop "$db" >/dev/null

  t_db_crit=$(wait_for 30 shlink-db critical)
  t_app_crit=$(wait_for 60 shlink-app critical)
  echo "Time for shlink-db to become critical: ${t_db_crit}s" | tee -a "$file"
  echo "Time for shlink-app to become critical: ${t_app_crit}s" | tee -a "$file"
  echo
  echo "--- App health during outage ---" | tee -a "$file"
  curl -s -w '\nHTTP %{http_code}\n' "$SHLINK/rest/health" | tee -a "$file"
  snapshot | tee -a "$file"

  echo "--- Waiting for Nomad to restart the DB and checks to pass ---" | tee -a "$file"
  t_db_rec=$(wait_for 240 shlink-db passing)
  t_app_rec=$(wait_for 120 shlink-app passing)
  echo "DB recovery time: ${t_db_rec}s" | tee -a "$file"
  echo "App recovery time after DB was passing: ${t_app_rec}s" | tee -a "$file"
  snapshot | tee -a "$file"
  finish_drill "$file"
}

# Drill 3: stop Redis. App health likely stays passing; link creation is tested.
drill3() {
  local file="$RESULTS_DIR/drill-3-$STAMP.txt" t_redis_rec redis
  echo "=== Drill 3: Redis down ===" | tee "$file"
  redis=$(container shlink-redis)
  if [ -z "$redis" ]; then
    echo "No shlink-redis container is running. Deploy the job first." | tee -a "$file"
    return 1
  fi
  echo "Stopping Redis container: $redis" | tee -a "$file"
  docker stop "$redis" >/dev/null
  echo "Waiting 30s..." | tee -a "$file"
  sleep 30

  snapshot | tee -a "$file"
  echo "--- App health ---" | tee -a "$file"
  curl -s -w '\nHTTP %{http_code}\n' "$SHLINK/rest/health" | tee -a "$file"
  echo "--- Create short URL 'drill3' ---" | tee -a "$file"
  curl -s -w '\nHTTP %{http_code}\n' -X POST "$SHLINK/rest/v3/short-urls" \
    -H "X-Api-Key: $KEY" -H "Content-Type: application/json" \
    -d '{"longUrl":"https://example.com","customSlug":"drill3"}' | tee -a "$file"
  echo "--- Redirect check ---" | tee -a "$file"
  curl -s -o /dev/null -w '%{http_code} %{redirect_url}\n' "$SHLINK/drill3" | tee -a "$file"

  t_redis_rec=$(wait_for 240 shlink-redis passing)
  echo "Redis recovery time: ${t_redis_rec}s" | tee -a "$file"
  snapshot | tee -a "$file"
  finish_drill "$file"
}

cleanup() {
  # Safety net: never leave containers paused if the script stops early.
  local paused
  paused=$(docker ps -q --filter status=paused --filter name=shlink- 2>/dev/null)
  if [ -n "$paused" ]; then
    echo "Cleanup: unpausing containers..."
    # shellcheck disable=SC2086
    docker unpause $paused >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT

for tool in curl docker; do
  if ! have "$tool"; then
    echo "ERROR: '$tool' is not installed or not in PATH." >&2
    exit 1
  fi
done

echo "Pre-drill checks:"
echo "  shlink-app: $(check_status shlink-app)"
echo "  shlink-db:  $(check_status shlink-db)"
echo "  shlink-redis: $(check_status shlink-redis)"
echo "  shlink-web: $(check_status shlink-web)"
echo

drill1
echo
drill2
echo
drill3
echo
echo "All drills finished. Run ./scripts/smoke-test.sh, then fill DRILLS.md."
