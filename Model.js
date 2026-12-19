.pragma library

// Pure logic for the VPN list: parsing the `nmcli` output of the refresh script,
// deciding what to notify and what to auto-connect, and escaping text for
// notifications. No QML objects in here, so it runs under plain `node` in
// tests/model.test.js.

// Output of the refresh script. List lines are "UUID:NAME:TYPE": a UUID never
// holds a colon, the type never does either, but the name can (nmcli writes "\:").
// After a "---" line come "NET:<count>", "INFO:<uuid>:<ip>:<since>" and
// "<uuid>:<nmcli state>" lines. "HEALTH:<uuid>:<ok|bad|unknown>" says whether
// the tunnel of a connected VPN really carries traffic (see vpn-list.sh); the
// optional 4th field is the round-trip time in ms.
function parse(text) {
  var lines = String(text).split("\n")
  var known = []
  var active = {}
  var inActive = false
  var netCount = 0
  var infos = {}
  var health = {}
  var rtt = {}
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i]
    if (line === "---") { inActive = true; continue }
    if (line === "") continue
    var first = line.indexOf(":")
    if (first < 0) continue
    if (inActive) {
      var tag = line.substring(0, first)
      if (tag === "NET") {
        netCount = parseInt(line.substring(first + 1)) || 0
      } else if (tag === "INFO") {
        var p = line.substring(first + 1).split(":")
        infos[p[0]] = { ip: p[1] || "", ts: parseInt(p[2]) || 0 }
      } else if (tag === "HEALTH") {
        var h = line.substring(first + 1).split(":")
        health[h[0]] = h[1] || "unknown"
        var ms = parseFloat(h[2])
        if (isFinite(ms) && ms >= 0) rtt[h[0]] = ms
      } else {
        active[tag] = line.substring(first + 1)
      }
    } else {
      var last = line.lastIndexOf(":")
      if (last <= first) continue
      known.push({
        uuid: line.substring(0, first),
        name: line.substring(first + 1, last).replace(/\\:/g, ":"),
        type: line.substring(last + 1)
      })
    }
  }
  var counts = {}
  for (var c = 0; c < known.length; c++) counts[known[c].name] = (counts[known[c].name] || 0) + 1
  known.sort(function(a, b) {
    var x = a.name.toLowerCase(), y = b.name.toLowerCase()
    return x < y ? -1 : (x > y ? 1 : (a.uuid < b.uuid ? -1 : 1))
  })
  var vpns = []
  for (var j = 0; j < known.length; j++) {
    var v = known[j]
    var st = "down"
    if (active[v.uuid] !== undefined) st = active[v.uuid] === "activated" ? "up" : "connecting"
    vpns.push({ uuid: v.uuid, name: v.name, type: v.type, state: st, dupe: counts[v.name] > 1 })
  }
  return { vpns: vpns, info: infos, health: health, rtt: rtt, netUp: netCount > 0 }
}

// Runs after every refresh. `st` holds the memory between refreshes and is
// updated in place: { prevState, manualDown, autoFailed, autoFails, autoTried,
// badProbes } (uuid -> value). `ctx` is { autoUuids, busyUuid, netUp,
// actionRunning, health, info } (health and info are optional).
// Returns { drops: [{uuid, name, auto}], connect: uuid | "", reconnect: uuid | "" }:
// who dropped by itself (tell the user), which one to connect now, and which
// "connected" one has a dead tunnel and must be restarted (together at most
// one, since only one action runs at a time). A VPN the user switched off stays
// off, a failed login is not retried, and a try is made at most every 30 s.
// A dead tunnel is a VPN that NetworkManager calls up while STALE_PROBES
// refreshes in a row found no traffic; the first STALE_GRACE_S seconds after
// connecting are ignored.
var STALE_PROBES = 3
var STALE_GRACE_S = 30
function evaluate(list, st, ctx, now) {
  var drops = []
  var connect = ""
  var reconnect = ""
  st.badProbes = st.badProbes || {}
  var busy = ctx.actionRunning === true
  for (var i = 0; i < list.length; i++) {
    var v = list[i]
    var prev = st.prevState[v.uuid]
    var isAuto = (ctx.autoUuids || []).indexOf(v.uuid) >= 0
    if (v.state === "up") {
      st.manualDown[v.uuid] = false
      st.autoFailed[v.uuid] = false
      st.autoFails[v.uuid] = 0
      var since = ((ctx.info || {})[v.uuid] || {}).ts || 0
      var settled = !since || now / 1000 - since > STALE_GRACE_S
      st.badProbes[v.uuid] = (ctx.health || {})[v.uuid] === "bad" && settled ? (st.badProbes[v.uuid] || 0) + 1 : 0
    } else {
      st.badProbes[v.uuid] = 0
    }
    if (prev === "up" && v.state === "down" && !st.manualDown[v.uuid] && ctx.busyUuid !== v.uuid)
      drops.push({ uuid: v.uuid, name: v.name, auto: isAuto })
    st.prevState[v.uuid] = v.state
    if (isAuto && v.state === "down" && ctx.netUp && !st.manualDown[v.uuid]
        && !st.autoFailed[v.uuid] && !busy && now - (st.autoTried[v.uuid] || 0) > 30000) {
      st.autoTried[v.uuid] = now
      connect = v.uuid
      busy = true
    }
    if (isAuto && v.state === "up" && st.badProbes[v.uuid] >= STALE_PROBES && ctx.netUp
        && !st.manualDown[v.uuid] && !busy && now - (st.autoTried[v.uuid] || 0) > 30000) {
      st.autoTried[v.uuid] = now
      st.badProbes[v.uuid] = 0
      reconnect = v.uuid
      busy = true
    }
  }
  return { drops: drops, connect: connect, reconnect: reconnect }
}

