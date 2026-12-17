[[- /*

# Template Helpers

Helpers for the OpenBao pack. `[[ ]]` is nomad-pack syntax (rendered at pack
time), `{{ }}` is consul-template syntax (rendered by Nomad when the task
starts).

*/ -]]

[[- /*

## `job_name` helper

Returns the quoted job name, using the variable if set, otherwise the pack name.

*/ -]]

[[- define "job_name" -]]
[[ coalesce ( var "job_name" .) (meta "pack.name" .) | quote ]]
[[- end -]]

[[- /*

## `job_id` helper

Unquoted job name, used to build names that every group must agree on.

*/ -]]

[[- define "job_id" -]]
[[ coalesce ( var "job_name" .) (meta "pack.name" .) ]]
[[- end -]]

[[- /*

## `api_scheme` helper

http when tls_disable is set, https otherwise. Used for api_addr and the
check protocol so the switch lives in one place.

*/ -]]

[[- define "api_scheme" -]]
[[ if var "tls_disable" . ]]http[[ else ]]https[[ end ]]
[[- end -]]

[[- /*

## `region` helper

Conditionally renders the region if set.

*/ -]]

[[ define "region" -]]
[[- if var "region" . -]]
  region = "[[ var "region" . ]]"
[[- end -]]
[[- end -]]

[[- /*

## `nomad_var_path` helper

Path of the Nomad Variable that holds the secrets: nomad_var_path if set,
otherwise nomad/jobs/<job name>.

*/ -]]

[[- define "nomad_var_path" -]]
[[ coalesce ( var "nomad_var_path" .) (printf "nomad/jobs/%s" (coalesce ( var "job_name" .) (meta "pack.name" .))) ]]
[[- end -]]

[[- /*

## `validate` helper

Fails rendering on unsupported input: count must be 1, 3 or 5, tls_disable
is only allowed with a single node, and the seal variables must be consistent.

*/ -]]

