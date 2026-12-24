# Failure Drills (plan and expected results)

> Status: drills 1-3 were run on 2026-12-24 (WSL2 Ubuntu + Docker Desktop).
> Actual results are filled below. Raw output is in `results/`.
> Consul UI screenshots: `screenshots/drill-1-consul-critical.png`,
> `screenshots/drill-2-consul-critical.png` and `screenshots/consul-all-passing.png`.
> To run drills 1-3 automatically, use `./scripts/run-drills.sh`. Raw output goes to `results/`.

## Before each drill

```bash
# All checks must be passing
curl -s localhost:8500/v1/health/state/critical   # expect: []
curl -s localhost:8500/v1/health/checks/shlink-app | grep -oE '"Status":[[:space:]]*"[a-z]+"'
# expect: "Status": "passing"

# Baseline app health
curl -s localhost:8080/rest/health                # expect: {"status":"pass","version":"5.1.6",...}
```

## Drill table

| # | Drill | Expected | Actual | Recovery time | Explanation |
| --- | --- | --- | --- | --- | --- |
| 1 | `docker pause $(docker ps -q --filter name=shlink-)` then wait 30s | Consul check `shlink-app` becomes `critical`. Nomad `nomad job status shlink` still shows the allocation/task as `running`, because the process is paused and did not exit. After `docker unpause`, the check returns to `passing`. | `shlink-app` and `shlink-web` became `critical` 11s after pause. `shlink-db` and `shlink-redis` stayed `passing`. Docker showed all four containers as `Up (Paused)` and Nomad did not restart any task. | 0s after unpause (next check) | Processes did not exit, so Nomad kept the allocations running. The HTTP checks timed out (`context deadline exceeded`). The TCP connect checks still succeeded through Docker's proxy while the containers were paused. |
| 2 | `docker stop $(docker ps -q --filter name=shlink-db)` | Consul check `shlink-db` becomes `critical`. `shlink-app` also becomes `critical`, because `/rest/health` returns 503 while the DB is unreachable. Nomad restarts the DB task; the DB check passes again, then `shlink-app` passes again without manual edits. | `shlink-db` became `critical` in 5s; `shlink-app` became `critical` 3s later. `/rest/health` returned HTTP 503 with `{"status":"fail"}`. Nomad restarted the DB and the app; no manual restart was needed. Consul UI screenshot taken while both were critical. | DB: 16s after stop. App: 21s after DB passed. | The DB TCP check failed. `/rest/health` returned 503 because the DB was unreachable. Nomad restarted the DB task; the template re-rendered the new dynamic DB port and restarted the app. |
| 3 | `docker stop $(docker ps -q --filter name=shlink-redis)` | Consul check `shlink-redis` becomes `critical`. Shlink's own check `shlink-app` likely stays `passing` (it checks the DB, not Redis). Creating a short URL through the API may still work, because Redis is used for visits/tracking and caching, not for storing short URLs. Record the real result and explain any difference. | Nomad restarted Redis almost at once, so `shlink-redis` was `passing` again in about 1s. During the outage `shlink-app` became `critical`: `/rest/health` and `POST /rest/v3/short-urls` returned HTTP 000 (connection reset). The app container exited (137, then 1) and restarted after backoff. `drill3` link was not created. | Redis: ~1s. App: ~50s (after Redis was back and the app restarted). | Result differs from the guess: Shlink does not stay healthy when Redis is down. Its startup/health path uses Redis for cache and jobs, so the container exited and Nomad restarted it. Redis itself was restarted by Nomad before the next check. |

## Commands for the drills

### Drill 1: alive but unresponsive

```bash
KEY=intern-dev-api-key-0001
H=http://localhost:8080

docker pause $(docker ps -q --filter name=shlink-)
sleep 30
curl -s localhost:8500/v1/health/checks/shlink-app | grep -oE '"Status":[[:space:]]*"[a-z]+"'
nomad job status shlink
curl -s localhost:8500/v1/health/state/critical
# take a Consul UI screenshot: http://localhost:8500/ui/dc1/services
docker unpause $(docker ps -q --filter name=shlink-)
sleep 15
curl -s localhost:8500/v1/health/checks/shlink-app | grep -oE '"Status":[[:space:]]*"[a-z]+"'
```

### Drill 2: database down

```bash
curl -s localhost:8500/v1/health/state/critical
docker stop $(docker ps -q --filter name=shlink-db)
# watch both checks until Nomad restarts the DB
watch -n 2 'curl -s localhost:8500/v1/health/state/critical'
# take a Consul UI screenshot while both are critical
nomad job status shlink
nomad alloc status <db-alloc-id>
```

Wait until `shlink-db` and `shlink-app` are `passing` again. No manual restart.

### Drill 3: Redis down

```bash
docker stop $(docker ps -q --filter name=shlink-redis)
sleep 30
curl -s localhost:8500/v1/health/checks/shlink-app | grep -oE '"Status":[[:space:]]*"[a-z]+"'
curl -s localhost:8500/v1/health/checks/shlink-redis | grep -oE '"Status":[[:space:]]*"[a-z]+"'
curl -s $H/rest/health
curl -s -X POST $H/rest/v3/short-urls \
  -H "X-Api-Key: $KEY" -H "Content-Type: application/json" \
  -d '{"longUrl":"https://example.com","customSlug":"drill3"}'
```

## S5 smoke test after every drill

```bash
curl -s $H/rest/health
# expect: {"status":"pass","version":"5.1.6",...}

curl -s -X POST $H/rest/v3/short-urls \
  -H "X-Api-Key: $KEY" -H "Content-Type: application/json" \
  -d '{"longUrl":"https://example.com","customSlug":"smoke"}'
# HTTP 400 "already in use" (non-unique-slug) after a redeploy is good: S5 passes

curl -s -o /dev/null -w "%{http_code} %{redirect_url}\n" $H/smoke
# expect: 302 https://example.com

curl -s -H "X-Api-Key: $KEY" $H/rest/v3/short-urls/smoke/visits
# expect: "totalItems" of 1 or more
```

Also open the web client on port 8000 and check that server `local` still lists `smoke` with its visits.

## S5 persistence result (2026-12-24)

1. Ran `./scripts/smoke-test.sh`: `ALL PASSED`, `smoke` existed with 4 visits.
2. Ran `nomad job stop shlink`, waited until all `shlink-*` containers were removed.
3. Ran `nomad job run shlink.nomad.hcl` and waited for all checks to pass.
4. Ran `./scripts/smoke-test.sh` again: `ALL PASSED`, `smoke` still existed and
   visits totalItems was 5 (the previous 4 plus the new redirect).

The named Docker volume `shlink-db-data` kept the data across the full job
stop and start.
