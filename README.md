# pack-openbao

A Nomad Pack that runs OpenBao, a community fork of Vault, as a Nomad job.

## Variables

- `job_name`: job name, defaults to the pack name.
- `region`: Nomad region for the job.
- `datacenters`: eligible datacenters.
- `count`: number of OpenBao servers; must be 1, 3 or 5. Default 1.
- `image`: container image repository.
- `openbao_version`: pinned image tag.
- `nomad_var_path`: path of the Nomad Variable holding `tls_cert`, `tls_key` and `tls_ca` (PEM), plus `static_seal_key` (and `static_seal_previous_key` while rotating) with a static seal, or `transit_seal_token` (and `transit_seal_ca` when `transit_tls_ca` is true) with a transit seal; defaults to `nomad/jobs/<job name>`. Not needed when `tls_disable` is true.
- `tls_disable`: disable TLS on the API listener. For testing only; allowed only with `count` = 1. Default false.
- `volume_source`: volume name for raft data. For `host`, the host volume name, which must exist on every eligible node. For `csi`, the base name; `per_alloc` appends the index. Default `openbao-data`.
- `volume_type`: `host` (default) or `csi`. See Storage.
- `tls_servername`: server name nodes check on each other's certificate when joining over the API. Empty (default) verifies by IP, so the certificate needs IP SANs.
- `traefik_host`: hostname for a Traefik TCP router with TLS passthrough. Empty (default) adds no tags. Must be a plain hostname; refused with `tls_disable`; needs `job_name` to match `[A-Za-z0-9_-]+`; the certificate must carry it as a SAN. See Traefik.
- `traefik_entrypoint`: Traefik entrypoint for the router. Default `https`, following nomad-traefik; must match `[A-Za-z0-9_-]+`. Setting it without `traefik_host` fails.
- `seal_type`: `shamir` (default, no seal block, manual unseal), `static` (auto-unseal from a key in the Nomad Variable) or `transit` (auto-unseal through a transit key on another OpenBao or Vault).
- `static_seal_key_id`: id of the current static seal key. Required and non-empty with `seal_type = static`; letters, digits, `.`, `_` and `-` only. Setting it with another seal type fails.
- `static_seal_previous_key_id`: id of the previous key, set only during rotation. Must differ from `static_seal_key_id`.
- `transit_address`: URL of the transit server, host and optional port, no path. Required with `seal_type = transit`. Must be `https://` because the seal token is sent on every request; `http://` is accepted only with `tls_disable = true`.
- `transit_mount_path`: mount path of the transit engine; default `transit/`.
- `transit_key_name`: transit key that wraps the root key. Required with `seal_type = transit`; letters, digits, `.`, `_` and `-` only.
- `transit_namespace`: namespace of the transit mount. Optional.
- `transit_tls_server_name`: server name used to verify the transit certificate. Optional.
- `transit_tls_ca`: when true, the Variable item `transit_seal_ca` is written to `secrets/` and set as `tls_ca_cert`. Default false.

All `transit_*` variables are rejected unless `seal_type = transit`. Values are checked at render time against fixed character sets, because they are written into the job's config template.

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

## Transit seal

With `seal_type = transit` each node renders `seal "transit"` with `address`, `mount_path`, `key_name` and `token = "file:///secrets/transit-seal.token"`. OpenBao reads the token from the file without trimming it, so the pack writes the Variable item `transit_seal_token` with `trimSpace` and no trailing newline, with `error_on_missing_key = true`. The token never goes into an environment variable. With `transit_tls_ca = true` the item `transit_seal_ca` (PEM) is written to `secrets/transit-seal-ca.crt` and set as `tls_ca_cert`. The CA is added to the system roots, not substituted for them. With TLS on, `BAO_CACERT` also reaches the transit client, so the cluster CA is trusted for the transit server as well.

Both templates use `change_mode = "noop"`: the token and CA are read once at startup and renewed inside the process. A restart on a Variable write would restart every node at once, and a bad token would take down the whole cluster. To rotate, write the new item, then run `nomad alloc restart` on one node at a time.

Policy for the token, on the transit server (`transit/` and `autounseal` are the defaults to replace with `transit_mount_path` and `transit_key_name`):

