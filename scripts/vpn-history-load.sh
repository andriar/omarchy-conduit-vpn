#!/usr/bin/env bash
# Prints every saved latency history (one line per minute: uuid minute n sum max lost restarts).
# Model.histLoad checks each line again, so a damaged file cannot inject anything.
d="${XDG_STATE_HOME:-$HOME/.local/state}/omarchy-conduit/history"
for f in "$d"/*.tsv; do
  [ -f "$f" ] && head -c 400000 "$f"
done
exit 0
