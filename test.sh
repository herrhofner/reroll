#!/bin/bash
# The router process calls the mocks exported via declare -f.
# shellcheck disable=SC2329
# Test router.sh with a simulated gateway, HTTP responses and clock. No live network.
set -euo pipefail
cd "$(dirname "$0")"
lab=$(mktemp -d)
trap 'rm -rf "$lab"' EXIT
export lab
failed=0
r=192.0.2.1
route() { printf 'gateway: %s\n' "$gateway"; }
sleep() { SECONDS=$((SECONDS + 25)); }
service() { echo "<service><serviceType>urn:schemas-upnp-org:service:$1</serviceType><controlURL>$2</controlURL><SCPDURL>$3</SCPDURL></service>"; }
soap() { printf '<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"><s:Body>%s</s:Body></s:Envelope>' "$1"; }
curl() {
  local status=200
  echo "$*" >>"$lab/log"
  case "$kind $*" in
    *ForceTermination\"*)
      case $refuse in
        timeout) return 28 ;;
        invalid) echo '<broken>' ;;
        606|707) soap "<Fault><errorCode>$refuse</errorCode></Fault>"; status=500 ;;
        *) touch "$lab/cut"; soap '<ForceTerminationResponse/>' ;;
      esac ;;
    "other "*GetExternal*/empty) soap "<NewExternalIPAddress>0.0.0.0</NewExternalIPAddress>" ;;
    *GetExternal*)
      if [[ -e $lab/cut ]]; then
        case $answer in
          new) soap '<NewExternalIPAddress>203.0.113.2</NewExternalIPAddress>' ;;
          offline) return 28 ;;
          *) soap "<NewExternalIPAddress>$wan</NewExternalIPAddress>" ;;
        esac
      else
        soap "<NewExternalIPAddress>$wan</NewExternalIPAddress>"
        case $fault in
          flood) printf '%70000s' ' ' ;;
          partial) return 18 ;;
          redirect) status=302 ;;
          timeout) return 28 ;;
        esac
      fi ;;
    "fritz "*GetAddonInfos*) soap '<NewByteSendRate>11</NewByteSendRate><NewByteReceiveRate>22</NewByteReceiveRate>' ;;
    *GetTotalBytesSent*) soap '<NewTotalBytesSent>1000</NewTotalBytesSent>' ;;
    *GetTotalBytesReceived*) soap '<NewTotalBytesReceived>2000</NewTotalBytesReceived>' ;;
    *GetStatusInfo*) soap '<NewUptime>123</NewUptime>' ;;
    *scpd*) echo "<scpd><action><name>$capability</name></action></scpd>" ;;
    "fritz "*:49000/igddesc.xml)
      echo "$prefix<root xmlns=\"urn:schemas-upnp-org:device-1-0\"><device><modelName>FRITZ!Box</modelName>"
      echo "<UDN>$udn</UDN>"
      service WANCommonInterfaceConfig:1 /z /z.xml
      service WANIPConnection:1 /v /scpd
      echo "<device><UDN>uuid:sub</UDN></device></device></root>" ;;
    "other "*:5000/rootDesc.xml)
      printf "<root><device><UDN>uuid:other</UDN>%s%s%s%s</device></root>" \
        "$(service WANCommonInterfaceConfig:1 z z.xml)" "$(service WANIPConnection:1 http://evil.example/v /scpd)" \
        "$(service WANIPConnection:2 empty /scpd)" "$(service WANPPPConnection:1 ctl/ppp /scpd)" ;;
    *) status=404 ;;
  esac
  printf '\n%s' "$status"
}
run() {
  rm -f "$lab/cut"
  : >"$lab/log"
  code=0
  out=$( { declare -f route sleep service soap curl; cat router.sh; } | /bin/bash ) || code=$?
}
is() { if [[ $2 == "$3" ]]; then echo "ok    $1"; else echo "FAIL  $1: expected '$3', got '$2'"; failed=1; fi; }
disconnected() { if [[ -e $lab/cut ]]; then echo yes; else echo no; fi; }
line() { printf '%s\n' "$out" | awk -v key="$1=" 'index($0,key)==1 {printf "%s ",$0}'; }
export mode known answer locations kind capability refuse gateway wan fault prefix udn
kind=fritz capability=ForceTermination gateway=$r wan=203.0.113.1 udn=uuid:my-box
locations='' refuse='' fault='' prefix=''
mode=renew known=uuid:my-box answer=new
run; is "own box: new IP" "$code $out $(disconnected)" "0 ip=203.0.113.2 yes"
answer=same; run; is "own box: same IP" "$code $out" "4 ip=203.0.113.1"
is "only one reconnect request" "$(grep -c RequestConnection "$lab/log")" 1
answer=offline; run; is "no response after disconnect" "$code $out" "4 "
for refuse in timeout invalid; do
  run; is "disconnect $refuse" "$code $(disconnected)" "4 no"