[[- define "validate" -]]
[[- if not (has (int (var "count" .)) (list 1 3 5)) -]]
[[- fail (printf "count must be 1, 3 or 5 (raft needs an odd number of voters); got %v" (var "count" .)) -]]
[[- end -]]
[[- if not (has (var "volume_type" .) (list "host" "csi")) -]]
[[- fail (printf "volume_type must be host or csi; got %q" (var "volume_type" .)) -]]
[[- end -]]
[[- if and (var "tls_disable" .) (ne (int (var "count" .)) 1) -]]
[[- fail "tls_disable = true is only allowed with count = 1; a multi-node cluster must use TLS (store tls_cert, tls_key and tls_ca in the Nomad Variable)" -]]
[[- end -]]
[[- if not (regexMatch "^[A-Za-z0-9_-]+$" (var "traefik_entrypoint" .)) -]]
[[- fail (printf "traefik_entrypoint must match [A-Za-z0-9_-]+; got %q" (var "traefik_entrypoint" .)) -]]
[[- end -]]
[[- if var "traefik_host" . -]]
[[- /* The host is written into a backtick-quoted HostSNI rule, so it may not
carry quotes, backticks, ${, {{, ports, wildcards or spaces. */ -]]
[[- if not (regexMatch "^([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?\\.)*[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$" (var "traefik_host" .)) -]]
[[- fail (printf "traefik_host must be a hostname; got %q" (var "traefik_host" .)) -]]
[[- end -]]
[[- if var "tls_disable" . -]]
[[- fail "traefik_host needs TLS, because the router uses HostSNI with TLS passthrough, which cannot route plain HTTP; unset tls_disable" -]]
[[- end -]]
[[- else -]]
[[- /* Keep the default in step with variables.hcl. */ -]]
[[- if ne (var "traefik_entrypoint" .) "https" -]]
[[- fail "traefik_entrypoint applies only with traefik_host; set traefik_host" -]]
[[- end -]]
[[- end -]]
[[- /* Values below are written into quoted HCL or into consul-template text,
so each one is limited to a fixed character set. The job name also names
services (RFC 1123 labels; <job>-active must stay within 63 characters) and
Traefik routers. */ -]]
[[- if not (regexMatch "^[A-Za-z0-9]([A-Za-z0-9-]{0,54}[A-Za-z0-9])?$" (coalesce (var "job_name" .) (meta "pack.name" .))) -]]
[[- fail (printf "job name must match [A-Za-z0-9-], start and end with a letter or digit, at most 56 characters; got %q" (coalesce (var "job_name" .) (meta "pack.name" .))) -]]
[[- end -]]
[[- if and (var "tls_servername" .) (not (regexMatch "^[A-Za-z0-9.-]+$" (var "tls_servername" .))) -]]
[[- fail (printf "tls_servername must match [A-Za-z0-9.-]+; got %q" (var "tls_servername" .)) -]]
[[- end -]]
[[- if and (var "nomad_var_path" .) (not (regexMatch "^[A-Za-z0-9_~-]+(/[A-Za-z0-9_~-]+)*$" (var "nomad_var_path" .))) -]]
[[- fail (printf "nomad_var_path must be path segments of [A-Za-z0-9_~-] with no leading or trailing slash; got %q" (var "nomad_var_path" .)) -]]
[[- end -]]
[[- if not (regexMatch "^[A-Za-z0-9._-]+$" (var "volume_source" .)) -]]
[[- fail (printf "volume_source must match [A-Za-z0-9._-]+; got %q" (var "volume_source" .)) -]]
[[- end -]]
[[- if and (var "region" .) (not (regexMatch "^[A-Za-z0-9._-]+$" (var "region" .))) -]]
[[- fail (printf "region must match [A-Za-z0-9._-]+; got %q" (var "region" .)) -]]
[[- end -]]
[[- if not (regexMatch "^[A-Za-z0-9][A-Za-z0-9._/:-]*$" (var "image" .)) -]]
[[- fail (printf "image must match [A-Za-z0-9][A-Za-z0-9._/:-]*; got %q" (var "image" .)) -]]
[[- end -]]
[[- if or (eq (var "openbao_version" .) "latest") (not (regexMatch "^[A-Za-z0-9_][A-Za-z0-9._-]*$" (var "openbao_version" .))) -]]
[[- fail (printf "openbao_version must be a pinned image tag matching [A-Za-z0-9_][A-Za-z0-9._-]* and not latest; got %q" (var "openbao_version" .)) -]]
[[- end -]]
[[- if not (has (var "seal_type" .) (list "shamir" "static" "transit")) -]]
[[- fail (printf "seal_type must be shamir, static or transit; got %q" (var "seal_type" .)) -]]
[[- end -]]
[[- if eq (var "seal_type" .) "transit" -]]
[[- /* These values are rendered inside an HCL heredoc that Nomad and then
consul-template parse, so a quote, ${ or {{ must never get through. */ -]]
[[- if not (var "transit_address" .) -]]
[[- fail "seal_type transit requires transit_address" -]]
[[- end -]]
[[- if not (regexMatch "^https?://(\\[[0-9A-Fa-f:.]+\\]|[A-Za-z0-9.-]+)(:[0-9]{1,5})?/?$" (var "transit_address" .)) -]]
[[- fail (printf "transit_address must be a http(s) URL with host and optional port, no path; got %q" (var "transit_address" .)) -]]
[[- end -]]
[[- if and (hasPrefix "http://" (var "transit_address" .)) (not (var "tls_disable" .)) -]]
[[- fail "transit_address must use https:// (the seal token is sent on every request); http is allowed only with tls_disable = true" -]]
[[- end -]]
[[- if not (var "transit_key_name" .) -]]
[[- fail "seal_type transit requires transit_key_name" -]]
[[- end -]]
[[- if not (regexMatch "^[A-Za-z0-9._-]+$" (var "transit_key_name" .)) -]]
[[- fail (printf "transit_key_name must match [A-Za-z0-9._-]+; got %q" (var "transit_key_name" .)) -]]
[[- end -]]
[[- if not (regexMatch "^[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*/?$" (var "transit_mount_path" .)) -]]
[[- fail (printf "transit_mount_path must be path segments of [A-Za-z0-9._-]; got %q" (var "transit_mount_path" .)) -]]
[[- end -]]
[[- if and (var "transit_namespace" .) (not (regexMatch "^[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*/?$" (var "transit_namespace" .))) -]]
[[- fail (printf "transit_namespace must be path segments of [A-Za-z0-9._-]; got %q" (var "transit_namespace" .)) -]]
[[- end -]]
[[- if and (var "transit_tls_server_name" .) (not (regexMatch "^[A-Za-z0-9.-]+$" (var "transit_tls_server_name" .))) -]]
[[- fail (printf "transit_tls_server_name must match [A-Za-z0-9.-]+; got %q" (var "transit_tls_server_name" .)) -]]
[[- end -]]
[[- else -]]
[[- /* Keep the mount_path default here in step with variables.hcl. */ -]]
[[- if or (var "transit_address" .) (var "transit_key_name" .) (var "transit_namespace" .) (var "transit_tls_server_name" .) (var "transit_tls_ca" .) (ne (var "transit_mount_path" .) "transit/") -]]
[[- fail "transit_* variables apply only with seal_type = transit; set seal_type" -]]
[[- end -]]
[[- end -]]
[[- if eq (var "seal_type" .) "static" -]]
[[- if not (var "static_seal_key_id" .) -]]
[[- fail "seal_type static requires static_seal_key_id (a non-empty key id)" -]]
[[- end -]]
[[- if not (regexMatch "^[A-Za-z0-9._-]+$" (var "static_seal_key_id" .)) -]]
[[- fail (printf "static_seal_key_id must match [A-Za-z0-9._-]+; got %q" (var "static_seal_key_id" .)) -]]
[[- end -]]
[[- if and (var "static_seal_previous_key_id" .) (not (regexMatch "^[A-Za-z0-9._-]+$" (var "static_seal_previous_key_id" .))) -]]
[[- fail (printf "static_seal_previous_key_id must match [A-Za-z0-9._-]+; got %q" (var "static_seal_previous_key_id" .)) -]]
[[- end -]]
[[- if eq (var "static_seal_previous_key_id" .) (var "static_seal_key_id" .) -]]
[[- fail "static_seal_previous_key_id must differ from static_seal_key_id" -]]
[[- end -]]
[[- else -]]
[[- if or (var "static_seal_key_id" .) (var "static_seal_previous_key_id" .) -]]
[[- fail "static_seal_key_id and static_seal_previous_key_id apply only with seal_type = static; set seal_type" -]]
[[- end -]]
[[- end -]]
[[- end -]]

