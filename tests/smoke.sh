#!/usr/bin/env bash
# Cluster smoke test: three OpenBao containers in Docker, configured from the
# pack's own rendered config.hcl template. Run manually; it is not part of
# validate.sh and needs Docker, nomad-pack, openssl and jq. Takes a few
# minutes plus the first image pull. Everything it creates (containers,
# volumes, network, temp dir) carries the name prefix and label of this run and
# is removed on exit, including after a failure or Ctrl-C.
#
#   tests/smoke.sh
#   SMOKE_SUBNET=10.99.5.0/24 tests/smoke.sh   # if the default subnet clashes
#
# How the config is derived. nomad-pack renders the job; the config.hcl
# template inside it is consul-template text. This script extracts that text
# (the heredoc whose destination is local/config.hcl) and does what Nomad's
# template runner would, using the Docker network instead of Nomad:
#   - {{ env "NOMAD_ADDR_api" }} / {{ env "NOMAD_ADDR_cluster" }} become
#     <container ip>:8200 / :8201 (each container has its own IP, so the
#     container ports stand in for Nomad's host-ip:dynamic-port pairs).
#   - the `range nomadService` body is emitted once per peer in the list given
#     to render_node, with {{ .Address }} / {{ .Port }} filled in. The template
#     skips the node's own registration with `if ne .AllocID (env
#     "NOMAD_ALLOC_ID")`; the script asserts that condition is present and
#     implements it by leaving the node itself out of the list, so each node's
#     retry_join names only the other nodes.
# Afterwards no `{{` or `[[` may remain, which catches template drift.
#
# AllocID: consul-template v0.42.0 (the version in Nomad v2.0.2), file
# dependency/nomad_service.go, line 43 declares `AllocID string` in
# NomadService; line 139 fills it from the registration.
#
# Cluster port: with count > 1 the pack uses the static cluster port 8201, because a replacement
# on a new port was unreachable for the raft leader (shown by an earlier version of the
# "follower returns" step, which moved a follower to 8301 and lost quorum). The step now
# replaces a follower on the same port. Not covered by this script: Nomad re-rendering.
# Docker restarts keep the rendered file; a Nomad restart re-renders it, but
# with existing raft data retry_join is ignored, so the result is the same.
set -euo pipefail

PACK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RUN="pobao-smoke-$$"
LABEL="pack-openbao-smoke=$RUN"
SUBNET="${SMOKE_SUBNET:-172.29.83.0/24}"
PREFIX="${SUBNET%/*}"; PREFIX="${PREFIX%.*}"   # /24 assumed
IPS=("$PREFIX.10" "$PREFIX.11" "$PREFIX.12")
NET="$RUN-net"
WORK=""
PASSES=0
FAILS=0
ABORTED=0
FINISHED=0

say()  { echo "$*"; }
pass() { PASSES=$((PASSES + 1)); say "  ok   $1"; }
fail() { FAILS=$((FAILS + 1)); say "  FAIL $1"; }
die()  { say "ABORT: $*"; ABORTED=1; exit 1; }

cleanup() {
  set +e
  local ids
  ids="$(docker ps -aq --filter "label=$LABEL")"
  # shellcheck disable=SC2086
  [ -z "$ids" ] || docker rm -f $ids >/dev/null 2>&1
  ids="$(docker volume ls -q --filter "label=$LABEL")"
  # shellcheck disable=SC2086
  [ -z "$ids" ] || docker volume rm $ids >/dev/null 2>&1
  ids="$(docker network ls -q --filter "label=$LABEL")"
  # shellcheck disable=SC2086
  [ -z "$ids" ] || docker network rm $ids >/dev/null 2>&1
  [ -n "$WORK" ] && rm -rf "$WORK"
  return 0
}

