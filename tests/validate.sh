#!/usr/bin/env bash
# Render each pack variant, validate it with `nomad job validate` and
# `wander job validate`, and assert on the rendered text. Exits non-zero if any
# check fails.
#
# Add a variant:   variant <name> [--var k=v ...]      (render + validate)
# Add a negative:  negative <name> <msg-regex> [--var k=v ...]  (must fail to render)
# Then assert with: has <name> <regex>, lacks <name> <regex>,
#                   has_in_group / lacks_in_group <name> <group> <regex>
set -u

PACK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT
export NOMAD_ADDR=http://127.0.0.1:1
export PATH="$PATH:$HOME/go/bin"  # wander is typically installed here

FAILS=0
PASSES=0

pass() { PASSES=$((PASSES + 1)); echo "  ok   $1"; }
fail() { FAILS=$((FAILS + 1)); echo "  FAIL $1"; }

# rendered file for a variant (nomad-pack names the dir after pack.name)
file_of() { echo "$OUT/$1/openbao/openbao.nomad"; }

# variant <name> [nomad-pack args...]: render then validate.
variant() {
  local name="$1"; shift
  echo "== variant: $name"
  mkdir -p "$OUT/$name"
  if ! nomad-pack render "$PACK_DIR" --to-dir "$OUT/$name" --auto-approve "$@" >"$OUT/$name/render.log" 2>&1; then
    fail "$name: render"; sed 's/^/       /' "$OUT/$name/render.log" | tail -15; return 1
  fi
  if [ ! -s "$(file_of "$name")" ]; then
    fail "$name: rendered file missing"; ls -R "$OUT/$name" | sed 's/^/       /'; return 1
  fi
  pass "$name: render"
  # No ${ or %{ may survive into a rendered job: Nomad would interpolate it.
  if grep -Eq '\$\{|%\{' "$(file_of "$name")"; then fail "$name: interpolation sequence in rendered job"; else pass "$name: no \${ or %{ in rendered job"; fi
  # nomad-pack formats its output, so this only catches what the formatter cannot normalise.
  if nomad fmt -check "$(file_of "$name")" >"$OUT/$name/fmt.log" 2>&1; then
    pass "$name: nomad fmt -check"
  else
    fail "$name: nomad fmt -check"; sed 's/^/       /' "$OUT/$name/fmt.log" | tail -15
  fi
  # Both Nomad and Wander (MPL fork) must accept every rendered job.
  local bin
  for bin in nomad wander; do
    # SKIP_WANDER=1 is an explicit local opt-out while wander is unavailable
    if [ "$bin" = wander ] && [ "${SKIP_WANDER:-}" = 1 ]; then continue; fi
    if "$bin" job validate "$(file_of "$name")" >"$OUT/$name/validate-$bin.log" 2>&1; then
      pass "$name: $bin job validate"
    else
      fail "$name: $bin job validate"; sed 's/^/       /' "$OUT/$name/validate-$bin.log" | tail -15
    fi
  done
  # applies to every variant
  lacks "$name" '<no value>'
  lacks "$name" ':latest'
  lacks "$name" '<nil>'
}

# negative <name> <msg-regex> [args...]: rendering must fail and mention msg-regex.
negative() {
  local name="$1" msg="$2"; shift 2
  echo "== negative: $name"
  mkdir -p "$OUT/$name"
  if nomad-pack render "$PACK_DIR" --to-dir "$OUT/$name" --auto-approve "$@" >"$OUT/$name/render.log" 2>&1; then
    fail "$name: rendered but should have failed"
  elif grep -Eq -- "$msg" "$OUT/$name/render.log"; then
    pass "$name: failed to render with expected message"
  else
    fail "$name: failed, but message did not match /$msg/"; tail -5 "$OUT/$name/render.log" | sed 's/^/       /'
  fi
}

has()   { if grep -Eq -- "$2" "$(file_of "$1")" 2>/dev/null; then pass "$1: has /$2/"; else fail "$1: expected /$2/"; fi; }
lacks() { if grep -Eq -- "$2" "$(file_of "$1")" 2>/dev/null; then fail "$1: unexpected /$2/"; else pass "$1: lacks /$2/"; fi; }

# count_is <name> <regex> <n>: the regex must match exactly n lines.
count_is() {
  local c
  c=$(grep -cE -- "$2" "$(file_of "$1")" 2>/dev/null)
  if [ "${c:-0}" -eq "$3" ]; then pass "$1: /$2/ x$3"; else fail "$1: expected /$2/ x$3, got ${c:-0}"; fi
}

# group_body <name> <group>: text of one top-level group block (2-space indented).
group_body() {
  awk -v g="  group \"$2\" {" '
    $0 == g { on = 1 }
    on { print }
    on && $0 == "  }" { exit }
  ' "$(file_of "$1")"
}
has_in_group()   { if group_body "$1" "$2" | grep -Eq -- "$3"; then pass "$1/$2: has /$3/"; else fail "$1/$2: expected /$3/"; fi; }
lacks_in_group() { if group_body "$1" "$2" | grep -Eq -- "$3"; then fail "$1/$2: unexpected /$3/"; else pass "$1/$2: lacks /$3/"; fi; }

