# pack-openbao

A Nomad Pack that runs OpenBao, a community fork of Vault, as a Nomad job.

## Variables

- `job_name`: job name, defaults to the pack name.
- `region`: Nomad region for the job.
- `datacenters`: eligible datacenters.
- `count`: number of OpenBao servers.
- `image`: container image repository.
- `openbao_version`: pinned image tag.
