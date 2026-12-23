# Failure Drills (plan and expected results)

> Status: expected results are written below. The drills are not yet run.
> Fill the "Actual", "Recovery time" and "Explanation" columns after you run each drill on the VM.
> Take Consul UI screenshots during drill 1 and drill 2.
> To run drills 1-3 automatically, use `./scripts/run-drills.sh`. Raw output goes to `results/`.

## Before each drill

```bash
# All checks must be passing
curl -s localhost:8500/v1/health/state/critical   # expect: []
curl -s localhost:8500/v1/health/checks/shlink-app | grep -o '"Status":"[a-z]*"'
# expect: "Status":"passing"

# Baseline app health
curl -s localhost:8080/rest/health                # expect: {"status":"pass","version":"5.1.6",...}
```

## Drill table

| # | Drill | Expected | Actual | Recovery time | Explanation |
| --- | --- | --- | --- | --- | --- |
| 1 | `docker pause $(docker ps -q --filter name=shlink-)` then wait 30s | Consul check `shlink-app` becomes `critical`. Nomad `nomad job status shlink` still shows the allocation/task as `running`, because the process is paused and did not exit. After `docker unpause`, the check returns to `passing`. | | | |
| 2 | `docker stop $(docker ps -q --filter name=shlink-db)` | Consul check `shlink-db` becomes `critical`. `shlink-app` also becomes `critical`, because `/rest/health` returns 503 while the DB is unreachable. Nomad restarts the DB task; the DB check passes again, then `shlink-app` passes again without manual edits. | | | |
| 3 | `docker stop $(docker ps -q --filter name=shlink-redis)` | Consul check `shlink-redis` becomes `critical`. Shlink's own check `shlink-app` likely stays `passing` (it checks the DB, not Redis). Creating a short URL through the API may still work, because Redis is used for visits/tracking and caching, not for storing short URLs. Record the real result and explain any difference. | | | |

## Commands for the drills

### Drill 1: alive but unresponsive

```bash
KEY=intern-dev-api-key-0001
H=http://localhost:8080

docker pause $(docker ps -q --filter name=shlink-)
sleep 30
curl -s localhost:8500/v1/health/checks/shlink-app | grep -o '"Status":"[a-z]*"'
nomad job status shlink
curl -s localhost:8500/v1/health/state/critical
# take a Consul UI screenshot: http://localhost:8500/ui/dc1/services
docker unpause $(docker ps -q --filter name=shlink-)
sleep 15
curl -s localhost:8500/v1/health/checks/shlink-app | grep -o '"Status":"[a-z]*"'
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
curl -s localhost:8500/v1/health/checks/shlink-app | grep -o '"Status":"[a-z]*"'
curl -s localhost:8500/v1/health/checks/shlink-redis | grep -o '"Status":"[a-z]*"'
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
# after a redeploy "slug already exists" is good: S5 passes

curl -s -o /dev/null -w "%{http_code} %{redirect_url}\n" $H/smoke
# expect: 302 https://example.com

curl -s -H "X-Api-Key: $KEY" $H/rest/v3/short-urls/smoke/visits
# expect: "totalItems" of 1 or more
```

Also open the web client on port 8000 and check that server `local` still lists `smoke` with its visits.
