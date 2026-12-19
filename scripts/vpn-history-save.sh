#!/usr/bin/env bash
# Saves the latency history of one VPN: environment HIST_UUID (the connection id) and HIST_TEXT
# (lines of numbers, see Model.histSerialize). The file is written to a temporary name and renamed,
# so a crash never leaves half a file. Files older than 2 days are removed (a deleted VPN).
[[ "$HIST_UUID" =~ ^[0-9a-fA-F-]{36}$ ]] || exit 1
d="${XDG_STATE_HOME:-$HOME/.local/state}/omarchy-conduit/history"
mkdir -p "$d" || exit 1
tmp=$(mktemp "$d/.save.XXXXXX") || exit 1
if ! { printf '%s' "$HIST_TEXT" > "$tmp" && mv -f "$tmp" "$d/$HIST_UUID.tsv"; }; then rm -f "$tmp"; exit 1; fi
find "$d" -name '*.tsv' -mtime +2 -delete 2>/dev/null
exit 0
