# Policy for Vault Agent AppRole (KV v2 read + token self-management).
# Secrets live at secret/<service>/<name>, rendered to /vault/secrets/<service>/<name>.<ext>.

path "secret/data/+/*" {
  capabilities = ["read"]
}

path "secret/metadata/+/*" {
  capabilities = ["read", "list"]
}

path "auth/token/renew-self" {
  capabilities = ["update"]
}

path "auth/token/lookup-self" {
  capabilities = ["read"]
}