# service_body <name> <service>: text of the service block whose name is exactly <service>.
# Anchored so "openbao" does not match "openbao-active" or the check name "openbao-api".
service_body() {
  awk -v want="name = \"$2\"" '
    /^ *service \{$/ { buf = $0 "\n"; ind = index($0, "s"); inb = 1; hit = 0; next }
    inb { buf = buf $0 "\n"
      l = $0; gsub(/ +/, " ", l); gsub(/^ | $/, "", l)
      if (l ~ /^name = "[^"]*"$/ && l == want) hit = 1
      if ($0 ~ /^ *\}$/ && index($0, "}") == ind) { if (hit) printf "%s", buf; inb = 0 } }
  ' "$(file_of "$1")"
}
has_in_service()   { if service_body "$1" "$2" | grep -Eq -- "$3"; then pass "$1/$2: has /$3/"; else fail "$1/$2: expected /$3/"; fi; }
lacks_in_service() { if service_body "$1" "$2" | grep -Eq -- "$3"; then fail "$1/$2: unexpected /$3/"; else pass "$1/$2: lacks /$3/"; fi; }

# env_bodies <name>: text of every env block in the rendered job.
env_bodies() {
  awk '/^ *env \{/ { on = 1 } on { print } on && /^ *\}$/ { on = 0 }' "$(file_of "$1")"
}
# no_secret_in_env <name>: no env entry may read the Nomad Variable.
no_secret_in_env() {
  if env_bodies "$1" | grep -q nomadVar; then fail "$1: nomadVar in env"; else pass "$1: no nomadVar in env"; fi
}

# join_in_raft <name>: every retry_join sits inside the storage "raft" block.
# Template actions ({{ }}) are stripped before braces are counted.
join_in_raft() {
  if awk '
    { line = $0; gsub(/\{\{[^}]*\}\}/, "", line) }
    /^ *storage "raft" \{/ { depth = 0; inraft = 1 }
    /^ *retry_join \{/ { if (inraft) inside++; else outside++ }
    inraft { depth += gsub(/\{/, "{", line) - gsub(/\}/, "}", line); if (depth <= 0) inraft = 0 }
    END { exit !(inside > 0 && outside == 0) }
  ' "$(file_of "$1")"; then pass "$1: retry_join inside raft block"; else fail "$1: retry_join outside raft block"; fi
}

# ---------------------------------------------------------------------------
# defaults: one group, one task, pinned image, server mode (never -dev)
# ---------------------------------------------------------------------------
variant defaults
has defaults 'job "openbao"'
has defaults 'group "openbao"'
has defaults 'task "openbao"'
has defaults 'driver += "docker"'
has defaults 'image += "openbao/openbao:2\.7\.3"'
has defaults 'args += \["bao", "server", "-config=/local/config\.hcl"\]'
lacks defaults '-dev'
lacks defaults 'entrypoint'
has defaults 'datacenters += \["\*"\]'
has defaults 'user += "root"'
has defaults 'volume "openbao-data"'
has defaults '^ *type += "host"'
count_is defaults '^ *type += "host"' 1
lacks defaults '^ *per_alloc'
lacks defaults '^ *attachment_mode'
lacks defaults '^ *access_mode'
has defaults 'source += "openbao-data"'
has defaults 'read_only += false'
has defaults 'destination += "/openbao/file"'
has defaults 'storage "raft"'
has defaults 'path += "/openbao/file/raft"'
lacks defaults '^ *node_id'
has defaults 'api_addr += "https://\{\{ env "NOMAD_ADDR_api" \}\}"'
has defaults 'cluster_addr += "https://\{\{ env "NOMAD_ADDR_cluster" \}\}"'
has defaults 'port "cluster"'
has defaults 'to += 8201'
has defaults 'static += 8201'
has defaults 'cluster_address += "0\.0\.0\.0:8201"'
has defaults 'tls_cert_file += "/secrets/tls\.crt"'
has defaults 'tls_key_file += "/secrets/tls\.key"'
has defaults 'nomadVar "nomad/jobs/openbao"'
has defaults '\.tls_cert'
has defaults '\.tls_key'
has defaults '\.tls_ca'
has defaults 'destination += "secrets/tls\.crt"'
has defaults 'destination += "secrets/tls\.key"'
has defaults 'destination += "secrets/ca\.crt"'
count_is defaults 'error_on_missing_key = true' 3
has defaults 'change_signal += "SIGHUP"'
has defaults 'count += 1$'
has defaults 'BAO_CACERT += "/secrets/ca\.crt"'
lacks defaults 'seal "'
lacks defaults 'static_seal'
lacks defaults 'transit_|seal "transit"'
lacks defaults 'secrets/static-seal'
lacks defaults 'disable_mlock'
lacks defaults 'tls_disable'
lacks defaults 'tls_client_ca_file'
lacks defaults 'env += true'
no_secret_in_env defaults

# health checks: services are group-level, registered on every alloc
has defaults 'name += "openbao"$'
count_is defaults 'name += "openbao-active"$' 2
count_is defaults 'provider += "nomad"' 2
count_is defaults 'port += "api"' 2
has defaults 'type += "tcp"'
has defaults 'protocol += "https"$'
has defaults 'path += "/v1/sys/health"$'
count_is defaults 'on_update += "ignore"' 1
lacks defaults 'check_restart'
lacks defaults 'tls_skip_verify'
lacks defaults 'perfstandby'
lacks defaults 'standbycode'
has defaults 'health_check += "checks"'
lacks defaults '^ *health_check += "manual"'
has defaults 'operator += "distinct_hosts"'
has_in_group defaults openbao 'operator += "distinct_hosts"'
has_in_group defaults openbao 'operator += "distinct_hosts"$'
distinct_pair() { group_body "$1" openbao | grep -E -A1 'operator += "distinct_hosts"' | grep -Eq 'value += "true"$'; }
if distinct_pair defaults; then pass "defaults: distinct_hosts value is true"; else fail "defaults: distinct_hosts value is not true"; fi
has defaults 'max_parallel += 1'
has defaults 'auto_revert += false'
count_is defaults 'change_mode += "noop"' 1
lacks defaults '^ *retry_join \{'
lacks defaults 'range nomadService'
lacks defaults 'leader_api_addr'
lacks defaults 'sealedcode'
lacks defaults 'traefik\.'
lacks defaults 'shutdown_delay'
lacks defaults '^ *tags'
if awk '/service \{/ && !t { s++ } /task "openbao"/ { t = 1 } END { exit !(s == 2 && t) }' "$(file_of defaults)"; then pass "defaults: both services precede the task"; else fail "defaults: services must sit at group level before the task"; fi

# ---------------------------------------------------------------------------
# variants: job name, Variable path, volume, TLS off, cluster sizes
# ---------------------------------------------------------------------------
variant job_renamed --var job_name=vault-prod
has job_renamed 'job "vault-prod"'
has job_renamed 'nomadVar "nomad/jobs/vault-prod"'
has job_renamed 'name += "vault-prod"$'
has job_renamed 'name += "vault-prod-active"$'

variant var_path --var nomad_var_path=secret/openbao
has var_path 'nomadVar "secret/openbao"'

variant volume_custom --var volume_source=bao-raft
has volume_custom 'source += "bao-raft"'

# csi storage: per_alloc volumes <source>[N]
for v in csi csi_count3; do
  case $v in
    csi) vargs="--var volume_type=csi"; src=openbao-data ;;
    *)   vargs="--var volume_type=csi --var count=3 --var volume_source=bao-raft"; src=bao-raft ;;
  esac
  variant $v $vargs
  has $v '^ *type += "csi"'
  has $v '^ *per_alloc += true'
  has $v '^ *attachment_mode += "file-system"'
  has $v '^ *access_mode += "single-node-writer"'
  has $v "^ *source += \"$src\""
  has $v 'destination += "/openbao/file"'
  lacks $v '^ *type += "host"'
  lacks $v '^ *node_id'
