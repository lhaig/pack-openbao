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

Fails rendering on unsupported input: count must be 1, 3 or 5, and
tls_disable is only allowed with a single node.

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
[[- end -]]
