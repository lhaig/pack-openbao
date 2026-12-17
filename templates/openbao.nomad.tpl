[[ template "validate" . -]]
job [[ template "job_name" . ]] {
  [[ template "region" . ]]
  datacenters = [[ var "datacenters" . | toStringList ]]
  type        = "service"

  group "openbao" {
    count = [[ int (var "count" .) ]]

    # Always set. It does nothing at count 1, so a 1 to 3 upgrade changes only
    # count. It is safe with max_parallel 1 because a destructive update stops
    # the old alloc before it places the new one.
    constraint {
      operator = "distinct_hosts"
      value    = "true"
    }

    # Rolling updates and quorum. Native checks cannot see seal state under
    # TLS, and a sealed Shamir node does not take part in raft, so a gate based
    # on "listener up" or on a timer could replace node N+1 while node N is
    # still sealed and lose quorum.
    # count > 1: health_check = "manual". Nomad replaces one node and waits.
    # The operator unseals it, confirms it is back in
    # `bao operator raft list-peers`, then marks it healthy with
    # PUT /v1/deployment/allocation-health/<deployment id>
    # {"HealthyAllocationIDs":["<alloc id>"]}. If nobody does before
    # progress_deadline the deployment fails; with auto_revert false that only
    # stops the rollout and leaves the remaining old nodes running.
    # Limits: every deployment of a multi-node job needs one manual step per
    # node, including the first (all nodes are placed at once; mark each after
    # init and unseal, or the deployment fails after 1h with no harm done).
    # Count 1 has no quorum to protect and keeps the check gate. Auto-unseal
    # seals could use "checks" with min_healthy_time instead.
    update {
      max_parallel = 1
[[- if gt (int (var "count" .)) 1 ]]
      health_check      = "manual"
      healthy_deadline  = "50m"
      progress_deadline = "1h"
[[- else ]]
      health_check      = "checks"
      min_healthy_time  = "10s"
      healthy_deadline  = "5m"
      progress_deadline = "10m"
[[- end ]]
      auto_revert = false
    }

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

    # host: one host volume with this name on every node; the data belongs to
    # that host. csi: per_alloc makes alloc N use <source>[N]. Nomad rejects
    # per_alloc together with canaries, so do not add canary to the update
    # block. The volume's own create spec sets mount options and fs type.
    volume "openbao-data" {
      type      = "[[ var "volume_type" . ]]"
      source    = "[[ var "volume_source" . ]]"
      read_only = false
[[- if eq (var "volume_type" .) "csi" ]]
      per_alloc       = true
      attachment_mode = "file-system"
      access_mode     = "single-node-writer"
[[- end ]]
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
      # change_mode is noop on purpose. With count > 1 this template reads
      # nomadService, so a peer appearing or disappearing re-renders it, and
      # the default "restart" would restart every node and reseal it. OpenBao
      # reads retry_join only at startup, and only for a node with an empty
      # raft directory; a node with raft data uses its stored peers. SIGHUP
      # does not reload storage config. With noop the file on disk still
      # updates, so a later restart sees the current peers.
      # nomadService returns an empty list when no peer is registered, so the
      # first render does not block. On the first deploy the nodes start
      # together, so most nodes render before their peers register and have
      # no join targets: restart such an alloc (safe, it is uninitialised) or run
      # `bao operator raft join`.
      # retry_join uses the <job> service (every node, sealed or not), never
      # <job>-active, and skips this alloc. leader_tls_servername is set only
      # when tls_servername is; otherwise joins verify by IP, so the
      # certificate needs IP SANs.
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
            # No node_id here. A configured node_id overrides the one stored in
            # the raft directory, so an alloc index could clash with the raft
            # data of another index on a shared host volume. Left unset,
            # OpenBao generates a UUID once and stores it in
            # /openbao/file/raft/node-id, so identity follows the data volume.
            # list-peers therefore shows UUIDs; map peers by address.
[[- if gt (int (var "count" .)) 1 ]]
{{- range nomadService "[[ template "job_id" . ]]" }}{{- if ne .AllocID (env "NOMAD_ALLOC_ID") }}
            retry_join {
              leader_api_addr     = "https://{{ .Address }}:{{ .Port }}"
              leader_ca_cert_file = "/secrets/ca.crt"
[[- if var "tls_servername" . ]]
              leader_tls_servername = [[ var "tls_servername" . | quote ]]
[[- end ]]
            }
{{- end }}{{- end }}
[[- end ]]
          }
        EOT
        destination = "local/config.hcl"
        change_mode = "noop"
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