done
has csi_count3 '^ *retry_join \{'
has csi_count3 'distinct_hosts'

# tls_disable is a test-only mode, allowed with count = 1
variant tls_off --var tls_disable=true
has tls_off 'tls_disable += true'
has tls_off 'api_addr += "http://'
has tls_off 'cluster_addr += "https://'
lacks tls_off 'nomadVar'
lacks tls_off 'tls_cert_file'
lacks tls_off 'error_on_missing_key'
lacks tls_off 'BAO_CACERT'
lacks tls_off 'secrets/'
has tls_off 'path += "/v1/sys/health\?standbyok=true&sealedcode=200&uninitcode=200"'
count_is tls_off 'protocol += "http"$' 2
lacks tls_off 'protocol += "https"'
lacks tls_off 'type += "tcp"'
lacks tls_off 'check_restart'
has tls_off 'operator += "distinct_hosts"'
has tls_off 'max_parallel += 1'
has tls_off 'auto_revert += false'
has tls_off 'health_check += "checks"'
count_is tls_off 'change_mode += "noop"' 1
lacks tls_off '^ *retry_join \{'
lacks tls_off 'range nomadService'
lacks tls_off 'leader_api_addr'

# count 3 and 5: retry_join from nomadService, distinct hosts, manual health gate
for n in 3 5; do
  variant count$n --var count=$n
  has count$n "count += $n\$"
  count_is count$n 'name += "openbao-active"$' 2
  lacks count$n '^ *node_id'
  has count$n '^ *retry_join \{'
  has count$n 'nomadService "openbao"'
  lacks count$n 'nomadService "openbao-active"'
  has count$n 'leader_api_addr += "https://\{\{ \.Address \}\}:\{\{ \.Port \}\}"'
  has count$n 'leader_ca_cert_file += "/secrets/ca\.crt"'
  has count$n 'if ne \.AllocID \(env "NOMAD_ALLOC_ID"\)'
  # The newline before retry_join must survive: a trim here would join it to the comment line.
  has count$n 'if ne \.AllocID \(env "NOMAD_ALLOC_ID"\) \}\}$'
  has count$n '^\{\{- end \}\}\{\{- end \}\}$'
  # tests/smoke.sh copies this self-skip when it derives node configs
  has count$n 'range nomadService "openbao" \}\}\{\{- if ne'
  lacks count$n '^ *leader_tls_servername +='
  has count$n 'operator += "distinct_hosts"'
  has count$n 'static += 8201'
  has count$n '^ *health_check += "manual"'
  has count$n 'progress_deadline += "1h"'
  has count$n 'max_parallel += 1'
  has count$n 'auto_revert += false'
  count_is count$n 'change_mode += "noop"' 1
  count_is count$n 'change_signal += "SIGHUP"' 3
  # retry_join must sit inside storage "raft", before the end of the template
  join_in_raft count$n
  lacks count$n 'static_seal'
  no_secret_in_env count$n