finish() {
  local rc=$?
  [ "$FINISHED" = 1 ] && return
  FINISHED=1
  if [ "$rc" != 0 ] && [ "$ABORTED" = 0 ] && [ "$FAILS" = 0 ]; then ABORTED=1; fi
  cleanup
  if command -v docker >/dev/null 2>&1; then
    local left
    left="$({ docker ps -aq --filter "label=$LABEL"; docker volume ls -q --filter "label=$LABEL"; \
      docker network ls -q --filter "label=$LABEL"; } 2>/dev/null | wc -l | tr -d ' ')"
    if [ "$left" != 0 ]; then say "  FAIL cleanup: $left resource(s) left with label $LABEL"; FAILS=$((FAILS + 1))
    else say "  ok   cleanup: no containers, volumes or networks left"; PASSES=$((PASSES + 1)); fi
  fi
  say ""
  say "passed: $PASSES  failed: $FAILS$([ "$ABORTED" = 1 ] && echo '  (aborted)')"
  if [ "$FAILS" -gt 0 ] || [ "$ABORTED" = 1 ]; then exit 1; fi
  exit 0
}
trap finish EXIT
trap 'exit 130' INT TERM

# check <desc> <cmd...>: record pass/fail and go on
check() {
  local desc="$1"; shift
  if "$@" >/dev/null 2>&1; then pass "$desc"; else fail "$desc"; fi
}

# wait_until <seconds> <desc> <cmd...>: poll once a second
wait_until() {
  local t="$1" desc="$2" i; shift 2
  for ((i = 0; i < t; i++)); do
    if "$@" >/dev/null 2>&1; then pass "$desc"; return 0; fi
    sleep 1
  done
  fail "$desc (timeout ${t}s)"; return 1
}

# --- preflight ---------------------------------------------------------------
missing=""
for c in docker nomad-pack openssl jq; do command -v "$c" >/dev/null 2>&1 || missing="$missing $c"; done
if [ -n "$missing" ]; then echo "smoke.sh: missing required tools:$missing" >&2; FINISHED=1; exit 2; fi
if ! docker info >/dev/null 2>&1; then echo "smoke.sh: docker daemon not reachable" >&2; FINISHED=1; exit 2; fi
WORK="$(mktemp -d)"
chmod 755 "$WORK"
say "run $RUN, workdir $WORK"

# --- render ------------------------------------------------------------------
render() { # <variant> <nomad-pack vars...>
  local v="$1"; shift
  mkdir -p "$WORK/$v/render" "$WORK/$v/secrets"
  NOMAD_ADDR=http://127.0.0.1:1 nomad-pack render "$PACK_DIR" --to-dir "$WORK/$v/render" \
    --auto-approve "$@" >"$WORK/$v/render.log" 2>&1 || { tail -15 "$WORK/$v/render.log"; die "render $v failed"; }
  local job="$WORK/$v/render/openbao/openbao.nomad"
  [ -s "$job" ] || die "rendered job missing for $v"
  # config template: heredoc followed by destination = "local/config.hcl"
  awk '
    /<<-EOT/ { buf = ""; inb = 1; next }
    inb && /^[ \t]*EOT[ \t]*$/ { inb = 0; last = buf; next }
    inb { buf = buf $0 "\n"; next }
    /destination[ \t]*=[ \t]*"local\/config\.hcl"/ { printf "%s", last; found = 1 }
    END { exit found ? 0 : 1 }
  ' "$job" >"$WORK/$v/config.tpl" || die "config.hcl template not found in $v render"
  IMAGE="$(sed -n 's/^ *image *= *"\(.*\)"$/\1/p' "$job" | head -1)"
  ARGS="$(sed -n 's/^ *args *= *\(\[.*\]\)$/\1/p' "$job" | head -1)"
  [ -n "$IMAGE" ] || die "image not found in $v render"
  [ "$ARGS" = '["bao", "server", "-config=/local/config.hcl"]' ] || die "unexpected args: $ARGS"
  grep -q 'range nomadService.*if ne \.AllocID (env "NOMAD_ALLOC_ID")' "$WORK/$v/config.tpl" \
    || die "self-skip condition missing from $v template"
  pass "$v: rendered config template extracted ($IMAGE)"
}

exactly_three() { [ "$(nservers "$1" "$2" 2>/dev/null)" = 3 ]; }

