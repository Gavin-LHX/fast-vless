#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
source <(sed -n '/^select_reality_domain()/,/^}/p' xrayvless.sh)

rank_reality_domains() {
  {
    sed -n '/^import os$/,/^with ThreadPoolExecutor(6)/p' xrayvless.sh | sed '$d'
    cat <<'PY'
socket.getaddrinfo = lambda host, *a, **kw: [(2, 1, 6, "", (host, 443))]
def samples(family, addr, udp=False):
    if udp:
        return []
    return {"slow": [40, 40, 40], "fast": [4, 5, 999], "bad": [1], "next": [10, 10]}[addr[0]]
def icmp(ip):
    return [19, 19, 22] if ip == "next" else []
PY
    sed -n '/^with ThreadPoolExecutor(6)/,/^PY$/p' xrayvless.sh | sed '$d'
  } | python3 - "$@"
}

get_reality_candidates() { echo slow; echo bad; }
get_global_reality_candidates() { echo fast; echo next; }
yellow() { :; }
green() { :; }
REALITY_LAST_RESORT_DOMAIN=fallback
[[ $(rank_reality_domains slow bad fast next) == $'fast fast 5.00\nnext next 11.00\nslow slow 40.00' ]]
probe_reality_domain() { [[ $2 != fast && $2 == "$3" ]]; }
select_reality_domain mock JP
[[ $SNI == next ]]
probe_reality_domain() { [[ $2 == fallback ]]; }
select_reality_domain mock JP
[[ $SNI == fallback ]]
echo "Reality ranking tests passed"