done

variant job_renamed3 --var job_name=vault-prod --var count=3
has job_renamed3 'nomadService "vault-prod"'
lacks job_renamed3 'nomadService "openbao'

variant servername --var count=3 --var tls_servername=bao.example.internal
has servername 'leader_tls_servername += "bao\.example\.internal"'

# seal_type: shamir renders no seal block; static reads the key from the Nomad Variable
variant shamir_explicit --var seal_type=shamir
lacks shamir_explicit 'seal "'
lacks shamir_explicit 'static_seal'
lacks shamir_explicit 'secrets/static-seal'
count_is shamir_explicit 'error_on_missing_key = true' 3

# seal_top_level <name>: the seal block is top level, not inside storage "raft".
seal_top_level() {
  if awk '
    /^ *storage "raft" \{/ { depth = 0; inraft = 1 }
    /^ *seal "/ { if (inraft) inside++; else outside++ }
    inraft { line = $0; gsub(/\{\{[^}]*\}\}/, "", line); depth += gsub(/\{/, "{", line) - gsub(/\}/, "}", line); if (depth <= 0) inraft = 0 }
    END { exit !(outside == 1 && inside == 0) }
  ' "$(file_of "$1")"; then pass "$1: seal block outside storage raft"; else fail "$1: seal block inside storage raft"; fi
}

variant static --var seal_type=static --var static_seal_key_id=k1
has static '^ *seal "static" \{'
count_is static '^ *seal "' 1
has static 'current_key_id += "k1"'
has static 'current_key += "file:///secrets/static-seal-current\.key"'
has static 'nomadVar "nomad/jobs/openbao"'
has static '\.static_seal_key\.Value'
has static 'destination += "secrets/static-seal-current\.key"'
has static 'trimSpace'
has static 'end -\}\}$'
count_is static 'error_on_missing_key = true' 4
count_is static 'change_mode += "noop"' 2
count_is static 'change_signal += "SIGHUP"' 3
lacks static 'previous_key'
lacks static 'static_seal_previous_key'
lacks static 'BAO_STATIC_SEAL'
lacks static 'local/.*seal'
has static 'health_check += "checks"'
seal_top_level static
no_secret_in_env static

variant static_prev --var seal_type=static --var static_seal_key_id=k1 --var static_seal_previous_key_id=k0
has static_prev 'current_key_id += "k1"'
has static_prev 'previous_key_id += "k0"'
has static_prev 'previous_key += "file:///secrets/static-seal-previous\.key"'
has static_prev '\.static_seal_previous_key\.Value'
has static_prev 'destination += "secrets/static-seal-previous\.key"'
count_is static_prev 'error_on_missing_key = true' 5
count_is static_prev 'change_mode += "noop"' 3
seal_top_level static_prev
no_secret_in_env static_prev

variant static_count3 --var seal_type=static --var static_seal_key_id=k1 --var count=3
has static_count3 '^ *health_check += "manual"'
has static_count3 '^ *seal "static" \{'
has static_count3 '^ *retry_join \{'
join_in_raft static_count3
seal_top_level static_count3
no_secret_in_env static_count3

# seal templates must not sit inside the TLS conditional
variant static_tls_off --var seal_type=static --var static_seal_key_id=k1 --var tls_disable=true
has static_tls_off '^ *seal "static" \{'
count_is static_tls_off 'error_on_missing_key = true' 1
has static_tls_off 'secrets/static-seal-current'
lacks static_tls_off 'tls_cert_file'

# transit seal: token (and optional CA) from the Nomad Variable into secrets/
variant transit --var seal_type=transit --var transit_address=https://transit.example:8200 --var transit_key_name=autounseal
has transit '^ *seal "transit" \{'
count_is transit '^ *seal "' 1
has transit 'address += "https://transit\.example:8200"'
has transit 'key_name += "autounseal"'
has transit 'mount_path += "transit/"'
has transit 'token += "file:///secrets/transit-seal\.token"'
has transit '\.transit_seal_token\.Value'
has transit 'destination += "secrets/transit-seal\.token"'
has transit 'end -\}\}$'
count_is transit 'error_on_missing_key = true' 4
count_is transit 'change_mode += "noop"' 2
count_is transit 'change_signal += "SIGHUP"' 3
lacks transit 'tls_ca_cert'
lacks transit '^ *namespace'
lacks transit 'tls_server_name'
lacks transit 'transit_seal_ca'
lacks transit 'static_seal'
lacks transit 'TRANSIT_WRAPPER|VAULT_TRANSIT|BAO_TOKEN'
has transit 'health_check += "checks"'
seal_top_level transit
no_secret_in_env transit