// Names come from imported files, so they are untrusted: markup is escaped for
// notification daemons that render it.
function escapeMarkup(x) {
  return String(x).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;")
}

// The notify-send command line. "--" stops a name that starts with "-" being
// read as an option.
function notifyCommand(summary, body, critical) {
  var cmd = ["notify-send"]
  if (critical) cmd.push("-u", "critical")
  cmd.push("--", escapeMarkup(summary), escapeMarkup(body))
  return cmd
}


// ---- latency history -------------------------------------------------------
//
// What the widget measures (one ping per refresh) is kept as minute buckets for
// 24 h plus the raw samples of the last 15 min. Pure functions on a plain object,
// so they run under node in tests/model.test.js. Times are epoch milliseconds.
//
//   h = { buckets: { uuid: { minute: {n, sum, max, lost, rs} } },  // n answered, lost unanswered, rs restarts
//         recent:  { uuid: [[ms, value|-1], ...] },                // -1 = no answer
//         dirty: bool }
var MINUTE_MS = 60000
var KEEP_MINUTES = 1440
var RECENT_MS = 900000
var RANGES = {
  "15m": { ms: 900000, bucketMs: 9000 },
  "1h":  { ms: 3600000, bucketMs: 60000 },
  "24h": { ms: 86400000, bucketMs: 900000 }
}

function newHistory() { return { buckets: {}, recent: {}, dirty: false } }

function _bucket(h, uuid, now) {
  var b = h.buckets[uuid] = h.buckets[uuid] || {}
  var m = Math.floor(now / MINUTE_MS)
  if (!b[m]) {
    b[m] = { n: 0, sum: 0, max: 0, lost: 0, rs: 0 }
    var oldest = m - KEEP_MINUTES + 1
    for (var k in b) if (Number(k) < oldest) delete b[k]
  }
  return b[m]
}

// value: round-trip ms, or -1 when the probe got no answer.
function histAdd(h, uuid, now, value) {
  var cur = _bucket(h, uuid, now)
  if (value < 0) {
    cur.lost++
  } else {
    cur.n++
    cur.sum += value
    if (value > cur.max) cur.max = value
  }
  var r = h.recent[uuid] = h.recent[uuid] || []
  r.push([now, value])
  while (r.length > 0 && now - r[0][0] > RECENT_MS) r.shift()
  h.dirty = true
}

function histRestart(h, uuid, now) {
  _bucket(h, uuid, now).rs++
  h.dirty = true
}

function _ceil10(x) { return Math.max(10, Math.ceil(x / 10) * 10) }

