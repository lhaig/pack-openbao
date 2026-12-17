// Three-node cluster that auto-unseals through a transit key on another
// OpenBao or Vault server.
//
// The transit server must not run on this cluster. The token needs update
// on transit/encrypt/autounseal and transit/decrypt/autounseal and must be
// an orphan, periodic token.
//
// Write the Variable. `nomad var put` replaces every item at the path.
// transit_seal_ca is read because transit_tls_ca is true.
//
//   nomad var put -force nomad/jobs/openbao \
//     tls_cert=@server.crt \
//     tls_key=@server.key \
//     tls_ca=@ca.crt \
//     transit_seal_token="<token>" \
//     transit_seal_ca=@transit-ca.crt
//
// The server certificate needs a SAN for every node IP (NOMAD_ADDR_api).
//
// Usage:
//   nomad-pack run . -f examples/transit.hcl

count = 3

seal_type        = "transit"
transit_address  = "https://transit.example.com:8200"
transit_key_name = "autounseal"
transit_tls_ca   = true