[[- /*

## `seal_stanza` helper

The one place seal blocks are rendered. shamir prints nothing. static and transit point
at files written by `seal_key_template`. token is read through file://
without trimming; tls_ca_cert is a plain path, not file://.

*/ -]]

[[- define "seal_stanza" -]]
[[- if eq (var "seal_type" .) "static" ]]

          seal "static" {
            current_key_id  = [[ var "static_seal_key_id" . | quote ]]
            current_key     = "file:///secrets/static-seal-current.key"
[[- if var "static_seal_previous_key_id" . ]]
            previous_key_id = [[ var "static_seal_previous_key_id" . | quote ]]
            previous_key    = "file:///secrets/static-seal-previous.key"
[[- end ]]
          }
[[- else if eq (var "seal_type" .) "transit" ]]

          seal "transit" {
            address         = [[ var "transit_address" . | quote ]]
            mount_path      = [[ var "transit_mount_path" . | quote ]]
            key_name        = [[ var "transit_key_name" . | quote ]]
            token           = "file:///secrets/transit-seal.token"
[[- if var "transit_namespace" . ]]
            namespace       = [[ var "transit_namespace" . | quote ]]
[[- end ]]
[[- if var "transit_tls_server_name" . ]]
            tls_server_name = [[ var "transit_tls_server_name" . | quote ]]
[[- end ]]
[[- if var "transit_tls_ca" . ]]
            tls_ca_cert     = "/secrets/transit-seal-ca.crt"
[[- end ]]
          }
[[- end ]]
[[- end -]]

[[- /*

## `seal_key_template` helper

A template block that writes one Variable item to a file under secrets/.
Arguments: dict "ctx" <context> "item" <Variable item name> "dest" <file>.
OpenBao reads the file without trimming and picks the key format by length,
so trimSpace and the closing `-}}` keep the trailing newline out of the file.

*/ -]]

[[- define "seal_key_template" -]]
      template {
        data                 = <<-EOT
          {{ with nomadVar "[[ template "nomad_var_path" .ctx ]]" }}{{ .[[ .item ]].Value | trimSpace }}{{ end -}}
        EOT
        destination          = "[[ .dest ]]"
        change_mode          = "noop"
        error_on_missing_key = true
      }
[[- end -]]
