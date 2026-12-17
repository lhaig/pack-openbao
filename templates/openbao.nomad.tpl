[[ template "validate" . -]]
job [[ template "job_name" . ]] {
  [[ template "region" . ]]
  datacenters = [[ var "datacenters" . | toStringList ]]
  type        = "service"

  group "openbao" {
    count = [[ int (var "count" .) ]]
[[- if var "traefik_host" . ]]

    # Nomad deregisters the group services, then waits this long before it
    # stops the task. 20s is more than Traefik's default 15s refreshInterval,
    # so Traefik drops the node before it stops. Group level: the services
    # are group services, which a task-level delay does not cover.
    shutdown_delay = "20s"
[[- end ]]

    # Always set. It does nothing at count 1. Going from count 1 to 3 is not a
    # count-only change: the config template gains retry_join and the update
    # block becomes manual, so node 0 is replaced. It is safe with
    # max_parallel 1 because a destructive update stops the old alloc before it
    # places the new one.
    constraint {
      operator = "distinct_hosts"
      value    = "true"
    }

    # Quorum gate. Native checks cannot see seal state under TLS, and a sealed
    # Shamir node is not a raft voter, so a "listener up" or timer gate could
    # replace node N+1 while node N is still sealed and lose quorum.
    # count > 1 uses manual health: Nomad replaces one node and waits until the
    # operator unseals it, sees it in `bao operator raft list-peers`, and marks
    # it healthy with PUT /v1/deployment/allocation-health/<deployment id>
    # {"HealthyAllocationIDs":["<alloc id>"]}. This applies to the first deploy
    # too. Past progress_deadline the deployment fails; with auto_revert false
    # the remaining old nodes keep running. count 1 has no quorum to protect
    # and keeps the check gate. This holds with a static or transit seal too:
    # nodes unseal themselves, but a wrong static key or a transit decrypt
    # failure leaves a node sealed while the TCP check still passes (a bad
    # transit address, key name or policy makes the process exit instead), and
    # a timer gate would roll the same fault onto the next node. Check
    # `bao status` and `raft list-peers`, then mark the node healthy.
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
      # The cluster port is static at every count. Raft keeps the address
      # stored in its configuration and OpenBao sets no address provider, so
      # a replacement on a new dynamic port would be unreachable for the
      # leader and a rolling upgrade could lose quorum (see tests/smoke.sh).
      # Static at count 1 too, so scaling from 1 to 3 keeps node 0's address.
      # distinct_hosts keeps this conflict-free between nodes of one job.
      port "cluster" {
        static = 8201
        to     = 8201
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
[[- if var "traefik_host" . ]]
    #
    # Traefik: the tags sit on this service, not on <job>-active. Traefik's
    # Nomad provider (v3.0 as pinned in nomad-traefik, unchanged through
    # v3.8.3) reads /v1/service/<name> and filters only on traefik.enable and
    # constraints; pkg/provider/nomad/nomad.go carries a TODO that Nomad
    # returns no health status. Nomad's api/services.go ServiceRegistration
    # has no check field either. So Traefik routes to every registered node
    # whatever the native check says, and tags on <job>-active would not
    # narrow routing to the active node.
    # Standbys forward requests to the active node over the cluster port.
    # Sealed nodes answer 503, so after a restart about 1/N of requests fail
    # until the node is unsealed; clients should retry. Passthrough means
    # Traefik never terminates TLS. No server port label is set: the
    # provider uses the registered api port, and the default TCP service is
    # named after this Nomad service, so it is unique per install.
[[- end ]]
    service {
      name     = "[[ template "job_id" . ]]"
      port     = "api"
      provider = "nomad"
[[- if var "traefik_host" . ]]

      tags = [
        "traefik.enable=true",
        "traefik.tcp.routers.[[ template "job_id" . ]].rule=HostSNI(`[[ var "traefik_host" . ]]`)",
        "traefik.tcp.routers.[[ template "job_id" . ]].entrypoints=[[ var "traefik_entrypoint" . ]]",
        "traefik.tcp.routers.[[ template "job_id" . ]].tls.passthrough=true",
      ]
[[- end ]]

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
    # never restart a node. The check is informational and is not used for
    # routing.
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

      # seal_type selects the seal block: shamir renders none.
      # change_mode is noop: with count > 1 this template reads nomadService,
      # and "restart" would restart and reseal every node whenever a peer
      # appears or goes. OpenBao reads retry_join only at startup with an empty
      # raft directory, and SIGHUP does not reload storage, so noop loses
      # nothing; the file on disk still tracks the current peers.
      # An empty nomadService does not block, so on a first deploy most nodes
      # render with few or no join targets: restart such an alloc (safe, it is
      # uninitialised) or run `bao operator raft join`.
      # retry_join uses <job> (every node, sealed or not), never <job>-active,
      # and skips this alloc. Without tls_servername joins verify by IP, so the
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
[[- template "seal_stanza" . ]]
        EOT
        destination = "local/config.hcl"
        change_mode = "noop"
      }
[[- if eq (var "seal_type" .) "static" ]]

      # Seal key files, outside the TLS conditional so static works with
      # tls_disable. change_mode is noop: the seal config is read only at
      # startup, and a restart on a Variable write would restart every node
      # at once with the old key id and the new key, leaving the cluster
      # sealed. The key id (job spec) and key (Variable) take effect together
      # through the job update's rolling deployment.
[[ template "seal_key_template" (dict "ctx" . "item" "static_seal_key" "dest" "secrets/static-seal-current.key") ]]
[[- if var "static_seal_previous_key_id" . ]]

[[ template "seal_key_template" (dict "ctx" . "item" "static_seal_previous_key" "dest" "secrets/static-seal-previous.key") ]]
[[- end ]]
[[- else if eq (var "seal_type" .) "transit" ]]

      # Transit seal token (and CA), outside the TLS conditional. The token is
      # read once at startup and renewed inside the process, so change_mode is
      # noop: a restart on a Variable write would restart every node at once,
      # and a bad token would take the whole cluster down. To rotate, write
      # the new item, then run `nomad alloc restart` on one node at a time.
      # The CA template exists only when transit_tls_ca is set, so no optional
      # Variable item is ever templated. BAO_CACERT (TLS on) also reaches the
      # transit client; it adds to the system roots, so this is harmless.
[[ template "seal_key_template" (dict "ctx" . "item" "transit_seal_token" "dest" "secrets/transit-seal.token") ]]
[[- if var "transit_tls_ca" . ]]

[[ template "seal_key_template" (dict "ctx" . "item" "transit_seal_ca" "dest" "secrets/transit-seal-ca.crt") ]]
[[- end ]]
[[- end ]]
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
