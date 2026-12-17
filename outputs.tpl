OpenBao deployed.
[[ if var "tls_disable" . ]]
WARNING: TLS is disabled. Unseal keys and tokens travel in plain text. Use only for testing.
[[ else ]]
TLS: the Nomad Variable [[ template "nomad_var_path" . ]] must hold the items tls_cert, tls_key and tls_ca. The certificate needs SANs for the node addresses.
[[ end ]]
[[ if var "traefik_host" . ]]
Traefik: TCP passthrough on entrypoint [[ var "traefik_entrypoint" . ]]. Set BAO_ADDR=https://[[ var "traefik_host" . ]], with the port if the entrypoint is not on 443. The OpenBao certificate must include [[ var "traefik_host" . ]] as a SAN.
[[ end ]]
[[ if eq (var "seal_type" .) "static" ]]
Static seal: the Nomad Variable [[ template "nomad_var_path" . ]] must [[ if not (var "tls_disable" .) ]]also [[ end ]]hold the key static_seal_key[[ if var "static_seal_previous_key_id" . ]] and static_seal_previous_key[[ end ]], in base64 or hex with no newline.
[[ end ]]
[[ if eq (var "seal_type" .) "transit" ]]
Transit seal: the Nomad Variable [[ template "nomad_var_path" . ]] must [[ if not (var "tls_disable" .) ]]also [[ end ]]hold the key transit_seal_token[[ if var "transit_tls_ca" . ]] and transit_seal_ca (PEM)[[ end ]], with no newline in the token. The token needs update on [[ var "transit_mount_path" . | trimSuffix "/" ]]/encrypt/[[ var "transit_key_name" . ]] and [[ var "transit_mount_path" . | trimSuffix "/" ]]/decrypt/[[ var "transit_key_name" . ]].
[[ end ]]
[[ if gt (int (var "count" .)) 1 ]]
[[ if ne (var "seal_type" .) "shamir" ]]
Deployments wait for manual health. Nodes unseal themselves. Check bao status and bao operator raft list-peers, then mark each node healthy.
[[ else ]]
Deployments wait for manual health. Unseal each node, then mark it healthy.
[[ end ]]
Mark a node healthy:
  echo '{"HealthyAllocationIDs":["<alloc id>"]}' | nomad operator api -X PUT /v1/deployment/allocation-health/<deployment id>
[[ end ]]
Follow the deployment (wander has the same subcommands):
  nomad job status [[ template "job_id" . ]]
  nomad job deployments -latest [[ template "job_id" . ]]
  nomad deployment status -monitor <deployment id>
  nomad alloc logs -f <alloc id> openbao
See README: Initialise and unseal, Deployments and health marking, Upgrades
