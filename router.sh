#!/bin/bash
# UPnP IGD over local HTTP. Output is one name=value per line.
# Exit 2: invalid mode, 3: silent, 4: renewal failed or same IP, 5: foreign, 6: refused,
# 7: no IPv4 gateway (no point in trying SSDP).
set -euo pipefail
set -f
export LC_ALL=C
case ${mode:-} in show|renew) ;; *) exit 2 ;; esac

ipv4() {
  local octet
  [[ $1 =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
  local IFS=.
  for octet in $1; do
    [[ $octet != 0?* && $octet -le 255 ]] || return 1
  done
}

router=$(route -n get default 2>/dev/null | awk '$1=="gateway:" {print $2}') || exit 7
ipv4 "$router" && [[ $router != 0.0.0.0 ]] || exit 7

# Resolve only HTTP paths at the numeric default gateway. Never follow redirects.
full() {
  local url port
  case $1 in
    http://*) url=$1 ;;
    *://*|//*|'') return 1 ;;
    /*) url=$base$1 ;;
    *) url=$base/$1 ;;
  esac
  local pattern='^http://([0-9.]+)(:([0-9]{1,5}))?/[A-Za-z0-9._~/?=&%+,-]*$'
  [[ $url =~ $pattern && ${BASH_REMATCH[1]} == "$router" ]] || return 1
  port=${BASH_REMATCH[3]:-80}
  (( 10#$port >= 1 && 10#$port <= 65535 )) || return 1
  printf '%s\n' "$url"
}

# Share a time budget across descriptions and services. Keep the four-byte HTTP
# trailer separate from the body and reject truncated, oversized or failed reads.
deadline=$((SECONDS + 12))
get() {
  local url=$1 response status body remaining=$((deadline - SECONDS))
  shift
  (( remaining > 0 )) || return 1
  if (( remaining > 5 )); then remaining=5; fi
  response=$(curl -q --noproxy '*' -gs --proto '=http' --connect-timeout 2 -m "$remaining" \
    --max-filesize 65536 -w '\n%{http_code}' "$@" -- "$url" | head -c 65541) || return 1
  status=${response##*$'\n'}
  body=${response%$'\n'*}
  [[ ${#response} -le 65540 && $body != "$response" && $body != *'<!DOCTYPE'* ]] || return 1
  # SOAP faults use HTTP 500. Only ForceTermination needs the error code.
  [[ $status == 200 || ( $status == 500 && ${action:-} == ForceTermination ) ]] || return 1
  printf '%s' "$body"
}

call() {
  local service=$1 action=$3
  get "$2" -H 'Content-Type: text/xml; charset="utf-8"' -H "SOAPAction: \"$service#$action\"" \
    -d "<?xml version=\"1.0\"?><s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\"><s:Body><u:$action xmlns:u=\"$service\"/></s:Body></s:Envelope>"
}

# Only fixed field names and our own numeric indexes enter XPath expressions.
xpath() { /usr/bin/xmllint --nonet --xpath "normalize-space($1)" - 2>/dev/null; }
value() { xpath "//*[local-name()='Body']//*[local-name()='$1']"; }
number() {
  local result
  result=$(value "$1") || return 1
  [[ $result =~ ^[0-9]{1,20}$ ]] || return 1
  printf '%s' "$result"
}
ip() {
  local address
  address=$(call "$1" "$2" GetExternalIPAddress | value NewExternalIPAddress) || return 1
  ipv4 "$address" || return 1
  printf '%s\n' "$address"
}

old='' base='' counter=
for location in ${locations:-} "http://$router:49000/igddesc.xml"; do
  [[ $location == http://* ]] || continue
  full "$location" >/dev/null || continue
  xml=$(get "$location") || continue
  root="/*[local-name()='root']"
  urlbase=$(xpath "$root/*[local-name()='URLBase']" <<<"$xml") || continue
  base=${urlbase:-$location}
  [[ $base == http://* ]] || continue
  base=${base#http://}
  base="http://${base%%/*}"
  full / >/dev/null || continue
  counter=
  # Some routers list several connections. Prefer the first with an assigned IP.
  for n in {1..8}; do
    service="($root//*[local-name()='service'][starts-with(*[local-name()='serviceType'],'urn:schemas-upnp-org:service:WAN')])[$n]"
    t=$(xpath "$service/*[local-name()='serviceType']" <<<"$xml") || break
    [[ -n $t ]] || break
    [[ $t =~ ^urn:schemas-upnp-org:service:WAN(IPConnection|PPPConnection|CommonInterfaceConfig):[12]$ ]] || continue
    path=$(xpath "$service/*[local-name()='controlURL']" <<<"$xml") || continue
    c=$(full "$path") || continue
    if [[ $t == *CommonInterface* ]]; then
      counter=$c; countertype=$t
      continue
    fi
    [[ -z $old || $old == 0.0.0.0 ]] || continue
    i=$(ip "$t" "$c") || continue
    [[ -z $old || $i != 0.0.0.0 ]] || continue
    old=$i; type=$t; control=$c
    path=$(xpath "$service/*[local-name()='SCPDURL']" <<<"$xml") || path=
    scpd=$(full "$path") || scpd=
  done
  if [[ -n $old ]]; then break; fi
done
[[ -n $old ]] || exit 3
id=$(xpath "$root/*[local-name()='device']/*[local-name()='UDN']" <<<"$xml") || id=
[[ $id =~ ^[0-9A-Za-z._:-]{1,255}$ ]] || id=

if [[ $mode == show ]]; then
  printf 'ip=%s\nid=%s\nrouter=%s\n' "$old" "$id" "$router"
  if [[ $xml == *'FRITZ!Box'* ]]; then echo "name=Fritzbox"; fi
  if uptime=$(call "$type" "$control" GetStatusInfo | number NewUptime); then echo "uptime=$uptime"; fi
  # If the action list is unavailable, the router can still refuse the request.
  if [[ -n $scpd ]] && actions=$(get "$scpd") &&
    supported=$(xpath "//*[local-name()='action']/*[local-name()='name'][.='ForceTermination']" <<<"$actions") &&
    [[ -z $supported ]]; then echo "renewable=no"; fi
  if [[ -n $counter ]]; then
    if rates=$(call "$countertype" "$counter" GetAddonInfos) &&
      up=$(number NewByteSendRate <<<"$rates") &&
      down=$(number NewByteReceiveRate <<<"$rates"); then
      printf 'up=%s\ndown=%s\n' "$up" "$down"
    else
      if sent=$(call "$countertype" "$counter" GetTotalBytesSent | number NewTotalBytesSent); then echo "sent=$sent"; fi
      if received=$(call "$countertype" "$counter" GetTotalBytesReceived | number NewTotalBytesReceived); then echo "received=$received"; fi
    fi
  fi
  exit 0
fi

[[ -n $id && $id == "${known:-}" ]] || exit 5
[[ $old != 0.0.0.0 ]] || exit 3
reply=$(call "$type" "$control" ForceTermination) || exit 4
error=$(value errorCode <<<"$reply") || exit 4
case $error in
  707) ;; # already disconnecting
  '') [[ $(xpath "local-name(//*[local-name()='Body']/*[local-name()='ForceTerminationResponse'])" <<<"$reply") == ForceTerminationResponse ]] || exit 4 ;;
  *) exit 6 ;;
esac
start=$SECONDS; deadline=$((start + 90)); nudged='' new=
while (( SECONDS < deadline )); do
  if (( deadline - SECONDS <= 2 )); then break; fi
  sleep 2
  (( SECONDS < deadline )) || break
  new=$(ip "$type" "$control") || new=
  if [[ -n $new && $new != 0.0.0.0 && $new != "$old" ]]; then echo "ip=$new"; exit 0; fi
  if [[ -z $nudged ]] && (( SECONDS - start >= 20 )); then
    call "$type" "$control" RequestConnection >/dev/null || true
    nudged=1
  fi
done
if [[ $new == "$old" ]]; then echo "ip=$new"; fi
exit 4
