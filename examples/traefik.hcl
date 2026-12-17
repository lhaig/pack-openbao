// Three-node cluster behind a Traefik TCP router with TLS passthrough.
//
// Traefik forwards connections by SNI and does not terminate TLS. Clients
// see the OpenBao certificate, which needs the traefik_host name as a SAN
// next to the node IPs (NOMAD_ADDR_api).
//
// Write the Variable. `nomad var put` replaces every item at the path.
//
//   nomad var put -force nomad/jobs/openbao \
//     tls_cert=@server.crt \
//     tls_key=@server.key \
//     tls_ca=@ca.crt
//
// Clients then use:
//   export BAO_ADDR=https://bao.example.com
//   export BAO_CACERT=ca.crt
//
// Usage:
//   nomad-pack run . -f examples/traefik.hcl

count = 3

traefik_host       = "bao.example.com"
traefik_entrypoint = "https"
