[[ template "validate" . -]]
job [[ template "job_name" . ]] {
  [[ template "region" . ]]
  datacenters = [[ var "datacenters" . | toStringList ]]
  type        = "service"

  group "openbao" {
    count = [[ int (var "count" .) ]]

    network {
      port "api" {
        to = 8200
      }
      port "cluster" {
        to = 8201
      }
    }

    # Services are group-level so every alloc registers them, sealed or not.
    # Names derive from job_id so two installs in one namespace do not collide;
    # retry_join and Traefik routing must build the same names.
    #
    # <job>: lists every node. The check is the deployment health gate and
    # means "the listener is up". Nothing restarts on this check: restarting a
    # sealed Shamir node would not help and a restart loses the unsealed state.
[[- if var "tls_disable" . ]]
    # With tls_disable the health endpoint is checked directly: standby,
    # sealed and uninitialised nodes all answer 200.
[[- else ]]
    # Checks on the nomad provider cannot skip certificate verification or
    # set a CA (Nomad rejects it), so with TLS on this is a TCP check. It
    # passes in every state: sealed, standby and uninitialised.
[[- end ]]
    service {
      name     = "[[ template "job_id" . ]]"
      port     = "api"
      provider = "nomad"

      check {
        name     = "openbao-api"
[[- if var "tls_disable" . ]]
        type     = "http"
        protocol = "[[ template "api_scheme" . ]]"
        path     = "/v1/sys/health?standbyok=true&sealedcode=200&uninitcode=200"
[[- else ]]
        type     = "tcp"
[[- end ]]
        interval = "10s"
        timeout  = "2s"
      }
    }

    # <job>-active: default response codes, so only the active node passes
    # (standby 429, sealed 503, uninitialised 501 fail). Ignoring it on update
    # keeps deployments from waiting on it, since a standby never passes, and
    # Nomad refuses to combine that with a check restart policy, so it can
    # never restart a node.
    # With TLS on the native checker verifies against the Nomad client's
    # system trust store and connects by IP: this check passes only if the
    # clients trust the operator CA (or SSL_CERT_FILE is set for the agent)
    # and the server certificate has IP SANs. Otherwise it is critical on
    # every node, which is harmless.
    service {
      name     = "[[ template "job_id" . ]]-active"
      port     = "api"
      provider = "nomad"

      check {
        name      = "openbao-active"
        type      = "http"
        protocol  = "[[ template "api_scheme" . ]]"
        path      = "/v1/sys/health"
        interval  = "5s"
        timeout   = "2s"
        on_update = "ignore"
      }
    }

    volume "openbao-data" {
      type      = "host"
      source    = "[[ var "volume_source" . ]]"
      read_only = false
    }

    task "openbao" {
      driver = "docker"

      # The image start script chowns /openbao/file when it starts as root and
      # then drops to the openbao user. A host volume is root-owned, so
      # without root here openbao could not write to it.
      user = "root"

      config {
        image = "[[ var "image" . ]]:[[ var "openbao_version" . ]]"
        # With bao as the first argument the image start script still chowns
        # and drops root, but adds no default config path or dev-mode flags.
        args  = ["bao", "server", "-config=/local/config.hcl"]
        ports = ["api", "cluster"]
      }

      # Must be /openbao/file: the image start script only chowns that data directory.
      volume_mount {
        volume      = "openbao-data"
        destination = "/openbao/file"
      }

      # Shamir seal: no seal block is rendered.
      template {
        data        = <<-EOT
          ui = true

          api_addr     = "[[ template "api_scheme" . ]]://{{ env "NOMAD_ADDR_api" }}"
          cluster_addr = "https://{{ env "NOMAD_ADDR_cluster" }}"

          listener "tcp" {
            address         = "0.0.0.0:8200"
            cluster_address = "0.0.0.0:8201"
[[- if var "tls_disable" . ]]
            tls_disable     = true
[[- else ]]
            tls_cert_file   = "/secrets/tls.crt"
            tls_key_file    = "/secrets/tls.key"
[[- end ]]
          }

          storage "raft" {
            path    = "/openbao/file/raft"
            node_id = "openbao-{{ env "NOMAD_ALLOC_INDEX" }}"
          }
        EOT
        destination = "local/config.hcl"
      }
[[ if not (var "tls_disable" .) ]]
      # TLS material comes from the Nomad Variable, one file per key. SIGHUP
      # reloads listener certificates; a restart would reseal a Shamir node.
      # Default perms (0644) stay: the files are written as root and read by
      # the openbao user after the privilege drop.
      template {
        data                 = <<-EOT
          {{ with nomadVar "[[ template "nomad_var_path" . ]]" }}{{ .tls_cert }}{{ end }}
        EOT
        destination          = "secrets/tls.crt"
        change_mode          = "signal"
        change_signal        = "SIGHUP"
        error_on_missing_key = true
      }

      template {
        data                 = <<-EOT
          {{ with nomadVar "[[ template "nomad_var_path" . ]]" }}{{ .tls_key }}{{ end }}
        EOT
        destination          = "secrets/tls.key"
        change_mode          = "signal"
        change_signal        = "SIGHUP"
        error_on_missing_key = true
      }

      template {
        data                 = <<-EOT
          {{ with nomadVar "[[ template "nomad_var_path" . ]]" }}{{ .tls_ca }}{{ end }}
        EOT
        destination          = "secrets/ca.crt"
        change_mode          = "signal"
        change_signal        = "SIGHUP"
        error_on_missing_key = true
      }

      # A path, not secret material; the CA is read from the file above.
      env {
        BAO_CACERT = "/secrets/ca.crt"
      }
[[ end ]]
      resources {
        cpu    = 500
        memory = 512
      }
    }
  }
}
