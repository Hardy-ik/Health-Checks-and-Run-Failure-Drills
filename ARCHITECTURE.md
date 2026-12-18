# Shlink Architecture (final deployment)

Single sandbox VM. Consul and Nomad run in dev mode (no cluster, no ACLs, no TLS).
Nomad runs four groups. Each group has one task. Each task registers one service in Consul with one health check.

```text
                         Browser (host or VM)
                           |                |
              :8000        |                |        :8080
                           v                v
                 +------------------+   +-------------------+
                 | group web        |   | group app         |
                 | shlink-web       |   | shlink-app        |
                 | nginx :8080->8000|   | Shlink :8080      |
                 | check: HTTP /    |   | check: HTTP       |
                 | 10s / 2s         |   |  /rest/health     |
                 +------------------+   |  10s / 3s         |
                                        +---------+---------+
                                                  |
                         Consul catalog (dynamic ports, template renders env)
                            |                             |
                            v                             v
                 +------------------+          +-------------------+
                 | group db         |          | group redis       |
                 | shlink-db        |          | shlink-redis      |
                 | postgres         |          | redis :6379       |
                 | dynamic port     |          | dynamic port      |
                 | volume: shlink-  |          | check: TCP        |
                 |  db-data         |          |  10s / 2s         |
                 | check: TCP       |          +-------------------+
                 |  10s / 2s        |
                 +------------------+

Control plane on the VM:
  Nomad  :4646  (UI + API)   -> schedules the 4 groups, stores deployment status
  Consul :8500  (UI + API)   -> stores service catalog and check status
  Consul :8600  (DNS)
```

## Check choices and why

| Service | Check | Interval | Timeout | Why |
| --- | --- | --- | --- | --- |
| shlink-db | TCP on dynamic port | 10s | 2s | A local TCP connect is fast. 10s finds a dead DB within one interval. 2s is enough for a local socket and fails fast. |
| shlink-redis | TCP on dynamic port | 10s | 2s | Same as the DB. Redis answers a TCP connect immediately. |
| shlink-app | HTTP GET /rest/health | 10s | 3s | This endpoint runs a real check on the DB and returns 503 when the DB is down. 3s allows for a DB round trip during the check. |
| shlink-web | HTTP GET / | 10s | 2s | Static files from nginx. A 200 means the web client is being served. 2s is enough for a local nginx. |

All checks use the same 10s interval so the Consul UI shows a consistent view and a failure is visible within one interval.

## Deployment health

The `app` group uses:

```hcl
update {
  health_check      = "checks"
  min_healthy_time  = "10s"
  healthy_deadline  = "3m"
  progress_deadline = "5m"
  auto_revert       = true
}
```

A deployment is successful only when all tasks are running and the Consul check `shlink-app` is passing.

## Data and persistence

- PostgreSQL data is in the Docker volume `shlink-db-data`, so the `smoke` link and its visits survive redeploys.
- The Shlink server keeps no state on disk. The database keeps the links, visits and API key.
- `INITIAL_API_KEY` is used only on first start when no API key exists in the database.
