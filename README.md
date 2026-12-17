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
