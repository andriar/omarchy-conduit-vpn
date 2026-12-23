#!/usr/bin/env bash
# Lists VPN / WireGuard connections and which are active. Parsed by Model.js parse().
#   UUID:NAME:TYPE ...
#   ---
#   UUID:STATE ... (active connections)
#   NET:<n>               how many non-VPN connections are up (is there a network at all)
#   INFO:<uuid>:<ip>:<ts> address and activation time of each connected VPN
#   HEALTH:<uuid>:<ok|bad|unknown>:<ms>  does the tunnel really carry traffic, and how fast (see health())
#
# NetworkManager keeps calling an OpenVPN connection "activated" while OpenVPN restarts itself
# after a ping timeout; if that restart goes wrong the VPN looks connected but nothing passes.
# health() pings an address inside the tunnel (routing sends it through the tunnel; if the route is
# gone it leaves by the normal way and times out, which is also "bad"): the VPN gateway, or a /32 route (usually the
# server's own tunnel address) in the same /16 as our tunnel address. If the profile gives no such
# address the answer is "unknown" and nothing is ever restarted because of it.
health() {
  local u=$1 ip gw cands t found=0 out rtt
  ip=$(nmcli -g IP4.ADDRESS connection show uuid "$u" 2>/dev/null | head -1 | cut -d/ -f1)
  [ -n "$ip" ] || { echo "unknown:"; return; }
  gw=$(nmcli -g IP4.GATEWAY connection show uuid "$u" 2>/dev/null | head -1)
  cands=$(nmcli -g IP4.ROUTE connection show uuid "$u" 2>/dev/null | tr '|' '\n' \
    | sed -n -E 's/^ *dst = ([0-9.]+)\/32, nh = ([0-9.]+).*/\1 \2/p' \
    | awk -v me="$ip" -v pre="$(cut -d. -f1,2 <<<"$ip")" '$1 != me && $1 != $2 && index($1, pre".") == 1 {print $1}' | head -2)
  [ -n "$gw" ] && [ "$gw" != "--" ] && cands="$gw $cands"
  for t in $cands; do
    found=1
    if out=$(ping -c1 -W1 "$t" 2>/dev/null); then
      rtt=$(sed -n -E 's/.*time[=<]([0-9.]+) ?ms.*/\1/p' <<<"$out" | head -1)
      echo "ok:$rtt"; return
    fi
  done
  [ "$found" = 1 ] && echo "bad:" || echo "unknown:"
}
# A failing nmcli (NetworkManager down) must not look like "no VPNs": exit with its status.
all=$(nmcli -t -f UUID,NAME,TYPE connection show) || exit
grep -E ':(vpn|wireguard)$' <<<"$all"
echo '---'
nmcli -t -f UUID,STATE connection show --active
echo "NET:$(nmcli -t -f TYPE,STATE connection show --active | grep -v -E '^(vpn|wireguard|loopback|bridge|tun|dummy)' | grep -c ':activated')"
for u in $(nmcli -t -f UUID,TYPE connection show --active | grep -E ':(vpn|wireguard)$' | cut -d: -f1); do
  ip=$(nmcli -t -f IP4.ADDRESS connection show uuid "$u" 2>/dev/null | head -1 | cut -d: -f2 | cut -d/ -f1)
  ts=$(nmcli -g connection.timestamp connection show uuid "$u" 2>/dev/null)
  echo "INFO:$u:$ip:$ts"
  echo "HEALTH:$u:$(health "$u")"
done
exit 0