done
refuse=707; run; is "already disconnecting" "$code $out" "4 ip=203.0.113.1"
refuse=
mode=typo; run; is "invalid mode" "$code $(disconnected)" "2 no"
mode=renew
known=uuid:another; run; is "foreign box: nothing disconnected" "$code $(disconnected)" "5 no"
known=; run; is "no remembered box: nothing disconnected" "$code $(disconnected)" "5 no"
known=uuid:my-box
for wan in 256.1.1.1 1.2.3 001.2.3.4 2001:db8::1 0.0.0.0; do
  run; is "invalid WAN address $wan" "$code $(disconnected)" "3 no"
done
wan=203.0.113.1
mode=show; run; is "Fritzbox: ID, name, rates" "$(line id)$(line name)$(line up)$(line down)$(line uptime)" "id=uuid:my-box name=Fritzbox up=11 down=22 uptime=123 "
is "every request without curlrc and proxy" "$(grep -vc -- '^-q --noproxy \* ' "$lab/log")" 0
for gateway in '' link#2 999.1.2.3; do
  run; is "no IPv4 route" "$code $(cat "$lab/log")" "7 "
done
gateway=$r
for fault in flood partial redirect timeout; do
  run; is "discard $fault" "$code $out" "3 "
done
fault=
prefix='<!DOCTYPE root>'; run; is "reject DTD" "$code" 3; prefix=
udn='broken&#10;router=bad'; run; is "invalid ID" "$(line id)$(line router)" "id= router=$r "; udn=uuid:my-box
kind=other; run; is "other router without discovery: silent" "$code" 3
locations="http://203.0.113.9:5000/rootDesc.xml http://$r:80@evil.example:5000/rootDesc.xml http://$r:99999/rootDesc.xml"
run; is "invalid locations never requested" "$code $(grep -c rootDesc "$lab/log")" "3 0"
locations="http://$r:5000/rootDesc.xml"; run; is "other router: connection with an IP" "$code $(line ip)$(line id)$(line name)" "0 ip=203.0.113.1 id=uuid:other "
is "other router: right service" "$(grep -c "WANPPPConnection:1#GetExternal.*http://$r:5000/ctl/ppp" "$lab/log") $(grep -c evil "$lab/log")" "1 0"
is "other router: counters instead of rates" "$(line up)$(line sent)$(line received)" "sent=1000 received=2000 "
is "can disconnect" "$(line renewable)" ""; capability=GetStatusInfo; run; is "cannot disconnect" "$(line renewable)" "renewable=no "
mode=renew known=uuid:other answer=new; run; is "other router: new IP" "$code $out $(disconnected)" "0 ip=203.0.113.2 yes"
refuse=606; run; is "router refuses: reported at once" "$code $(disconnected)" "6 no"

# Every text in the code needs a translation with the same placeholders.
python3 - <<'PY' || failed=1
import glob, json, re, subprocess, sys
used = {k for f in ("main.swift", "Bubble.swift") for k in re.findall(r'\btr\("([^"]+)"', open(f).read())} | {"NSLocalNetworkUsageDescription"}
def strings(path):
    return json.loads(subprocess.check_output(["plutil", "-convert", "json", "-o", "-", path]))

english = strings("lang/en.strings")
bad = set(english) != used
if bad:
    print("FAIL  English keys vs. code, missing:", used - set(english), "unused:", set(english) - used)
for f in sorted(glob.glob("lang/*.strings")):
    d = strings(f)
    wanted = set(english)
    wrong = [k for k, v in d.items() if not v.strip() or re.findall(r"%.?", v) != re.findall(r"%.?", k)]
    if set(d) != wanted or wrong:
        bad = 1; print("FAIL ", f, "missing:", wanted - set(d), "unused:", set(d) - wanted, "placeholders:", wrong)
    else: print("ok    " + f)
sys.exit(bad)
PY
swiftc -D CHECKS main.swift Bubble.swift -o "$lab/checks"
"$lab/checks"
exit "$failed"
