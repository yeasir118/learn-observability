#!/usr/bin/env bash
# Issues a leaf for every TinyShop component (TS-029): the certificate inventory, as code.
# Usage: ./issue-all.sh   (after create-ca.sh; honours TINYSHOP_PKI_OUT like the other scripts)
set -euo pipefail
PKI="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# server-client: answers calls AND calls other components (its client side is for mTLS, TS-034).
# server:        only answers; never calls another TinyShop component.
#
# component        profile         names (SAN)
COMPONENTS="
frontend           server-client   DNS:frontend.tinyshop.internal,DNS:localhost,IP:127.0.0.1,IP:::1
gateway            server-client   DNS:gateway.tinyshop.internal
product-service    server-client   DNS:product-service.tinyshop.internal
user-service       server-client   DNS:user-service.tinyshop.internal
order-service      server-client   DNS:order-service.tinyshop.internal
payment-service    server          DNS:payment-service.tinyshop.internal
product-db         server          DNS:product-db.tinyshop.internal
user-db            server          DNS:user-db.tinyshop.internal
order-db           server          DNS:order-db.tinyshop.internal
"

while read -r component profile san; do
  [[ -z "$component" || "$component" == \#* ]] && continue   # skip blank lines and comments
  # "bash <script>", so it works even where the file isn't marked executable.
  bash "$PKI/issue-leaf.sh" "$component" "$profile" "$san"
done <<< "$COMPONENTS"