# render_node <variant> <self_ip> <peer_ip...>: the config Nomad would write
render_node() {
  local v="$1" self="$2" body="" inrange=0 line p; shift 2
  local peers=("$@")
  while IFS= read -r line; do
    if [ "$inrange" = 1 ]; then
      if [[ "$line" == *'{{- end }}{{- end }}'* ]]; then
        inrange=0
        for p in "${peers[@]+"${peers[@]}"}"; do
          local b="${body//\{\{ .Address \}\}/$p}"; b="${b//\{\{ .Port \}\}/8200}"
          printf '%s' "$b"
        done
      else
        body+="$line"$'\n'
      fi
      continue
    fi
    if [[ "$line" == *'range nomadService'* ]]; then inrange=1; body=""; continue; fi
    line="${line//\{\{ env \"NOMAD_ADDR_api\" \}\}/$self:8200}"
    line="${line//\{\{ env \"NOMAD_ADDR_cluster\" \}\}/$self:8201}"
    printf '%s\n' "$line"
  done <"$WORK/$v/config.tpl"
  if [ "$inrange" = 1 ]; then
    echo "render_node: nomadService range has no closing end marker; the template changed" >&2
    return 1
  fi
}

write_node() { # <variant> <i> <peer indexes...>
  local v="$1" i="$2" peers=() k; shift 2
  for k in "$@"; do peers+=("${IPS[$k]}"); done
  render_node "$v" "${IPS[$i]}" "${peers[@]+"${peers[@]}"}" >"$WORK/$v/node$i.hcl"
  if grep -q '{{\|\[\[' "$WORK/$v/node$i.hcl"; then die "unsubstituted placeholders in $v node$i"; fi
  chmod 644 "$WORK/$v/node$i.hcl"
}

# --- PKI and keys --------------------------------------------------------------
make_pki() { # <variant>
  local d="$WORK/$1/secrets" sans="IP:127.0.0.1,DNS:localhost" i
  for i in 0 1 2; do sans="$sans,IP:${IPS[$i]},DNS:$RUN-$1-$i"; done
  printf 'basicConstraints=critical,CA:TRUE\nkeyUsage=critical,keyCertSign,cRLSign\n' >"$WORK/ca.ext"
  printf 'subjectAltName=%s\nextendedKeyUsage=serverAuth\nkeyUsage=digitalSignature,keyEncipherment\n' "$sans" >"$WORK/srv.ext"
  openssl req -x509 -newkey rsa:2048 -nodes -keyout "$WORK/ca.key" -out "$d/ca.crt" -days 2 \
    -subj "/CN=smoke-ca" -extensions v3 -config <(printf '[req]\ndistinguished_name=dn\n[dn]\n[v3]\nbasicConstraints=critical,CA:TRUE\nkeyUsage=critical,keyCertSign,cRLSign\n') >/dev/null 2>&1 \
    || die "CA generation failed"
  openssl req -newkey rsa:2048 -nodes -keyout "$d/tls.key" -out "$WORK/srv.csr" -subj "/CN=openbao-smoke" >/dev/null 2>&1 \
    || die "server key generation failed"
  openssl x509 -req -in "$WORK/srv.csr" -CA "$d/ca.crt" -CAkey "$WORK/ca.key" -CAcreateserial \
    -out "$d/tls.crt" -days 2 -extfile "$WORK/srv.ext" >/dev/null 2>&1 || die "server cert signing failed"
  # as the job's templates do: the entrypoint drops to uid 100, so files must be world readable
  chmod 644 "$d/ca.crt" "$d/tls.crt" "$d/tls.key"
  chmod 755 "$d"
}

# --- containers ------------------------------------------------------------------
cname() { echo "$RUN-$1-$2"; }

start_node() { # <variant> <i>
  local v="$1" i="$2"
  docker volume create --label "$LABEL" "$RUN-$v-data$i" >/dev/null
  docker run -d --name "$(cname "$v" "$i")" --label "$LABEL" --network "$NET" --ip "${IPS[$i]}" \
    --user root -e BAO_CACERT=/secrets/ca.crt \
    -v "$WORK/$v/secrets:/secrets:ro" -v "$WORK/$v/node$i.hcl:/local/config.hcl:ro" \
    -v "$RUN-$v-data$i:/openbao/file" \
    "$IMAGE" bao server -config=/local/config.hcl >/dev/null || die "could not start $v node $i"
}

drop_variant() { # <variant>: in-run cleanup of one variant's containers and volumes
  local i
  for i in 0 1 2; do
    docker rm -f "$(cname "$1" "$i")" >/dev/null 2>&1 || true
    docker volume rm "$RUN-$1-data$i" >/dev/null 2>&1 || true
  done
}