```hcl
path "transit/encrypt/autounseal" {
  capabilities = ["update"]
}

path "transit/decrypt/autounseal" {
  capabilities = ["update"]
}
```

Create an orphan, periodic token and keep the `default` policy, which allows `auth/token/renew-self`:

```
bao token create -orphan -period=24h -policy=autounseal
```

The seal wrapper renews the token itself. At startup it calls renew-self once; if that fails (non-periodic token, no renew-self) it logs that renewal is disabled and never retries, and the token then expires silently. All nodes share one token, so any running node keeps it alive. If every node is down for longer than the period the token expires, and you must write a new `transit_seal_token` and restart the nodes.

When the transit server is down:

- At startup the wrapper makes a test encrypt call. If it fails, `bao server` exits with "Error configuring seal" and Nomad applies the restart policy: a few local restarts, then the allocation fails and is rescheduled. An unreachable address can take minutes to fail because the client retries and has a 60 second timeout.
- If transit answers at startup but decrypt fails later in startup, the process stays up, sealed, and retries every 5 seconds.
- A node that is already unsealed stays unsealed when transit goes away.

Do not run the transit server on the cluster it unseals. A follow-up could tune the `restart` block for this case; the pack does not change it.

Shamir to transit migration is manual, as with static: deploy with `seal_type = transit`, then run `bao operator unseal -migrate` with the Shamir keys on each node, standbys first, then step down the active node. Migration between auto seals (static to transit or back) is not supported by the pack: it needs both seal blocks in the config, the old one with `disabled = "true"`. See <https://openbao.org/docs/concepts/seal/>.

With `count` > 1 the update gate stays manual with a transit seal, for the same reason as with static: a wrong key name or missing policy makes the process exit, and a decrypt failure leaves a node sealed while the TCP check passes. A timer gate would roll the same fault onto the next node.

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

## Traefik

Set `traefik_host` to register a Traefik TCP router with TLS passthrough: `HostSNI(<host>)` on `traefik_entrypoint`, with `tls.passthrough=true`. Traefik never terminates TLS.

- Clients see OpenBao's own certificate, so it must list `traefik_host` as a SAN. Set `BAO_ADDR=https://<host>` (add the port if the entrypoint is not on 443) and `BAO_CACERT` to the operator CA.
- The tags are on the `<job>` service, not `<job>-active`. Traefik's Nomad provider filters only on `traefik.enable` and constraints; Nomad's service registrations carry no check status (Traefik v3.0, as pinned in nomad-traefik, through v3.8.3). Tags on `<job>-active` would still route to every node.
- Routing therefore goes to every node. Standbys forward requests to the active node over the cluster port. A sealed node answers 503, so after a restart about 1 in N requests fail until the node is unsealed. Clients should retry.
- The router and service names come from `job_name`, which must match `[A-Za-z0-9_-]+` when `traefik_host` is set, so two installs do not collide.
- `traefik_host` is refused with `tls_disable`: a HostSNI router cannot match plain HTTP.
- The router matches on SNI. A client that sends none, such as one using an IP address in `BAO_ADDR`, does not match. Share the entrypoint with HTTP routers as usual; Traefik checks TCP routers first.
- With `traefik_host` the group gets `shutdown_delay = "20s"`, longer than Traefik's default 15s refresh interval, so Traefik drops a node before it stops. Each rolling step takes 20s longer.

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

## Testing

`tests/validate.sh` renders the pack and checks the output; it does not start Docker.

`tests/smoke.sh` runs a three-node cluster in Docker from the pack's rendered `config.hcl` template: init, unseal, `raft join`, failover and rejoin with the Shamir seal, then auto-unseal after restart with a static seal. It also shows the first-deploy race described under Clusters and updates. It needs `docker`, `nomad-pack`, `openssl` and `jq`, takes a few minutes, and is not part of `validate.sh`.

```
tests/smoke.sh
SMOKE_SUBNET=10.99.5.0/24 tests/smoke.sh   # if the default 172.29.83.0/24 is in use
```

It creates a throwaway CA, certificates and keys in a temporary directory and removes its containers, volumes, network and files on exit.
