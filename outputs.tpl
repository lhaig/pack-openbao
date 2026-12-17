OpenBao deployed.
[[ if var "tls_disable" . ]]
WARNING: TLS is disabled. Unseal keys and tokens travel in plain text; use only for testing.
[[ else ]]
TLS: the Nomad Variable [[ template "nomad_var_path" . ]] must hold the keys tls_cert, tls_key and tls_ca.
[[ end ]]
[[ if eq (var "seal_type" .) "static" ]]
Static seal: the Nomad Variable [[ template "nomad_var_path" . ]] must also hold the key static_seal_key[[ if var "static_seal_previous_key_id" . ]] and static_seal_previous_key[[ end ]], as base64 or hex with no newline.
[[ end ]]
[[ if gt (int (var "count" .)) 1 ]]
[[ if eq (var "seal_type" .) "static" ]]
Deployments wait for manual health: nodes unseal themselves; check bao status and raft list-peers, then mark each node healthy via /v1/deployment/allocation-health.
[[ else ]]
Deployments wait for manual health: after unsealing each node, mark it healthy via /v1/deployment/allocation-health.
[[ end ]]
[[ end ]]
Next steps:
  1. Check status: ramble status [[ template "job_id" . ]]
  2. View logs: ramble logs [[ template "job_id" . ]] -task openbao