# bao <variant> <i> <args...>: run bao in a container; BAO_TOKEN from $TOKEN if set
bao() {
  local v="$1" i="$2"; shift 2
  docker exec -e "BAO_TOKEN=${TOKEN:-}" "$(cname "$v" "$i")" bao "$@"
}
st()      { bao "$1" "$2" status -format=json 2>/dev/null || true; }   # exit 2 when sealed
listening()   { st "$1" "$2" | jq -e '.sealed != null' >/dev/null; }
is_sealed()   { st "$1" "$2" | jq -e '.sealed == true' >/dev/null; }
unsealed()    { st "$1" "$2" | jq -e '.sealed == false' >/dev/null; }
initialized() { st "$1" "$2" | jq -e '.initialized == true' >/dev/null; }
uninit()      { st "$1" "$2" | jq -e '.initialized == false' >/dev/null; }
active()      { st "$1" "$2" | jq -e '.sealed == false and .is_self == true' >/dev/null; }
standby()     { st "$1" "$2" | jq -e '.sealed == false and .is_self != true and (.leader_address // "") != ""' >/dev/null; }
unseal()      { bao "$1" "$2" operator unseal "$UNSEAL_KEY" >/dev/null; }

peers_json() { bao "$1" "$2" operator raft list-peers -format=json; }
voters()  { peers_json "$1" "$2" | jq '[.data.config.servers[] | select(.voter == true)] | length'; }
nservers(){ peers_json "$1" "$2" | jq '.data.config.servers | length'; }
three_voters() { [ "$(voters "$1" "$2")" = 3 ]; }
has_peer()     { peers_json "$1" "$2" | jq -e --arg a "${IPS[$3]}:8201" '.data.config.servers[] | select(.address == $a)' >/dev/null; }
kv_ok()        { [ "$(bao "$1" "$2" kv get -field=value secret/smoke 2>/dev/null)" = "$RUN" ]; }
find_active()  { local i; for i in "$@"; do if active "$V" "$i"; then echo "$i"; return 0; fi; done; return 1; }

# --- run ---------------------------------------------------------------------------
say "== setup"
docker network create --subnet "$SUBNET" --label "$LABEL" "$NET" >/dev/null 2>&1 \
  || die "could not create network $SUBNET; set SMOKE_SUBNET to a free /24, e.g. SMOKE_SUBNET=10.99.5.0/24"

render shamir --var count=3
render static --var count=3 --var seal_type=static --var static_seal_key_id=smoke-1

# ---------------------------------------------------------------- Shamir run
V=shamir
say "== shamir: first-deploy race, init, unseal, join"
make_pki "$V"
# First render: node 0 sees no peers, node 1 sees node 0, node 2 sees no peers.
write_node "$V" 0
write_node "$V" 1 0
write_node "$V" 2
check "shamir: node 0 config has no retry_join" bash -c "! grep -q retry_join '$WORK/$V/node0.hcl'"
check "shamir: node 1 config lists only node 0" bash -c "[ \"\$(grep -c leader_api_addr '$WORK/$V/node1.hcl')\" = 1 ] && grep -q '${IPS[0]}:8200' '$WORK/$V/node1.hcl'"
for i in 0 1 2; do start_node "$V" "$i"; done
for i in 0 1 2; do wait_until 60 "shamir: node $i listening" listening "$V" "$i" || die "node $i did not start"; done

TOKEN=""
bao "$V" 0 operator init -key-shares=1 -key-threshold=1 -format=json >"$WORK/$V/init.json" 2>/dev/null || die "init failed"
chmod 600 "$WORK/$V/init.json"
UNSEAL_KEY="$(jq -r '.unseal_keys_b64[0]' "$WORK/$V/init.json")"
ROOT_TOKEN="$(jq -r '.root_token' "$WORK/$V/init.json")"
[ -n "$UNSEAL_KEY" ] && [ "$UNSEAL_KEY" != null ] || die "no unseal key in init output"
pass "shamir: init on node 0 (1 share, 1 threshold)"
unseal "$V" 0 || die "unseal node 0 failed"
wait_until 60 "shamir: node 0 active" active "$V" 0 || die "node 0 never became active"
TOKEN="$ROOT_TOKEN"

