# Changelog

## Unreleased

- Scaffold the pack: base variables, a minimal job and the test harness.
- Single-node server: `bao server -config`, raft on a host volume (`volume_source`), Shamir seal, API TLS from a Nomad Variable (`nomad_var_path`), `tls_disable` for count 1 only.
- Reject counts other than 1, 3 and 5 at render time. Default count is 1: a first render places on a single-node cluster, and clustering (retry_join) arrives in a later release.
- Register services `<job>` and `<job>-active` (nomad provider) on every alloc. Neither check restarts a node; `<job>-active` uses `on_update = "ignore"` so deployments do not wait on it.
