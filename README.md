# pack-openbao

A Nomad Pack that runs OpenBao, a community fork of Vault, as a Nomad job.

## Variables

- `job_name`: job name, defaults to the pack name.
- `region`: Nomad region for the job.
- `datacenters`: eligible datacenters.
- `count`: number of OpenBao servers; must be 1, 3 or 5. Default 1.
- `image`: container image repository.
- `openbao_version`: pinned image tag.
- `nomad_var_path`: path of the Nomad Variable holding `tls_cert`, `tls_key` and `tls_ca` (PEM), plus `static_seal_key` (and `static_seal_previous_key` while rotating) with a static seal; defaults to `nomad/jobs/<job name>`. Not needed when `tls_disable` is true.
- `tls_disable`: disable TLS on the API listener. For testing only; allowed only with `count` = 1. Default false.
- `volume_source`: volume name for raft data. For `host`, the host volume name, which must exist on every eligible node. For `csi`, the base name; `per_alloc` appends the index. Default `openbao-data`.
- `volume_type`: `host` (default) or `csi`. See Storage.
- `tls_servername`: server name nodes check on each other's certificate when joining over the API. Empty (default) verifies by IP, so the certificate needs IP SANs.
- `seal_type`: `shamir` (default, no seal block, manual unseal), `static` (auto-unseal from a key in the Nomad Variable) or `transit` (rejected at render time: not yet supported).
- `static_seal_key_id`: id of the current static seal key. Required and non-empty with `seal_type = static`; letters, digits, `.`, `_` and `-` only. Setting it with another seal type fails.
- `static_seal_previous_key_id`: id of the previous key, set only during rotation. Must differ from `static_seal_key_id`.

## Static seal

With `seal_type = static` each node renders `seal "static"` with `current_key = "file:///secrets/static-seal-current.key"`. The key comes from the item `static_seal_key` of the Nomad Variable at `nomad_var_path`, written by a template with `error_on_missing_key = true` into `secrets/` (never an environment variable, never `local/`). The seal key templates use `change_mode = "noop"`: the seal config is read only at startup, and a restart on a Variable write would restart every node at once with the old key id and the new key, leaving the cluster sealed.

Trust chains to Nomad's Variable encryption (its keyring). Anyone who can read the Variable can unseal OpenBao, so restrict ACLs on that path. Keep a copy of the key outside the cluster: without it the data cannot be unsealed.

Key format: OpenBao reads the file byte for byte, without trimming, and picks the format by length: 64 characters hex, 44 characters base64, 43 characters unpadded URL-safe base64, or 32 raw bytes. Any other length, including a trailing newline, stops the node starting. The template trims whitespace, so store a text key:

```
openssl rand -base64 32     # or: openssl rand -hex 32
```

`nomad var put` replaces every item at the path, so include `tls_cert`, `tls_key` and `tls_ca` when writing the key (or edit with `nomad var get -out json`). With an auto seal `bao operator init` returns recovery keys, not unseal keys.

Rotation:

1. Write the new key to `static_seal_key` and the old key to `static_seal_previous_key`.
2. Straight away, deploy with `static_seal_key_id` set to the new id and `static_seal_previous_key_id` set to the old id. A node that restarts between steps 1 and 2 stays sealed until the deploy lands, so do them back to back.
3. After the rollout, make sure a node with the new config has been active (`bao operator step-down` if needed): the active node re-encrypts the stored keys with the current key.
4. In a later deploy, remove `static_seal_previous_key_id` and then the `static_seal_previous_key` item.

Shamir to static migration is manual; the pack does not automate it. Deploy with `seal_type = static`; each replaced node comes up sealed. Run `bao operator unseal -migrate` with the Shamir keys on each node, standbys first, then step down the active node. See seal migration in the OpenBao documentation: <https://openbao.org/docs/concepts/seal/>.

With `count` > 1 the update gate stays manual with a static seal: nodes unseal themselves, but the TCP check cannot see a node left sealed by a wrong key, key id or key file, and a timer gate would roll that fault onto the next node. Check `bao status` and `bao operator raft list-peers`, then mark the node healthy.

## Storage

- `host` (default): one host volume named `volume_source` on every eligible node, mounted at `/openbao/file`. The data belongs to that host.
- `csi`: create `count` volumes named `<volume_source>[0]` to `<volume_source>[count-1]` in the job namespace, each with access mode `single-node-writer` and attachment mode `file-system`. The job uses `per_alloc`, so allocation N mounts index N. Example spec for index 0 (`nomad volume create`, adjust `plugin_id` and parameters for your driver; repeat for each index):

```
id        = "openbao-data[0]"
name      = "openbao-data[0]"
type      = "csi"
plugin_id = "<plugin id>"

capability {
  access_mode     = "single-node-writer"
  attachment_mode = "file-system"
}
```

- Node IDs are not set in the config. OpenBao generates one and stores it in the raft directory, so a node keeps its identity with its data. `bao operator raft list-peers` therefore shows UUIDs; identify peers by address.
- A node removed from the raft cluster keeps its old data. Wipe its volume before that host or volume is reused.
- The image start script chowns `/openbao/file`. A CSI driver that refuses chown (for example NFS with root_squash) breaks start-up.
- Do not add canaries to the update block: Nomad rejects them with `per_alloc`.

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

The first deployment needs the same step per node. If nothing is marked within one hour the deployment fails and the remaining nodes keep running.