variant transit_ca_ns --var seal_type=transit --var transit_address=https://transit.example:8200 --var transit_key_name=autounseal --var transit_tls_ca=true --var transit_namespace=team/a --var transit_tls_server_name=transit.example
has transit_ca_ns 'tls_ca_cert += "/secrets/transit-seal-ca\.crt"'
has transit_ca_ns '\.transit_seal_ca\.Value'
has transit_ca_ns 'destination += "secrets/transit-seal-ca\.crt"'
has transit_ca_ns 'namespace += "team/a"'
has transit_ca_ns 'tls_server_name += "transit\.example"'
count_is transit_ca_ns 'error_on_missing_key = true' 5
count_is transit_ca_ns 'change_mode += "noop"' 3
seal_top_level transit_ca_ns
no_secret_in_env transit_ca_ns

variant transit_mount --var seal_type=transit --var transit_address=https://transit.example:8200 --var transit_key_name=autounseal --var transit_mount_path=kms/unseal
has transit_mount 'mount_path += "kms/unseal"'

variant transit_count3 --var seal_type=transit --var transit_address=https://transit.example:8200 --var transit_key_name=autounseal --var count=3
has transit_count3 '^ *health_check += "manual"'
has transit_count3 '^ *retry_join \{'
join_in_raft transit_count3
seal_top_level transit_count3
no_secret_in_env transit_count3

variant transit_tls_off --var seal_type=transit --var transit_address=http://127.0.0.1:8200 --var transit_key_name=autounseal --var tls_disable=true
has transit_tls_off '^ *seal "transit" \{'
count_is transit_tls_off 'error_on_missing_key = true' 1
has transit_tls_off 'secrets/transit-seal\.token'
lacks transit_tls_off 'tls_cert_file'
seal_top_level transit_tls_off
no_secret_in_env transit_tls_off

# traefik: TCP router with TLS passthrough, tags on the <job> service only
variant traefik --var traefik_host=bao.example.com
has_in_service traefik openbao '^ *"traefik\.enable=true",$'
has_in_service traefik openbao '^ *"traefik\.tcp\.routers\.openbao\.rule=HostSNI\(`bao\.example\.com`\)",$'
has_in_service traefik openbao '^ *"traefik\.tcp\.routers\.openbao\.entrypoints=https",$'
has_in_service traefik openbao '^ *"traefik\.tcp\.routers\.openbao\.tls\.passthrough=true",$'
lacks_in_service traefik openbao-active 'traefik\.'
lacks_in_service traefik openbao-active '^ *tags'
count_is traefik 'traefik\.enable=true' 1
lacks traefik 'traefik\.http\.'
lacks traefik 'loadbalancer'
has traefik '^ *shutdown_delay += "20s"$'
count_is traefik '^ *shutdown_delay' 1

variant traefik_entrypoint --var traefik_host=bao.example.com --var traefik_entrypoint=websecure
has traefik_entrypoint 'routers\.openbao\.entrypoints=websecure"'

variant traefik_renamed --var job_name=vault-prod --var traefik_host=bao.example.com
has traefik_renamed 'traefik\.tcp\.routers\.vault-prod\.rule=HostSNI'
has traefik_renamed 'routers\.vault-prod\.tls\.passthrough=true'
lacks traefik_renamed 'routers\.openbao\.'
has_in_service traefik_renamed vault-prod 'traefik\.enable=true'
lacks_in_service traefik_renamed vault-prod-active 'traefik\.'

variant traefik_count3 --var count=3 --var traefik_host=bao.example.com
has_in_service traefik_count3 openbao 'traefik\.enable=true'
lacks_in_service traefik_count3 openbao-active 'traefik\.'
has traefik_count3 'range nomadService "openbao" \}\}'

negative traefik_tls_off 'traefik_host needs TLS' --var traefik_host=bao.example.com --var tls_disable=true
negative traefik_bad_host_backtick 'traefik_host must be a hostname' --var 'traefik_host=a`b'
negative traefik_bad_host_quote 'traefik_host must be a hostname' --var 'traefik_host=a"b'
negative traefik_bad_host_port 'traefik_host must be a hostname' --var traefik_host=a.example:443
negative traefik_bad_host_wildcard 'traefik_host must be a hostname' --var 'traefik_host=*.example.com'
negative traefik_bad_host_interp 'traefik_host must be a hostname' --var 'traefik_host=${a}'
negative traefik_bad_entrypoint 'traefik_entrypoint must match' --var traefik_host=bao.example.com --var 'traefik_entrypoint=a b'
negative traefik_entrypoint_without_host 'traefik_entrypoint applies only with traefik_host' --var traefik_entrypoint=websecure
negative traefik_bad_jobname 'job name must match' --var traefik_host=bao.example.com --var job_name=a.b