# node 1 joins by itself through its retry_join once node 0 is up
wait_until 60 "shamir: node 1 joined via retry_join (initialized)" initialized "$V" 1 || die "node 1 did not join"
unseal "$V" 1 || fail "shamir: unseal node 1"
# node 2 rendered with no peers: it must not have joined
sleep 3
check "shamir: race: node 2 (no retry_join) stays uninitialised" uninit "$V" 2
if has_peer "$V" 0 2 2>/dev/null; then fail "shamir: race: node 2 unexpectedly in peer list"; else pass "shamir: race: node 2 absent from list-peers"; fi
say "  note: recovery as the README describes: bao operator raft join on the uninitialised node, then unseal"
if docker exec "$(cname "$V" 2)" sh -c "bao operator raft join -leader-ca-cert=\"\$(cat /secrets/ca.crt)\" https://${IPS[0]}:8200" >/dev/null 2>&1; then
  pass "shamir: node 2 raft join"
else
  fail "shamir: node 2 raft join"
fi
unseal "$V" 2 || fail "shamir: unseal node 2"
for i in 1 2; do wait_until 60 "shamir: node $i unsealed" unsealed "$V" "$i" || true; done
wait_until 90 "shamir: 3 voters in list-peers" three_voters "$V" 0 || true
for i in 0 1 2; do check "shamir: node $i address in list-peers" has_peer "$V" 0 "$i"; done

say "== shamir: KV and failover"
check "shamir: enable kv-v2" bao "$V" 0 secrets enable -path=secret kv-v2
kv_put() { bao "$1" "$2" kv put secret/smoke "value=$RUN"; }   # the new mount can take a moment to be ready
wait_until 30 "shamir: kv put" kv_put "$V" 0 || true
check "shamir: kv get on active" kv_ok "$V" 0
wait_until 30 "shamir: node 1 standby" standby "$V" 1 || true
wait_until 30 "shamir: kv get via standby (forwarding)" kv_ok "$V" 1 || true
if autopilot="$(bao "$V" 0 operator raft autopilot state -format=json 2>/dev/null)"; then
  check "shamir: autopilot healthy" jq -e '.Healthy == true' <<<"$autopilot"
fi
OLD="$(find_active 0 1 2)" || die "no active node found"
say "  active node: $OLD; stopping it"
docker stop "$(cname "$V" "$OLD")" >/dev/null
REST=(); for i in 0 1 2; do [ "$i" != "$OLD" ] && REST+=("$i"); done
new_active() { find_active "${REST[@]}" >/dev/null; }
wait_until 60 "shamir: new active elected among remaining two" new_active || die "no failover"
NEW="$(find_active "${REST[@]}")"
check "shamir: secret readable on new active (node $NEW)" kv_ok "$V" "$NEW"

say "== shamir: old node returns"
docker start "$(cname "$V" "$OLD")" >/dev/null
wait_until 60 "shamir: old node listening" listening "$V" "$OLD" || true
unseal "$V" "$OLD" || fail "shamir: unseal old node"
wait_until 60 "shamir: old node standby" standby "$V" "$OLD" || true
wait_until 60 "shamir: still 3 voters after rejoin" three_voters "$V" "$NEW" || true
check "shamir: exactly 3 servers (node id persisted on the volume)" exactly_three "$V" "$NEW"
check "shamir: old node address in list-peers" has_peer "$V" "$NEW" "$OLD"
say "== shamir: a follower is replaced on the same cluster port, then quorum depends on it"
FOL=""; for i in 0 1 2; do if [ "$i" != "$NEW" ] && standby "$V" "$i"; then FOL="$i"; break; fi; done
[ -n "$FOL" ] || die "no standby node to replace"
OTHER=""; for i in 0 1 2; do if [ "$i" != "$FOL" ] && [ "$i" != "$NEW" ]; then OTHER="$i"; fi; done
docker rm -f "$(cname "$V" "$FOL")" >/dev/null
start_node "$V" "$FOL"
wait_until 60 "shamir: replaced follower listening" listening "$V" "$FOL" || true
unseal "$V" "$FOL" || fail "shamir: unseal replaced follower"
wait_until 60 "shamir: replaced follower standby" standby "$V" "$FOL" || true
check "shamir: follower listens on cluster port 8201" bash -c "docker exec '$(cname "$V" "$FOL")' netstat -ltn | grep -q ':8201 '"
say "  stopping node $OTHER so that quorum needs the replaced follower (node $FOL) and node $NEW"
docker stop "$(cname "$V" "$OTHER")" >/dev/null
sleep 5
kv_put3() { bao "$V" "$NEW" kv put secret/smoke3 "value=$RUN"; }
wait_until 30 "shamir: kv put with quorum of the replaced follower and one node" kv_put3 || true
docker start "$(cname "$V" "$OTHER")" >/dev/null
wait_until 60 "shamir: stopped node listening" listening "$V" "$OTHER" || true
unseal "$V" "$OTHER" || fail "shamir: unseal stopped node"
wait_until 60 "shamir: 3 voters again" three_voters "$V" "$NEW" || true
settled() { bao "$V" "$NEW" operator raft autopilot state -format=json 2>/dev/null | jq -e '.Healthy == true' >/dev/null; }
wait_until 60 "shamir: autopilot healthy" settled || true
kv_via_fol() { kv_ok "$V" "$FOL"; }
check "shamir: secret readable via the replaced follower" kv_via_fol
drop_variant "$V"

