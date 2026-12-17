# Changelog

## Unreleased

- Scaffold the pack: base variables, a minimal job and the test harness.
- Single-node server: `bao server -config`, raft on a host volume (`volume_source`), Shamir seal, API TLS from a Nomad Variable (`nomad_var_path`), `tls_disable` for count 1 only.
- Reject counts other than 1, 3 and 5 at render time. Default count is 1: a first render places on a single-node cluster, and clustering (retry_join) arrives in a later release.
- Register services `<job>` and `<job>-active` (nomad provider) on every alloc. Neither check restarts a node; `<job>-active` uses `on_update = "ignore"` so deployments do not wait on it.
- Raft clusters (count 3 or 5): `retry_join` blocks rendered from `nomadService` with the CA, `distinct_hosts` constraint, `tls_servername` variable. The config template uses `change_mode = "noop"` so peer changes do not restart and reseal nodes.
- Storage: `volume_type` host (default) or csi; csi uses per_alloc volumes `<volume_source>[N]` (file-system, single-node-writer). Raft node IDs are no longer set from the alloc index; OpenBao stores a generated ID in the raft directory on the data volume, so identity follows the data.
- Rolling updates: `max_parallel = 1`, `auto_revert = false`. With count > 1 the deployment health gate is manual: mark each replaced node healthy after unsealing it, so quorum is not lost.
- Seal: `seal_type` (shamir default, static, transit). Static seal reads the key from the Nomad Variable into `secrets/` with `static_seal_key_id` and optional `static_seal_previous_key_id` for rotation. Manual health gate kept for count > 1.
- Seal: `seal_type = transit` renders `seal "transit"` with `transit_address`, `transit_mount_path`, `transit_key_name`, optional `transit_namespace` and `transit_tls_server_name`. The token (`transit_seal_token`) and optional CA (`transit_tls_ca`, item `transit_seal_ca`) come from the Nomad Variable into `secrets/`. `http://` addresses need `tls_disable`. Manual health gate kept for count > 1.
- Optional Traefik TCP router with TLS passthrough (`traefik_host`, `traefik_entrypoint`), tagged on the `<job>` service. Adds `shutdown_delay = "20s"` when set.
- Tests: `tests/smoke.sh` runs a three-node cluster in Docker from the rendered config (Shamir and static seal: init, unseal, join, failover, rejoin, auto-unseal). Run manually; not part of `validate.sh`.
