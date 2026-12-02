#!/usr/bin/env bash
# Keeps one proxied Cloudflare A record pointed at this network's public IPv4.
# The record is identified by its comment (CF_COMMENT), so other A records on the
# same name (e.g. the Azure origin) are never touched.
# Settings come from /etc/cf-ddns.env: CF_API_TOKEN, CF_ZONE, CF_RECORD, CF_COMMENT
set -euo pipefail

: "${CF_API_TOKEN:?}" "${CF_ZONE:?}" "${CF_RECORD:?}" "${CF_COMMENT:?}"
api="https://api.cloudflare.com/client/v4"
cf() { curl -fsS -H "Authorization: Bearer ${CF_API_TOKEN}" -H "Content-Type: application/json" "$@"; }

ip=$(curl -4fsS --max-time 10 https://1.1.1.1/cdn-cgi/trace | awk -F= '$1=="ip"{print $2}')
if [[ ! $ip =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]]; then
  echo "Could not determine public IPv4 (got: '${ip}')" >&2
  exit 1
fi

zone_id=$(cf -G "$api/zones" --data-urlencode "name=${CF_ZONE}" | jq -r '.result[0].id // empty')
if [[ -z $zone_id ]]; then
  echo "Zone ${CF_ZONE} not found (is it active in Cloudflare, and can the token read it?)" >&2
  exit 1
fi

records=$(cf -G "$api/zones/$zone_id/dns_records" \
  --data-urlencode "type=A" --data-urlencode "name=${CF_RECORD}" --data-urlencode "per_page=100")

# 1) the record we own (by comment)
rec=$(jq -c --arg c "$CF_COMMENT" '[.result[] | select(.comment == $c)][0] // empty' <<<"$records")
# 2) first run after moving DNS to Cloudflare: adopt an imported record that has no
#    comment yet (one with our IP, or the only uncommented one) instead of creating a
#    duplicate. Records commented for another origin (e.g. caddy-azure) are never adopted.
if [[ -z $rec ]]; then
  rec=$(jq -c --arg ip "$ip" '
    [.result[] | select((.comment // "") == "")] as $free
    | ([$free[] | select(.content == $ip)][0])
      // (if ($free | length) == 1 then $free[0] else empty end)
      // empty' <<<"$records")
fi

body=$(jq -nc --arg n "$CF_RECORD" --arg ip "$ip" --arg c "$CF_COMMENT" \
  '{type: "A", name: $n, content: $ip, proxied: true, ttl: 1, comment: $c}')

if [[ -z $rec ]]; then
  cf -X POST "$api/zones/$zone_id/dns_records" --data "$body" >/dev/null
  echo "Created ${CF_RECORD} -> ${ip}"
  exit 0
fi

rec_id=$(jq -r '.id' <<<"$rec")
current=$(jq -r '.content' <<<"$rec")
current_comment=$(jq -r '.comment // ""' <<<"$rec")
current_proxied=$(jq -r '.proxied' <<<"$rec")

if [[ $current == "$ip" && $current_comment == "$CF_COMMENT" && $current_proxied == "true" ]]; then
  exit 0   # nothing to do
fi

cf -X PATCH "$api/zones/$zone_id/dns_records/$rec_id" --data "$body" >/dev/null
echo "Updated ${CF_RECORD}: ${current} -> ${ip}"