// Chart data for one VPN. Returns
//   { points: [{ v, lost, none, restart }], vmax, lostPct, restarts, startMs, bucketMs }
// none = nothing measured in that slot (a gap, not a fault); lost = every probe unanswered.
function histSeries(h, uuid, range, now) {
  var cfg = RANGES[range] || RANGES["1h"]
  var count = Math.round(cfg.ms / cfg.bucketMs)
  // Aligned to the bucket size, so the window moves one whole slot at a time (the chart scrolls by slots).
  var start = (Math.floor(now / cfg.bucketMs) + 1) * cfg.bucketMs - cfg.ms
  var pts = []
  for (var i = 0; i < count; i++) pts.push({ v: 0, lost: false, none: true, restart: false, _n: 0, _l: 0 })
  var totalOk = 0, totalLost = 0, restarts = 0
  var b = h.buckets[uuid] || {}
  if (range === "15m") {
    var r = h.recent[uuid] || []
    for (var j = 0; j < r.length; j++) {
      var idx = Math.floor((r[j][0] - start) / cfg.bucketMs)
      if (idx < 0 || idx >= count) continue
      var p = pts[idx]
      if (r[j][1] < 0) { p._l++; totalLost++ } else { p._n++; p.v += r[j][1]; totalOk++ }
    }
    for (var k in b) {
      var t = Number(k) * MINUTE_MS
      if (b[k].rs > 0 && t + MINUTE_MS > start && t <= now) {
        t = Math.max(t, start)
        pts[Math.min(count - 1, Math.floor((t - start) / cfg.bucketMs))].restart = true
        restarts += b[k].rs
      }
    }
  } else {
    for (var k2 in b) {
      var t2 = Number(k2) * MINUTE_MS
      if (t2 + MINUTE_MS <= start || t2 > now) continue
      t2 = Math.max(t2, start)
      var q = pts[Math.min(count - 1, Math.floor((t2 - start) / cfg.bucketMs))]
      var bk = b[k2]
      q._n += bk.n; q._l += bk.lost; q.v += bk.sum
      totalOk += bk.n; totalLost += bk.lost
      if (bk.rs > 0) { q.restart = true; restarts += bk.rs }
    }
  }
  var vals = []
  for (var m = 0; m < pts.length; m++) {
    var pt = pts[m]
    if (pt._n + pt._l > 0) {
      pt.none = false
      if (pt._n > 0) { pt.v = Math.round(pt.v / pt._n * 10) / 10; vals.push(pt.v) }
      else { pt.v = 0; pt.lost = true }
    }
    delete pt._n; delete pt._l
  }
  vals.sort(function(a, c) { return a - c })
  var p95 = vals.length ? vals[Math.min(vals.length - 1, Math.floor(vals.length * 0.95))] : 20
  var total = totalOk + totalLost
  return {
    points: pts,
    vmax: _ceil10(p95 * 1.5),
    lostPct: total > 0 ? Math.round(totalLost / total * 1000) / 10 : 0,
    restarts: restarts,
    samples: total,
    startMs: start,
    bucketMs: cfg.bucketMs
  }
}

// Last `n` raw samples as chart points, for the row sparkline.
function histRecent(h, uuid, n) {
  var r = h.recent[uuid] || []
  var out = []
  var from = Math.max(0, r.length - n)
  for (var i = from; i < r.length; i++) out.push({ v: Math.max(0, r[i][1]), lost: r[i][1] < 0, none: false, restart: false })
  return out
}

// Text form kept in ~/.local/state/omarchy-conduit/history: one line per
// minute bucket, "uuid minute n sum max lost restarts". Only numbers and an id.
function histSerialize(h, only) {
  var lines = []
  for (var u in h.buckets) {
    if (only && u !== only) continue
    var b = h.buckets[u]
    var keys = Object.keys(b).map(Number).sort(function(a, c) { return a - c })
    for (var i = 0; i < keys.length; i++) {
      var e = b[keys[i]]
      lines.push([u, keys[i], e.n, Math.round(e.sum * 10) / 10, Math.round(e.max * 10) / 10, e.lost, e.rs].join(" "))
    }
  }
  return lines.join("\n") + (lines.length ? "\n" : "")
}

function histLoad(h, text, now) {
  var oldest = Math.floor(now / MINUTE_MS) - KEEP_MINUTES + 1
  var lines = String(text).split("\n")
  for (var i = 0; i < lines.length && i < 200000; i++) {
    var f = lines[i].trim().split(" ")
    if (f.length !== 7 || !/^[0-9a-fA-F-]{36}$/.test(f[0])) continue
    var nums = f.slice(1).map(Number)
    var ok = true
    for (var j = 0; j < nums.length; j++) if (!isFinite(nums[j]) || nums[j] < 0) ok = false
    if (!ok || nums[0] < oldest || nums[0] > Math.floor(now / MINUTE_MS) + 1) continue
    var b = h.buckets[f[0]] = h.buckets[f[0]] || {}
    b[nums[0]] = { n: nums[1], sum: nums[2], max: nums[3], lost: nums[4], rs: nums[5] }
  }
}
