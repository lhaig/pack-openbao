// Three-node cluster with the Shamir seal and CSI volumes.
//
// Nodes start sealed. Initialise one node and unseal every node by hand.
//
// Create three CSI volumes named bao-raft[0], bao-raft[1] and bao-raft[2]
// in the job namespace before deploying. Volume spec for index 0:
//
//   id        = "bao-raft[0]"
//   name      = "bao-raft[0]"
//   type      = "csi"
//   plugin_id = "<plugin id>"
//
//   capability {
//     access_mode     = "single-node-writer"
//     attachment_mode = "file-system"
//   }
//
// Create it with `nomad volume create <file>`. Repeat for indexes 1 and 2.
//
// Write the Variable. `nomad var put` replaces every item at the path.
//
//   nomad var put -force nomad/jobs/openbao \
//     tls_cert=@server.crt \
//     tls_key=@server.key \
//     tls_ca=@ca.crt
//
// The server certificate needs a SAN for every node IP (NOMAD_ADDR_api).
//
// Usage:
//   nomad-pack run . -f examples/cluster-shamir-csi.hcl

count = 3

volume_type   = "csi"
volume_source = "bao-raft"
