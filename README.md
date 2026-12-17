# pack-openbao

A Nomad Pack that runs OpenBao, a community fork of Vault, as a Nomad job.

## Variables

- `job_name`: job name, defaults to the pack name.
- `region`: Nomad region for the job.
- `datacenters`: eligible datacenters.
- `count`: number of OpenBao servers; must be 1, 3 or 5. Default 1.
- `image`: container image repository.
- `openbao_version`: pinned image tag.
- `nomad_var_path`: path of the Nomad Variable holding `tls_cert`, `tls_key` and `tls_ca` (PEM); defaults to `nomad/jobs/<job name>`. Not needed when `tls_disable` is true.
- `tls_disable`: disable TLS on the API listener. For testing only; allowed only with `count` = 1. Default false.
- `volume_source`: name of the Nomad host volume for raft data; it must exist with the same name on every node. Default `openbao-data`.
- `tls_servername`: server name nodes check on each other's certificate when joining over the API. Empty (default) verifies by IP, so the certificate needs IP SANs.

## Services

Every allocation registers two services with the Nomad provider, named from the job name (`openbao` and `openbao-active` by default).

- `<job>`: lists every node, including sealed, standby and uninitialised ones. With TLS on the check is TCP, because Nomad cannot skip certificate verification or use a CA for service checks on the Nomad provider. With `tls_disable` it is an HTTP check on `/v1/sys/health?standbyok=true&sealedcode=200&uninitcode=200`. This check is the deployment health gate: it means the listener is up.
- `<job>-active`: an HTTP(S) check on `/v1/sys/health` with default response codes, so only the active node passes. It uses `on_update = "ignore"`, so deployments do not wait on it. With TLS on it passes only if the Nomad clients trust the CA that signed the server certificate and the certificate has IP SANs for the client addresses. Otherwise it shows critical on every node, which has no other effect.

Neither check restarts a node.

## Clusters and updates

With `count` 3 or 5 each node renders one `retry_join` block per peer, taken from the `<job>` service, using `/secrets/ca.crt` to verify the peer. The config template uses `change_mode = "noop"`, so peers appearing or disappearing never restart (and reseal) a node. Joins verify by IP unless `tls_servername` is set to a name the certificate carries.

On the first deploy the nodes start together, so most nodes render before their peers register and start with few or no join targets. Expect to do this on a first deploy. Restart that allocation (safe, it is uninitialised) or run `bao operator raft join`.

Rolling updates replace one node at a time (`max_parallel = 1`, `auto_revert = false`) and need distinct hosts. Nomad's checks cannot see seal state under TLS, so with `count` > 1 the deployment waits for manual health marking. After unsealing a replaced node and confirming it in `bao operator raft list-peers`, mark it healthy:

```
curl -X PUT -H "X-Nomad-Token: $NOMAD_TOKEN" \
  -d '{"HealthyAllocationIDs":["<alloc id>"]}' \
  $NOMAD_ADDR/v1/deployment/allocation-health/<deployment id>
```

The first deployment needs the same step per node. If nothing is marked within one hour the deployment fails and the remaining nodes keep running. A full runbook is still to come.