# ---------------------------------------------------------------- static run
V=static
say "== static seal: auto-unseal"
make_pki "$V"
openssl rand -base64 32 | tr -d '\n' >"$WORK/$V/secrets/static-seal-current.key"
chmod 644 "$WORK/$V/secrets/static-seal-current.key"
check "static: key file is 44 bytes, no trailing newline" bash -c "[ \"\$(wc -c <'$WORK/$V/secrets/static-seal-current.key' | tr -d ' ')\" = 44 ] && [ \"\$(tail -c1 '$WORK/$V/secrets/static-seal-current.key' | od -An -c | tr -d ' ')\" != '\\n' ]"
write_node "$V" 0 1 2
write_node "$V" 1 0 2
write_node "$V" 2 0 1
for i in 0 1 2; do check "static: node $i config lists exactly 2 peers" bash -c "[ \"\$(grep -c leader_api_addr '$WORK/$V/node$i.hcl')\" = 2 ] && ! grep -q 'leader_api_addr.*${IPS[$i]}:' '$WORK/$V/node$i.hcl'"; done
check "static: seal stanza in node config" grep -q 'seal "static"' "$WORK/$V/node0.hcl"
for i in 0 1 2; do start_node "$V" "$i"; done
for i in 0 1 2; do wait_until 60 "static: node $i listening" listening "$V" "$i" || die "node $i did not start"; done
TOKEN=""
bao "$V" 0 operator init -recovery-shares=1 -recovery-threshold=1 -format=json >"$WORK/$V/init.json" 2>/dev/null || die "static init failed"
chmod 600 "$WORK/$V/init.json"
check "static: init returns a recovery key and no unseal keys" jq -e '(.recovery_keys_b64 | length) == 1 and ((.unseal_keys_b64 // []) | length) == 0' "$WORK/$V/init.json"
TOKEN="$(jq -r '.root_token' "$WORK/$V/init.json")"
wait_until 60 "static: node 0 auto-unsealed and active" active "$V" 0 || die "node 0 not active"
for i in 1 2; do wait_until 60 "static: node $i joined and auto-unsealed" unsealed "$V" "$i" || true; done
wait_until 90 "static: 3 voters in list-peers" three_voters "$V" 0 || true
check "static: enable kv-v2" bao "$V" 0 secrets enable -path=secret kv-v2
wait_until 30 "static: kv put" kv_put "$V" 0 || true
check "static: kv get" kv_ok "$V" 0

say "== static seal: restart all three, no unseal call"
docker restart "$(cname "$V" 0)" "$(cname "$V" 1)" "$(cname "$V" 2)" >/dev/null || fail "static: docker restart"
for i in 0 1 2; do wait_until 90 "static: node $i auto-unsealed after restart" unsealed "$V" "$i" || true; done
find_active_any() { find_active 0 1 2 >/dev/null; }
wait_until 60 "static: active node elected after restart" find_active_any || true
AN="$(find_active 0 1 2 || echo 0)"
check "static: secret readable after restart" kv_ok "$V" "$AN"
check "static: still 3 voters after restart" three_voters "$V" "$AN"
drop_variant "$V"