negative transit_no_addr 'transit_address' --var seal_type=transit --var transit_key_name=k
negative transit_no_key 'transit_key_name' --var seal_type=transit --var transit_address=https://t.example:8200
negative transit_http_with_tls 'https://' --var seal_type=transit --var transit_address=http://t.example:8200 --var transit_key_name=k
negative transit_bad_addr 'transit_address' --var seal_type=transit --var 'transit_address=https://x"y' --var transit_key_name=k
negative transit_bad_addr_interp 'transit_address' --var seal_type=transit --var 'transit_address=https://${a}' --var transit_key_name=k
negative transit_bad_key 'transit_key_name' --var seal_type=transit --var transit_address=https://t.example:8200 --var 'transit_key_name=a b'
negative transit_bad_mount 'transit_mount_path' --var seal_type=transit --var transit_address=https://t.example:8200 --var transit_key_name=k --var 'transit_mount_path=a"b'
negative transit_bad_ns 'transit_namespace' --var seal_type=transit --var transit_address=https://t.example:8200 --var transit_key_name=k --var 'transit_namespace=a"b'
negative transit_bad_sni 'transit_tls_server_name' --var seal_type=transit --var transit_address=https://t.example:8200 --var transit_key_name=k --var 'transit_tls_server_name=a b'
negative addr_without_transit 'seal_type' --var transit_address=https://t.example:8200
negative key_without_transit 'seal_type' --var transit_key_name=k
negative ca_without_transit 'seal_type' --var transit_tls_ca=true
negative mount_without_transit 'seal_type' --var transit_mount_path=x/
negative ns_without_transit 'seal_type' --var transit_namespace=a
negative sni_without_transit 'seal_type' --var transit_tls_server_name=a.example
negative static_id_with_transit 'static_seal_key_id' --var seal_type=transit --var transit_address=https://t.example:8200 --var transit_key_name=k --var static_seal_key_id=k1

negative seal_type_bad 'seal_type must be shamir, static or transit' --var seal_type=awskms
negative seal_type_empty 'seal_type must be shamir, static or transit' --var seal_type=
negative static_no_id 'static_seal_key_id' --var seal_type=static
negative key_id_without_static 'seal_type' --var static_seal_key_id=k1
negative prev_id_without_static 'seal_type' --var static_seal_previous_key_id=k0
negative static_prev_no_current 'static_seal_key_id' --var seal_type=static --var static_seal_previous_key_id=k0
negative static_same_ids 'differ' --var seal_type=static --var static_seal_key_id=k1 --var static_seal_previous_key_id=k1
negative static_bad_id 'static_seal_key_id.*must match' --var seal_type=static --var 'static_seal_key_id=a"b'
negative static_bad_prev_id 'static_seal_previous_key_id.*must match' --var seal_type=static --var static_seal_key_id=k1 --var 'static_seal_previous_key_id=a b'

negative count_2 'count must be 1, 3 or 5' --var count=2
negative count_4 'count must be 1, 3 or 5' --var count=4
negative count_0 'count must be 1, 3 or 5' --var count=0
negative volume_type_bad 'volume_type must be host or csi' --var volume_type=nfs
negative volume_type_empty 'volume_type must be host or csi' --var volume_type=
negative tls_off_count3 'tls_disable.*count = 1' --var tls_disable=true --var count=3
negative tls_off_count5 'tls_disable.*count = 1' --var tls_disable=true --var count=5

# input gates: every value that lands in HCL or a template
negative jobname_underscore 'job name must match' --var job_name=my_bao
negative jobname_dot 'job name must match' --var job_name=a.b
negative jobname_long 'job name must match' --var job_name=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
negative jobname_hyphen_end 'job name must match' --var job_name=bao-
negative servername_template 'tls_servername must match' --var count=3 --var 'tls_servername={{env "X"}}'
negative servername_interp 'tls_servername must match' --var count=3 --var 'tls_servername=${x}'
negative varpath_quote 'nomad_var_path must be path segments' --var 'nomad_var_path=a"b'
negative varpath_leading_slash 'nomad_var_path must be path segments' --var nomad_var_path=/x
negative varpath_trailing_slash 'nomad_var_path must be path segments' --var nomad_var_path=x/
negative volume_source_quote 'volume_source must match' --var 'volume_source=a"b'
negative version_latest 'openbao_version' --var openbao_version=latest
negative version_space 'openbao_version' --var 'openbao_version=1 2'
negative region_quote 'region must match' --var 'region=a"b'
negative image_space 'image must match' --var 'image=a b'
negative image_quote 'image must match' --var 'image=a"b'
variant gates_ok --var job_name=Bao-1 --var nomad_var_path=nomad/jobs/my_bao --var region=eu-west.1 --var image=registry.example:5000/team/openbao --var openbao_version=2.7.3-rc1

