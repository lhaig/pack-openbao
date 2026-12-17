job [[ template "job_name" . ]] {
  [[ template "region" . ]]
  datacenters = [[ var "datacenters" . | toStringList ]]
  type        = "service"

  group "openbao" {
    count = [[ var "count" . ]]

    network {
      port "api" {
        to = 8200
      }
    }

    task "openbao" {
      driver = "docker"

      config {
        image = "[[ var "image" . ]]:[[ var "openbao_version" . ]]"
        # args replace the image's default command, which starts a dev server.
        args  = ["server", "-config=/local/config.hcl"]
        ports = ["api"]
      }

      # Placeholder configuration; replaced by the full config template later.
      template {
        data        = <<-EOT
          ui = true

          listener "tcp" {
            address     = "0.0.0.0:8200"
            tls_disable = true
          }

          storage "raft" {
            path    = "/openbao/data"
            node_id = "{{ env "NOMAD_ALLOC_ID" }}"
          }
        EOT
        destination = "local/config.hcl"
      }

      resources {
        cpu    = 500
        memory = 512
      }
    }
  }
}
