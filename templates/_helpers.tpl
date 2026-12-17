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
[[- if not (has (var "seal_type" .) (list "shamir" "static" "transit")) -]]
[[- fail (printf "seal_type must be shamir, static or transit; got %q" (var "seal_type" .)) -]]
[[- end -]]
[[- if eq (var "seal_type" .) "transit" -]]
[[- fail "seal_type transit is not yet supported" -]]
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

The one place seal blocks are rendered. shamir prints nothing. static points
at key files written by `seal_key_template`.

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
