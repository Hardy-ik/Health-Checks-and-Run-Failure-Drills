# Health-Checks-and-Run-Failure-Drills

Shlink on a single Nomad + Consul sandbox VM (dev mode, no ACLs, no TLS).
Every service has a Consul health check, and the drills show what happens when
a service is paused, stopped or loses its dependency.

## Files

| File | Purpose |
| --- | --- |
| `shlink.nomad.hcl` | Nomad job with 4 groups: db, redis, app, web. |
| `ARCHITECTURE.md` | Final deployment design, ports, checks and why. |
| `DRILLS.md` | Failure drill plan, commands and result table. |
| `scripts/smoke-test.sh` | S5 smoke test: health, link, redirect, visits. |
| `scripts/run-drills.sh` | Runs drills 1-3 and saves the raw output. |

## Services and ports

| Group | Service | Host port | Consul check |
| --- | --- | --- | --- |
| db | `shlink-db` (Postgres 16) | dynamic | TCP, 10s / 2s |
| redis | `shlink-redis` (Redis 7) | dynamic | TCP, 10s / 2s |
| app | `shlink-app` (Shlink 5.1.6) | 8080 | HTTP `/rest/health`, 10s / 3s |
| web | `shlink-web` (web client 4.9.1) | 8000 | HTTP `/`, 10s / 2s |

## Prerequisites on the VM

- Docker
- Nomad in dev mode: `sudo nomad agent -dev -bind=0.0.0.0`
- Consul in dev mode: `consul agent -dev -client=0.0.0.0`

Check that both control planes answer:

```bash
curl -s localhost:8500/v1/status/leader   # expect an IP:8300
curl -s localhost:4646/v1/status/leader   # expect an IP:4647
```

## Validate the job file

The job file passes `nomad job validate` with Nomad v1.9.7:

```bash
nomad job validate shlink.nomad.hcl
# expect: Job validation successful
```

If the check fails, the HCL or the Nomad schema is wrong. Fix it before you
run the job.

## Deploy

```bash
nomad job run shlink.nomad.hcl
nomad job status shlink
```

Wait until all 4 allocations are running and all checks pass:

```bash
curl -s localhost:8500/v1/health/state/critical   # expect []
curl -s localhost:8500/v1/health/checks/shlink-app | grep -o '"Status":"[a-z]*"'
# expect: "Status":"passing"
```

The `app` group only promotes a deployment when the Consul check
`shlink-app` passes (see the `update` block in `shlink.nomad.hcl`).

## Smoke test (S5)

```bash
./scripts/smoke-test.sh
```

Or run the steps by hand:

```bash
KEY=intern-dev-api-key-0001
H=http://localhost:8080

curl -s $H/rest/health
# expect: {"status":"pass","version":"5.1.6",...}

curl -s -X POST $H/rest/v3/short-urls \
  -H "X-Api-Key: $KEY" -H "Content-Type: application/json" \
  -d '{"longUrl":"https://example.com","customSlug":"smoke"}'
# "slug already exists" after the first deploy is OK: S5 passes

curl -s -o /dev/null -w "%{http_code} %{redirect_url}\n" $H/smoke
# expect: 302 https://example.com

curl -s -H "X-Api-Key: $KEY" $H/rest/v3/short-urls/smoke/visits
# expect: "totalItems" of 1 or more
```

Open the web client on `http://<VM-IP>:8000`, connect to server
`http://<VM-IP>:8080` with the API key, and check that `smoke` is listed
with its visits.

Set `SHLINK_DEFAULT_DOMAIN` in `shlink.nomad.hcl` before deploy to the host
and port you open in the browser (default `localhost:8080`).

## Failure drills

Follow the plan in `DRILLS.md`. To run drills 1-3 automatically:

```bash
./scripts/run-drills.sh
```

The script:

- runs drill 1 (pause all Shlink containers), drill 2 (stop Postgres) and
  drill 3 (stop Redis),
- prints the check statuses, Nomad job state and timings,
- saves the raw output to `results/drill-<n>-<timestamp>.txt`.

Then fill the "Actual", "Recovery time" and "Explanation" columns in
`DRILLS.md`, and run `./scripts/smoke-test.sh` again after each drill.
Take Consul UI screenshots (`http://<VM-IP>:8500/ui/dc1/services`) during
drill 1 and drill 2.

## Submission checklist

- [ ] `nomad job validate shlink.nomad.hcl` passes.
- [ ] `nomad job status shlink` shows all 4 groups running.
- [ ] `curl -s localhost:8500/v1/health/state/critical` returns `[]`.
- [ ] `shlink-app` and `shlink-web` open in the browser.
- [ ] `./scripts/smoke-test.sh` prints `ALL PASSED` before any drill.
- [ ] Drill 1 result recorded in `DRILLS.md`, Consul UI screenshot taken.
- [ ] Drill 2 result recorded in `DRILLS.md`, Consul UI screenshot taken.
- [ ] Drill 3 result recorded in `DRILLS.md`.
- [ ] `./scripts/smoke-test.sh` passes again after all drills.
- [ ] Redeploy the job and confirm `smoke` and its visits still exist.

## Troubleshooting

| Problem | Check | Fix |
| --- | --- | --- |
| `nomad job validate` fails with `Auto Promote requires a Canary count greater than zero` | `update` block in `shlink.nomad.hcl` | Remove `auto_promote` when `canary = 0`. |
| `shlink-app` check stays critical | `docker logs <container>`, `curl localhost:8080/rest/health` | Check DB host, port, user and password in the rendered `shlink.env` template. |
| `shlink-db` has a new dynamic port after restart | `curl -s localhost:8500/v1/catalog/service/shlink-db` | Normal. The Nomad template renders the new port and restarts the app. |
| Links point to the wrong domain | `SHLINK_DEFAULT_DOMAIN` env in `shlink.nomad.hcl` | Set it to the host and port you open in the browser, then redeploy. |
| `smoke` link already exists | POST `/rest/v3/short-urls` response | This is expected after the first deploy. S5 still passes. |

## Data and persistence

- Postgres data lives in the Docker volume `shlink-db-data` and survives
  redeploys.
- Shlink keeps all state in Postgres (links, visits, API key).
- `INITIAL_API_KEY` only applies on first start, when the database has no
  API key yet.
