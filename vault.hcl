# Single-node Vault config (Raft storage, so it can grow into a cluster later).

ui            = true
disable_mlock = true
log_level     = "info"

storage "raft" {
  path    = "/vault/file"
  node_id = "vault-1"
}

listener "tcp" {
  address         = "0.0.0.0:8200"
  cluster_address = "0.0.0.0:8201"
  tls_disable     = 1      # enable TLS or put a reverse proxy in front for production
}

api_addr     = "http://vault-1:8200"
cluster_addr = "http://vault-1:8201"
