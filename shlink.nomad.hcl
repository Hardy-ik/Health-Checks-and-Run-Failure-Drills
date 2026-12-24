# Shlink on Nomad + Consul (dev mode, single node)
# DEVOPS-13: every service has a Consul health check.
# Secrets below are DUMMY dev-only values. Do not use real credentials.

job "shlink" {
  datacenters = ["dc1"]
  type        = "service"

  group "db" {
    # PostgreSQL. Dynamic host port from Nomad, mapped to container port 5432.
    network {
      port "db" {
        to = 5432
      }
    }

    service {
      name     = "shlink-db"
      provider = "consul"
      port     = "db"

      check {
        name     = "shlink-db"
        type     = "tcp"
        port     = "db"
        interval = "10s"
        timeout  = "2s"
      }
    }

    task "shlink-db" {
      driver = "docker"

      config {
        image = "postgres:16.3-alpine"
        ports = ["db"]

        # Named Docker volume so data survives redeploys (S5).
        mount {
          type     = "volume"
          target   = "/var/lib/postgresql/data"
          source   = "shlink-db-data"
          readonly = false
        }
      }

      env {
        POSTGRES_DB       = "shlink"
        POSTGRES_USER     = "shlink"
        POSTGRES_PASSWORD = "dev-only-password"
      }

      resources {
        cpu    = 200
        memory = 256
      }
    }
  }

  group "redis" {
    # Redis. Dynamic host port from Nomad, mapped to container port 6379.
    network {
      port "redis" {
        to = 6379
      }
    }

    service {
      name     = "shlink-redis"
      provider = "consul"
      port     = "redis"

      check {
        name     = "shlink-redis"
        type     = "tcp"
        port     = "redis"
        interval = "10s"
        timeout  = "2s"
      }
    }

    task "shlink-redis" {
      driver = "docker"

      config {
        image = "redis:7.4-alpine"
        ports = ["redis"]
      }

      resources {
        cpu    = 100
        memory = 128
      }
    }
  }

  group "app" {
    # Shlink server. Static port 8080.
    network {
      port "http" {
        static = 8080
      }
    }

    # A deployment only succeeds when Consul says the service is healthy.
    update {
      health_check      = "checks"
      min_healthy_time  = "10s"
      healthy_deadline  = "3m"
      progress_deadline = "5m"
      auto_revert       = true
      # Single node with a static port: no canary, so auto_promote stays off.
      canary            = 0
      max_parallel      = 1
    }

    service {
      name     = "shlink-app"
      provider = "consul"
      port     = "http"

      # HTTP check on the real health endpoint. It returns 503 when the
      # database is unreachable, so this check also covers DB failure.
      # No check_restart: a paused container must stay "running" in Nomad
      # for drill 1, and the check must show as critical in Consul.
      check {
        name     = "shlink-app"
        type     = "http"
        port     = "http"
        path     = "/rest/health"
        method   = "GET"
        interval = "10s"
        timeout  = "3s"
      }
    }

    task "shlink-app" {
      driver = "docker"

      config {
        image = "shlinkio/shlink:5.1.6"
        ports = ["http"]
        # Override the image entrypoint so the rendered env file (with the
        # dynamic DB/Redis ports) is loaded before Shlink starts.
        entrypoint = ["/bin/sh", "-c", "set -a; . /local/shlink.env; set +a; exec /bin/sh ./docker-entrypoint.sh"]
      }

      # Render DB and Redis address from Consul catalog (dynamic ports).
      template {
        destination = "local/shlink.env"
        change_mode = "restart"

        data = <<-EOH
        DEFAULT_DOMAIN={{ env "SHLINK_DEFAULT_DOMAIN" }}
        IS_HTTPS_ENABLED=false
        DB_DRIVER=postgres
        # host.docker.internal reaches the Nomad-published dynamic ports from
        # inside the app container (Docker Desktop provides this name).
        DB_HOST=host.docker.internal
        DB_PORT={{ range service "shlink-db" }}{{ .Port }}{{ end }}
        DB_NAME=shlink
        DB_USER=shlink
        DB_PASSWORD=dev-only-password
        REDIS_SERVERS=tcp://host.docker.internal:{{ range service "shlink-redis" }}{{ .Port }}{{ end }}
        INITIAL_API_KEY=intern-dev-api-key-0001
        EOH
      }

      env {
        # Set this to the host and port you open in the browser,
        # for example localhost:8080 or <VM-IP>:8080.
        SHLINK_DEFAULT_DOMAIN = "localhost:8080"
      }

      resources {
        cpu    = 500
        memory = 768
      }
    }
  }

  group "web" {
    # Shlink web client. Static port 8000 -> container port 8080.
    network {
      port "http" {
        static = 8000
        to     = 8080
      }
    }

    service {
      name     = "shlink-web"
      provider = "consul"
      port     = "http"

      check {
        name     = "shlink-web"
        type     = "http"
        port     = "http"
        path     = "/"
        method   = "GET"
        interval = "10s"
        timeout  = "2s"
      }
    }

    task "shlink-web" {
      driver = "docker"

      config {
        image = "shlinkio/shlink-web-client:4.9.1"
        ports = ["http"]
      }

      resources {
        cpu    = 100
        memory = 128
      }
    }
  }
}
