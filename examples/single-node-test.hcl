// Single node without TLS. FOR TESTING ONLY.
//
// The API listener uses plain HTTP. Unseal keys and tokens travel in plain
// text. Do not use this file for data that matters. The pack allows
// tls_disable only with count = 1. No Nomad Variable is needed with the
// Shamir seal.
//
// Usage:
//   nomad-pack run . -f examples/single-node-test.hcl

count = 1

tls_disable = true
