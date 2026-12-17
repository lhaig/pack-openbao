// Three-node cluster with a static seal.
//
// Nodes unseal themselves from a key held in the Nomad Variable. Anyone who
// can read the Variable can unseal OpenBao.
//
// Write the Variable first. `nomad var put` replaces every item at the path,
// so the command lists all of them. -force skips the check-and-set guard.
//
//   nomad var put -force nomad/jobs/openbao \
//     tls_cert=@server.crt \
//     tls_key=@server.key \
//     tls_ca=@ca.crt \
//     static_seal_key="$(openssl rand -base64 32)"
//
// The server certificate needs a SAN for every node IP (NOMAD_ADDR_api).
// Keep a copy of the seal key outside the cluster.
//
// Usage:
//   nomad-pack run . -f examples/cluster-static.hcl

count = 3

seal_type          = "static"
static_seal_key_id = "key-1"

// Host volume named openbao-data on every eligible node.
volume_type   = "host"
volume_source = "openbao-data"
