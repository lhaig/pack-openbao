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

## `region` helper

Conditionally renders the region if set.

*/ -]]

[[ define "region" -]]
[[- if var "region" . -]]
  region = "[[ var "region" . ]]"
[[- end -]]
[[- end -]]
