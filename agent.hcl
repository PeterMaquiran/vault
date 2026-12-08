pid_file = "/tmp/vault-agent.pid"

vault {
  address = "http://vault-1:8200"
}

auto_auth {
  method {
    type = "approle"

    config = {
      role_id_file_path                   = "/run/secrets/vault_role_id"
      secret_id_file_path                 = "/run/secrets/vault_secret_id"
      remove_secret_id_file_after_reading = false
    }
  }

  sink "file" {
    config = {
      path = "/tmp/vault-token-sink"
    }
  }
}

template_config {
  static_secret_render_interval = "1m"
}

# One template per file. KV secret/<service>/<name> is written to
# /vault/secrets/<service>/<name>.<ext> — any filename, any extension.
# Add a template block for each file another service needs.
template {
  contents             = "{{- with secret \"secret/data/myapp/config\" -}}{{ .Data.data | toJSON }}{{ end -}}"
  destination          = "/vault/secrets/myapp/config.json"
  create_dest_dirs     = true
  perms                = "0440"
  error_on_missing_key = false
}