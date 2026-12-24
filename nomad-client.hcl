# Nomad client config for the single-VM lab.
# Required so the Docker driver can mount the named volume shlink-db-data.
# Start Nomad with:
#   sudo nomad agent -dev -bind=0.0.0.0 -config=/path/to/nomad-client.hcl

plugin "docker" {
  config {
    volumes {
      enabled = true
    }
  }
}