# ---------------------------------------------------------------------------
# examples: every vars file renders and validates; spot checks per file
# ---------------------------------------------------------------------------
shopt -s nullglob
EXAMPLES=("$PACK_DIR"/examples/*.hcl)
shopt -u nullglob
if [ "${#EXAMPLES[@]}" -gt 0 ]; then pass "examples: ${#EXAMPLES[@]} vars files"; else fail "examples: no examples/*.hcl files"; fi
for f in "${EXAMPLES[@]}"; do
  variant "ex_$(basename "$f" .hcl)" --var-file "$f"
done
for want in cluster-static cluster-shamir-csi transit single-node-test traefik; do
  if [ -s "$PACK_DIR/examples/$want.hcl" ]; then pass "examples: $want.hcl exists"; else fail "examples: $want.hcl missing"; fi
done
ex_has() { [ -s "$(file_of "ex_$1")" ] && has "ex_$1" "$2"; }
ex_lacks() { [ -s "$(file_of "ex_$1")" ] && lacks "ex_$1" "$2"; }
for n in cluster-static cluster-shamir-csi transit traefik; do
  ex_has $n 'count += 3$'
  ex_has $n '^ *retry_join \{'
  ex_has $n 'range nomadService "openbao"'
  ex_has $n '^ *health_check += "manual"'
done
ex_has cluster-static '^ *seal "static" \{'
ex_has cluster-static 'current_key_id +='
ex_has cluster-shamir-csi '^ *per_alloc += true'
ex_lacks cluster-shamir-csi '^ *seal "'
ex_has transit '^ *seal "transit" \{'
ex_has transit 'tls_ca_cert'
ex_has traefik 'HostSNI'
ex_has single-node-test 'tls_disable += true'
ex_has single-node-test 'count += 1$'
for n in cluster-static cluster-shamir-csi transit traefik; do
  ex_lacks $n '^ *tls_disable +='
done

# ---------------------------------------------------------------------------
# docs: README lists every variable, supporting files exist, ASCII only
# ---------------------------------------------------------------------------
echo "== docs"
for f in README.md CHANGELOG.md outputs.tpl LICENSE metadata.hcl; do
  if [ -s "$PACK_DIR/$f" ]; then pass "docs: $f exists"; else fail "docs: $f missing"; fi
done
if [ -d "$PACK_DIR/examples" ]; then pass "docs: examples/ exists"; else fail "docs: examples/ missing"; fi
for v in $(sed -n 's/^variable "\([a-z0-9_]*\)".*/\1/p' "$PACK_DIR/variables.hcl" 2>/dev/null); do
  if grep -Fq "\`$v\`" "$PACK_DIR/README.md" 2>/dev/null; then :; else fail "docs: README does not list variable $v"; fi
done
pass "docs: README variable check done"
if grep -Eq '^## \[?(Unreleased|0\.1\.0)' "$PACK_DIR/CHANGELOG.md" 2>/dev/null; then pass "docs: CHANGELOG has Unreleased or 0.1.0"; else fail "docs: CHANGELOG heading"; fi
if grep -Eq '^  version += "0\.1\.0"' "$PACK_DIR/metadata.hcl" 2>/dev/null; then pass "docs: metadata version 0.1.0"; else fail "docs: metadata version 0.1.0"; fi
# (macOS grep has no -P and treats [:print:] as matching high bytes; use a literal ASCII range)
if LC_ALL=C grep -n $'[^\t -~]' "$PACK_DIR"/templates/* "$PACK_DIR"/variables.hcl "$PACK_DIR"/metadata.hcl "$PACK_DIR"/README.md "$PACK_DIR"/CHANGELOG.md "$PACK_DIR"/outputs.tpl "$PACK_DIR"/examples/*.hcl >/dev/null 2>&1; then fail "docs: non-ASCII characters present"; else pass "docs: ASCII only"; fi
for w in robust seamless leverage powerful 'open source' delve unlock empower journey elevate game-changer cutting-edge; do
  if grep -qiw -- "$w" "$PACK_DIR/README.md" "$PACK_DIR"/examples/*.hcl 2>/dev/null; then fail "docs: README or examples use '$w'"; fi
done
# README sections that outputs.tpl cites must exist as headings
cited=$(sed -n 's/^See README: //p' "$PACK_DIR/outputs.tpl" | tr ',' '\n' | sed 's/^ *//; s/[ .]*$//')
if [ -z "$cited" ]; then fail "docs: outputs.tpl cites no README sections"; fi
while IFS= read -r sec; do
  [ -z "$sec" ] && continue
  if grep -Fxq "## $sec" "$PACK_DIR/README.md"; then pass "docs: README heading '$sec'"; else fail "docs: README lacks heading '## $sec'"; fi
done <<< "$cited"
for sec in "Initialise and unseal" Backups Upgrades "Deployments and health marking" Limitations Security Testing "Variables reference"; do
  if grep -Fxq "## $sec" "$PACK_DIR/README.md"; then pass "docs: README heading '$sec' present"; else fail "docs: README lacks heading '## $sec'"; fi
done
if grep -q 'ramble status\|ramble logs' "$PACK_DIR/README.md" "$PACK_DIR/outputs.tpl"; then fail "docs: refers to nonexistent ramble status/logs"; fi
if ! grep -Eq '^## 0\.1\.0' "$PACK_DIR/CHANGELOG.md" || grep -q '^## Unreleased' "$PACK_DIR/CHANGELOG.md"; then fail "docs: CHANGELOG must have a 0.1.0 section and no Unreleased section"; fi
if grep -Eq 'later release|no longer set from' "$PACK_DIR/CHANGELOG.md"; then fail "docs: CHANGELOG keeps superseded history"; fi
# outputs.tpl renders
if nomad-pack render "$PACK_DIR" --render-output-template >"$OUT/outputs.log" 2>&1 && ! grep -q '<no value>' "$OUT/outputs.log" && grep -q 'nomad job status' "$OUT/outputs.log"; then pass "docs: outputs.tpl renders"; else fail "docs: outputs.tpl render"; fi

# outputs.tpl: warning only when TLS is disabled
if nomad-pack render "$PACK_DIR" --render-output-template >"$OUT/o1.log" 2>&1 && ! grep -q 'WARNING' "$OUT/o1.log" && grep -q 'tls_cert' "$OUT/o1.log"; then pass "outputs: default names tls_cert, no warning"; else fail "outputs: default"; fi
if nomad-pack render "$PACK_DIR" --render-output-template --var tls_disable=true >"$OUT/o2.log" 2>&1 && grep -q 'WARNING: TLS is disabled' "$OUT/o2.log"; then pass "outputs: tls_disable warns"; else fail "outputs: tls_disable warning"; fi
if nomad-pack render "$PACK_DIR" --render-output-template --var seal_type=static --var static_seal_key_id=k1 >"$OUT/o3.log" 2>&1 && grep -q 'static_seal_key' "$OUT/o3.log" && ! grep -q '<no value>' "$OUT/o3.log"; then pass "outputs: static names static_seal_key"; else fail "outputs: static seal note"; fi
if grep -q 'static_seal_key' "$OUT/o1.log"; then fail "outputs: default mentions static seal"; else pass "outputs: default has no static seal note"; fi
if nomad-pack render "$PACK_DIR" --render-output-template --var seal_type=transit --var transit_address=https://t.example:8200 --var transit_key_name=k >"$OUT/o4.log" 2>&1 && grep -q 'hold the key transit_seal_token,' "$OUT/o4.log" && ! grep -q 'transit_seal_ca' "$OUT/o4.log" && ! grep -q '<no value>' "$OUT/o4.log"; then pass "outputs: transit names transit_seal_token"; else fail "outputs: transit seal note"; fi
if grep -q 'transit_seal' "$OUT/o1.log"; then fail "outputs: default mentions transit"; else pass "outputs: default has no transit note"; fi
if nomad-pack render "$PACK_DIR" --render-output-template --var traefik_host=bao.example.com >"$OUT/o5.log" 2>&1 && grep -q 'BAO_ADDR=https://bao.example.com' "$OUT/o5.log" && grep -q 'SAN' "$OUT/o5.log" && ! grep -q '<no value>' "$OUT/o5.log"; then pass "outputs: traefik prints address"; else fail "outputs: traefik address"; fi
if grep -q '^Traefik:' "$OUT/o1.log"; then fail "outputs: default mentions Traefik"; else pass "outputs: default has no Traefik note"; fi

# docs: runbook accuracy and consistency
if grep -Eq '<node[^>]*>:8200' "$PACK_DIR/README.md"; then fail "docs: README uses :8200 for a dynamic api port"; else pass "docs: README has no fixed :8200 node address"; fi
if grep -q 'remove-peer' "$PACK_DIR/README.md"; then pass "docs: README covers removing a dead peer"; else fail "docs: README lacks remove-peer"; fi
if grep -q 'on every eligible Nomad client\|on every eligible node' "$PACK_DIR/README.md" "$PACK_DIR/variables.hcl"; then fail "docs: volume advice says every eligible node"; else pass "docs: volume advice limited to count nodes"; fi
if grep -q 'transit_seal_token' "$PACK_DIR/variables.hcl" && grep -q 'transit_seal_ca' "$PACK_DIR/variables.hcl"; then pass "docs: variables.hcl lists transit items"; else fail "docs: variables.hcl lacks transit items"; fi
if grep -q 'Not needed when `tls_disable` is true' "$PACK_DIR/README.md"; then fail "docs: README says nomad_var_path unneeded with tls_disable alone"; else pass "docs: README nomad_var_path note corrected"; fi
if grep -n 'job_name' "$PACK_DIR/README.md" | grep -q '\[A-Za-z0-9_-\]'; then fail "docs: README job name regex allows underscore"; else pass "docs: README job name regex has no underscore"; fi
if grep -q '1 to 3 upgrade changes only' "$PACK_DIR/templates/openbao.nomad.tpl"; then fail "template: stale 1 to 3 comment"; else pass "template: no stale 1 to 3 comment"; fi
if grep -q 'Scaling from 1 to 3 replaces node 0' "$PACK_DIR/README.md"; then pass "docs: README notes 1 to 3 scaling"; else fail "docs: README lacks 1 to 3 scaling note"; fi

if nomad-pack render "$PACK_DIR" --render-output-template --var tls_disable=true --var seal_type=static --var static_seal_key_id=k1 >"$OUT/o6.log" 2>&1 && grep -q 'static_seal_key' "$OUT/o6.log" && ! grep -q 'must also hold' "$OUT/o6.log"; then pass "outputs: no 'also' when tls_disable"; else fail "outputs: 'also' with tls_disable"; fi
if grep -q 'must also hold' "$OUT/o3.log"; then pass "outputs: static keeps 'also' with TLS"; else fail "outputs: static lost 'also' with TLS"; fi
if nomad-pack render "$PACK_DIR" --render-output-template --var seal_type=transit --var transit_address=https://t.example:8200 --var transit_key_name=k --var transit_tls_ca=true >"$OUT/o7.log" 2>&1 && grep -q 'hold the key transit_seal_token and transit_seal_ca (PEM)' "$OUT/o7.log"; then pass "outputs: transit_tls_ca names transit_seal_ca"; else fail "outputs: transit_seal_ca not named"; fi

echo
echo "passed: $PASSES  failed: $FAILS"
[ "$FAILS" -eq 0 ]
