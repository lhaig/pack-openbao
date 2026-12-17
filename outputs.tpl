OpenBao deployed.
[[ if var "tls_disable" . ]]
WARNING: TLS is disabled. Unseal keys and tokens travel in plain text; use only for testing.
[[ else ]]
TLS: the Nomad Variable [[ template "nomad_var_path" . ]] must hold the keys tls_cert, tls_key and tls_ca.
[[ end ]]
[[ if var "traefik_host" . ]]
Traefik: TCP passthrough on entrypoint [[ var "traefik_entrypoint" . ]]. BAO_ADDR=https://[[ var "traefik_host" . ]] (add the port if that entrypoint is not on 443). The OpenBao certificate must include [[ var "traefik_host" . ]] as a SAN.
[[ end ]]
[[ if eq (var "seal_type" .) "static" ]]
Static seal: the Nomad Variable [[ template "nomad_var_path" . ]] must also hold the key static_seal_key[[ if var "static_seal_previous_key_id" . ]] and static_seal_previous_key[[ end ]], as base64 or hex with no newline.
[[ end ]]
[[ if eq (var "seal_type" .) "transit" ]]
Transit seal: the Nomad Variable [[ template "nomad_var_path" . ]] must also hold the key transit_seal_token[[ if var "transit_tls_ca" . ]] and transit_seal_ca (PEM)[[ end ]], with no newline in the token. The token needs update on [[ var "transit_mount_path" . | trimSuffix "/" ]]/encrypt/[[ var "transit_key_name" . ]] and [[ var "transit_mount_path" . | trimSuffix "/" ]]/decrypt/[[ var "transit_key_name" . ]].
[[ end ]]
[[ if gt (int (var "count" .)) 1 ]]
[[ if ne (var "seal_type" .) "shamir" ]]
Deployments wait for manual health: nodes unseal themselves; check bao status and raft list-peers, then mark each node healthy via /v1/deployment/allocation-health.
[[ else ]]
Deployments wait for manual health: after unsealing each node, mark it healthy via /v1/deployment/allocation-health.
[[ end ]]
[[ end ]]
Next steps:
  1. Check status: ramble status [[ template "job_id" . ]]
  2. View logs: ramble logs [[ template "job_id" . ]] -task openbao
