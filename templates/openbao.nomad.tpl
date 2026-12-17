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

          api_addr     = "[[ if var "tls_disable" . ]]http[[ else ]]https[[ end ]]://{{ env "NOMAD_ADDR_api" }}"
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
