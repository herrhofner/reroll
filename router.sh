# Talks to the router via UPnP IGD, without a password.
# Call with mode=show or mode=renew (disconnect, print the new IP), plus known=<ID of the remembered router>
# and locations=<URLs of possible device descriptions>. Without locations, the fixed Fritzbox URL is tried.
# Output: one name=value per line. Exit 3: router silent, 4: no new IP, 5: not the remembered router, 6: router refuses to disconnect
export LC_ALL=C
set -f
router=$(/sbin/route -n get default | awk '/gateway/{print $2}')
# The router may be a stranger's: ignore the user's curl settings and proxies, read at most 64 KB
get() { curl -q --noproxy '*' -g -s -m 5 "$@" | head -c 65536; }
call() { get "$2" -H 'Content-Type: text/xml; charset="utf-8"' -H "SOAPAction: \"$1#$3\"" -d "<?xml version=\"1.0\"?><s:Envelope xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\" s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\"><s:Body><u:$3 xmlns:u=\"$1\"/></s:Body></s:Envelope>"; }
value() { tr '<' '\n' | sed -n "s/^$1>\([0-9A-Za-z._:-]*\)[[:space:]]*$/\1/p" | head -n 1; }
ip() { call "$type" "$control" GetExternalIPAddress | value NewExternalIPAddress; }
# Completes a URL from the description. Only the router itself is allowed.
# shortcut: relative paths start at the root, change this if a router uses paths relative to its description
full() {
  case "$1" in http://*) u=$1 ;; /*) u=$base$1 ;; ?*) u=$base/$1 ;; *) return ;; esac
  case "$u" in *[!A-Za-z0-9._~:/?=\&%+,-]*) ;; "http://$router:"*|"http://$router/"*) echo "$u" ;; esac
}
old=
for location in $locations "http://$router:49000/igddesc.xml"; do
  base=; [ -n "$(full "$location")" ] || continue
  xml=$(get "$location")
  base=$(printf '%s\n' "$xml" | tr '<' '\n' | sed -n 's/^URLBase>//p' | head -n 1)
  base=$(echo "${base:-$location}" | sed -E 's#^(http://[^/]+).*#\1#')
  services=$(printf '%s\n' "$xml" | tr -d ' \t\r' | tr '<' '\n' | awk -F'>' '
    $1=="service" {t=c=s=""} $1=="serviceType" {t=$2} $1=="controlURL" {c=$2} $1=="SCPDURL" {s=$2}
    $1=="/service" && c && t ~ /^urn:schemas-upnp-org:service:WAN(IPConnection|PPPConnection|CommonInterfaceConfig):[12]$/ {print t, c, s}' | head -n 8)
  # Some routers list several connections. Take the first one with an IP, else the first one that answers.
  while read -r t c s; do
    c=$(full "$c"); [ -n "$c" ] || continue
    case "$t" in *CommonInterface*) counter=$c; countertype=$t; continue ;; esac
    case "$old" in ''|0.0.0.0) ;; *) continue ;; esac
    i=$(call "$t" "$c" GetExternalIPAddress | value NewExternalIPAddress)
    [ -z "$i" ] || { [ -n "$old" ] && [ "$i" = 0.0.0.0 ]; } && continue
    old=$i; type=$t; control=$c; scpd=$(full "$s")
  done <<SERVICES
$services
SERVICES
  [ -n "$old" ] && break
done
[ -z "$old" ] && exit 3
id=$(printf '%s\n' "$xml" | value UDN)
if [ "$mode" = show ]; then
  echo "ip=$old"
  echo "id=$id"
  echo "router=$router"
  case "$xml" in *'FRITZ!Box'*) echo "name=Fritzbox" ;; esac
  echo "uptime=$(call "$type" "$control" GetStatusInfo | value NewUptime)"
  # If the list of actions cannot be read, assume disconnecting works. The router can still refuse it.
  actions=; [ -n "$scpd" ] && actions=$(get "$scpd")
  case "$actions" in ''|*ForceTermination*) ;; *) echo "renewable=no" ;; esac
  if [ -n "$counter" ]; then
    rates=$(call "$countertype" "$counter" GetAddonInfos) # Fritzbox only: ready-made rates
    up=$(printf '%s\n' "$rates" | value NewByteSendRate)
    if [ -n "$up" ]; then
      echo "up=$up"
      echo "down=$(printf '%s\n' "$rates" | value NewByteReceiveRate)"
    else
      echo "sent=$(call "$countertype" "$counter" GetTotalBytesSent | value NewTotalBytesSent)"
      echo "received=$(call "$countertype" "$counter" GetTotalBytesReceived | value NewTotalBytesReceived)"
    fi
  fi
  exit 0
fi
[ -n "$id" ] && [ "$id" = "$known" ] || exit 5
case "$(call "$type" "$control" ForceTermination | value errorCode)" in ''|707) ;; *) exit 6 ;; esac # 707: already disconnecting
start=$(date +%s); nudged=
while [ $(($(date +%s) - start)) -lt 90 ]; do
  sleep 2
  new=$(ip)
  case "$new" in ''|0.0.0.0|"$old") ;; *) echo "ip=$new"; exit 0 ;; esac
  # in case the router does not reconnect by itself
  [ -z "$nudged" ] && [ $(($(date +%s) - start)) -ge 20 ] && { call "$type" "$control" RequestConnection >/dev/null; nudged=1; }
done
echo "ip=$new"; exit 4
