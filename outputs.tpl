OpenBao deployed.
[[ if var "tls_disable" . ]]
WARNING: TLS is disabled. Unseal keys and tokens travel in plain text; use only for testing.
[[ else ]]
TLS: the Nomad Variable [[ template "nomad_var_path" . ]] must hold the keys tls_cert, tls_key and tls_ca.
[[ end ]]
Next steps:
  1. Check status: ramble status [[ template "job_id" . ]]
  2. View logs: ramble logs [[ template "job_id" . ]] -task openbao
