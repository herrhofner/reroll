#!/bin/bash
# Tests router.sh against simulated routers and checks the translations. Uses no network, disconnects nothing.
cd "$(dirname "$0")"; lab=$(mktemp -d); trap 'rm -rf "$lab"' EXIT; export lab; failed=0
# kind=fritz: fixed location, multi-line. kind=other: other port, all on one line, first connection without IP, second one via PPP.
mock='
service() { echo "<service><serviceType>urn:schemas-upnp-org:service:$1</serviceType><controlURL>$2</controlURL><SCPDURL>$3</SCPDURL></service>"; }
curl() { echo "$*" >>"$lab/log"; case "$kind $*" in
 *ForceTermination*) if [ "$refuse" ]; then echo "<errorCode>606</errorCode>"; else touch "$lab/cut"; fi;;
 "other "*/empty*GetExternal*) echo "<NewExternalIPAddress>0.0.0.0</NewExternalIPAddress>";;
 *GetExternal*) if [ "$flood" ]; then yes "<NewExternalIPAddress>1.2.3.4</NewExternalIPAddress>" | head -c 20000000; elif [ -e "$lab/cut" ] && [ "$answer" = new ]; then echo "<NewExternalIPAddress>203.0.113.2</NewExternalIPAddress>"; else echo "<NewExternalIPAddress>203.0.113.1</NewExternalIPAddress>"; fi;;
 "fritz "*GetAddonInfos*) echo "<NewByteSendRate>11</NewByteSendRate><NewByteReceiveRate>22</NewByteReceiveRate>";;
 *GetTotalBytesSent*) echo "<NewTotalBytesSent>1000</NewTotalBytesSent>";;
 *GetTotalBytesReceived*) echo "<NewTotalBytesReceived>2000</NewTotalBytesReceived>";;
 *scpd*) echo "<name>$action</name>";;
 "fritz "*:49000/igddesc.xml) echo "<modelName>FRITZ!Box</modelName>"; echo "<UDN>uuid:my-box</UDN>"; service WANCommonInterfaceConfig:1 /z /z.xml; service WANIPConnection:1 /v /scpd; echo "<UDN>uuid:sub</UDN>";;
 "other "*:5000/rootDesc.xml) printf "<UDN>uuid:other</UDN>%s%s%s%s<UDN>uuid:sub</UDN>" "$(service WANCommonInterfaceConfig:1 z z.xml)" "$(service WANIPConnection:1 http://evil.example/v /scpd)" "$(service WANIPConnection:2 empty /scpd)" "$(service WANPPPConnection:1 ctl/ppp /scpd)" | tr -d "\n";;
 esac; }
sleep() { clock=$(($(cat "$lab/clock") + $1)); echo $clock >"$lab/clock"; }; date() { cat "$lab/clock"; }'
run() { rm -f "$lab/cut" "$lab/log"; echo 0 >"$lab/clock"; out=$( (echo "$mock"; cat router.sh) | /bin/sh ); code=$?; }
is() { if [ "$2" = "$3" ]; then echo "ok    $1"; else echo "FAIL  $1: expected '$3', got '$2'"; failed=1; fi; }
cut() { [ -e "$lab/cut" ] && echo yes || echo no; }
line() { echo "$out" | grep "^$1=" | tr '\n' ' '; }
r=$(/sbin/route -n get default | awk '/gateway/{print $2}')
export mode known answer flood locations kind action refuse
kind=fritz action=ForceTermination
mode=renew known=uuid:my-box answer=new; run; is "own box: new IP" "$code $out $(cut)" "0 ip=203.0.113.2 yes"
answer=same; run; is "own box: same IP" "$code $out" "4 ip=203.0.113.1"
known=uuid:another; run; is "foreign box: nothing disconnected" "$code $(cut)" "5 no"
known=; run; is "no remembered box: nothing disconnected" "$code $(cut)" "5 no"
mode=show; run; is "Fritzbox: ID, name, rates" "$(line id)$(line name)$(line up)$(line down)" "id=uuid:my-box name=Fritzbox up=11 down=22 "
is "every request without curlrc and proxy" "$(grep -vc -- '^-q --noproxy \* ' "$lab/log")" 0
flood=1; run; is "flood: one line per value" "$(echo "$out" | grep -c '^ip=1.2.3.4$')" 1; flood=
kind=other; run; is "other router without discovery: silent" "$code" 3
locations="http://203.0.113.9:5000/rootDesc.xml http://$r:80@evil.example:5000/rootDesc.xml"; run; is "locations on other hosts: never requested" "$code $(grep -c -e 203.0.113.9 -e evil "$lab/log")" "3 0"
locations="http://$r:5000/rootDesc.xml"; run; is "other router: connection with an IP" "$code $(line ip)$(line id)$(line name)" "0 ip=203.0.113.1 id=uuid:other "
is "other router: right service" "$(grep -c "http://$r:5000/ctl/ppp .*WANPPPConnection:1#GetExternal" "$lab/log") $(grep -c evil "$lab/log")" "1 0"
is "other router: counters instead of rates" "$(line up)$(line sent)$(line received)" "sent=1000 received=2000 "
is "can disconnect" "$(line renewable)" ""; action=GetStatusInfo; run; is "cannot disconnect" "$(line renewable)" "renewable=no "
mode=renew known=uuid:other answer=new; run; is "other router: new IP" "$code $out $(cut)" "0 ip=203.0.113.2 yes"
refuse=1; run; is "router refuses: reported at once" "$code $(cut) $(cat "$lab/clock")" "6 no 0"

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
exit $failed
