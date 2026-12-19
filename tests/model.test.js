// Run with: node tests/model.test.js
const fs = require("fs");
const path = require("path");
const src = fs.readFileSync(path.join(__dirname, "..", "Model.js"), "utf8").replace(/^\.pragma library\s*$/m, "");
const M = new Function(src + "\nreturn { parse, evaluate, escapeMarkup, notifyCommand, newHistory, histAdd, histRestart, histSeries, histRecent, histSerialize, histLoad };")();

let pass = 0, fail = 0;
const eq = (a, b, m) => { const ok = JSON.stringify(a) === JSON.stringify(b); ok ? pass++ : fail++; console.log((ok ? "PASS " : "FAIL ") + m + (ok ? "" : `  got ${JSON.stringify(a)} want ${JSON.stringify(b)}`)); };

// ---- parse ----
const U1 = "11111111-1111-1111-1111-111111111111", U2 = "22222222-2222-2222-2222-222222222222", U3 = "33333333-3333-3333-3333-333333333333";
let r = M.parse(`${U1}:Work:vpn\n${U2}:home wg:wireguard\n---\nNET:1\n`);
eq(r.vpns.map(v => [v.name, v.type, v.state]), [["home wg", "wireguard", "down"], ["Work", "vpn", "down"]], "sorted by name, all down");
eq(r.netUp, true, "net up");
r = M.parse(`${U1}:Work:vpn\n---\nNET:0\n`);
eq(r.netUp, false, "net down");
eq(M.parse("").vpns, [], "empty input");
eq(M.parse("garbage\n:\n---\n").vpns, [], "garbage lines ignored");
r = M.parse(`${U1}:Office\\: HQ:vpn\n---\nNET:1\n`);
eq(r.vpns[0].name, "Office: HQ", "escaped colon in name");
r = M.parse(`${U1}:A:vpn\n${U2}:B:vpn\n${U3}:C:wireguard\n---\n${U1}:activated\n${U2}:activating\nNET:1\nINFO:${U1}:10.0.0.2:1700000000\n`);
eq(r.vpns.map(v => v.state), ["up", "connecting", "down"], "up / connecting / down");
eq(r.info[U1], { ip: "10.0.0.2", ts: 1700000000 }, "info parsed");
eq(r.info[U2], undefined, "no info for others");
r = M.parse(`${U1}:Dup:vpn\n${U2}:dup:vpn\n${U3}:Dup:vpn\n---\n`);
eq(r.vpns.map(v => [v.name, v.uuid, v.dupe]), [["Dup", U1, true], ["dup", U2, false], ["Dup", U3, true]], "dupe flag is per exact name; ties sort by uuid");
r = M.parse(`${U2}:same:vpn\n${U1}:same:vpn\n---\n`);
eq(r.vpns.map(v => v.uuid), [U1, U2], "same name sorts by uuid");
r = M.parse(`${U1}:x:vpn\n---\nINFO:${U1}\nNET:abc\n`);
eq(r.info[U1], { ip: "", ts: 0 }, "short INFO tolerated");
eq(r.netUp, false, "non-numeric NET is 0");
r = M.parse(`${U1}:x:vpn\r\n---\n`);
eq(r.vpns.length, 1, "CRLF does not crash");

// ---- evaluate ----
const fresh = () => ({ prevState: {}, manualDown: {}, autoFailed: {}, autoFails: {}, autoTried: {}, badProbes: {} });
const ctx = (o) => Object.assign({ autoUuids: [], busyUuid: "", netUp: true, actionRunning: false }, o);
const vp = (uuid, state, name) => ({ uuid, name: name || uuid, type: "vpn", state, dupe: false });
let st = fresh();
let e = M.evaluate([vp(U1, "up")], st, ctx(), 1000);
eq(e, { drops: [], connect: "", reconnect: "" }, "up: nothing to do");
e = M.evaluate([vp(U1, "down", "Work")], st, ctx(), 2000);
eq(e.drops, [{ uuid: U1, name: "Work", auto: false }], "drop after up is reported");
e = M.evaluate([vp(U1, "down", "Work")], st, ctx(), 3000);
eq(e.drops, [], "drop reported once");

st = fresh(); M.evaluate([vp(U1, "up")], st, ctx(), 1);
st.manualDown[U1] = true;
e = M.evaluate([vp(U1, "down")], st, ctx({ autoUuids: [U1] }), 100000);
eq(e, { drops: [], connect: "", reconnect: "" }, "manual down: no drop, no auto-connect");

st = fresh(); M.evaluate([vp(U1, "up")], st, ctx(), 1);
e = M.evaluate([vp(U1, "down")], st, ctx({ busyUuid: U1 }), 2);
eq(e.drops, [], "busy uuid: no drop notice");

st = fresh(); M.evaluate([vp(U1, "up")], st, ctx({ autoUuids: [U1] }), 1);
e = M.evaluate([vp(U1, "down", "W")], st, ctx({ autoUuids: [U1] }), 100000);
eq(e, { drops: [{ uuid: U1, name: "W", auto: true }], connect: U1, reconnect: "" }, "auto vpn drops: notice (auto) and reconnect");
e = M.evaluate([vp(U1, "down")], st, ctx({ autoUuids: [U1] }), 100000 + 29000);
eq(e.connect, "", "no retry within 30 s");
e = M.evaluate([vp(U1, "down")], st, ctx({ autoUuids: [U1] }), 100000 + 30001);
eq(e.connect, U1, "retry after 30 s");

st = fresh();
eq(M.evaluate([vp(U1, "down")], st, ctx({ autoUuids: [U1], netUp: false }), 100000).connect, "", "no connect without network");
eq(M.evaluate([vp(U1, "down")], st, ctx({ autoUuids: [U1], actionRunning: true }), 100000).connect, "", "no connect while an action runs");
eq(M.evaluate([vp(U1, "down")], st, ctx({ autoUuids: [] }), 100000).connect, "", "not marked auto: no connect");
eq(M.evaluate([vp(U1, "connecting")], st, ctx({ autoUuids: [U1] }), 100000).connect, "", "connecting: no connect");
st.autoFailed[U1] = true;
eq(M.evaluate([vp(U1, "down")], st, ctx({ autoUuids: [U1] }), 100000).connect, "", "failed login: not retried");
M.evaluate([vp(U1, "up")], st, ctx(), 200000);
eq([st.autoFailed[U1], st.autoFails[U1], st.manualDown[U1]], [false, 0, false], "coming up clears failure memory");

st = fresh();
e = M.evaluate([vp(U1, "down"), vp(U2, "down")], st, ctx({ autoUuids: [U1, U2] }), 100000);
eq(e.connect, U1, "only one auto-connect per round");
e = M.evaluate([vp(U1, "down"), vp(U2, "down")], st, ctx({ autoUuids: [U1, U2] }), 100001);
eq(e.connect, U2, "next round takes the other one (first is within 30 s)");

// ---- notifications ----
eq(M.escapeMarkup("a & <b>"), "a &amp; &lt;b&gt;", "markup escaped");
eq(M.escapeMarkup("&lt;"), "&amp;lt;", "ampersand first, no double decoding");
eq(M.notifyCommand("VPN", "x", false), ["notify-send", "--", "VPN", "x"], "plain command");
eq(M.notifyCommand("t", "-oops <img>", true), ["notify-send", "-u", "critical", "--", "t", "-oops &lt;img&gt;"], "critical, leading dash safe, markup escaped");

// ---- dead tunnel ("connected" but no traffic) ----
const bad = { [U1]: "bad" }, old = { [U1]: { ip: "10.0.0.2", ts: 1 } };
const probe = (t, o) => M.evaluate([vp(U1, "up", "Work")], st, ctx(Object.assign({ autoUuids: [U1], health: bad, info: old }, o)), t);
st = fresh();
eq([probe(100000).reconnect, probe(103000).reconnect, probe(106000).reconnect], ["", "", U1], "reconnect after 3 bad probes in a row");
eq(probe(107000).reconnect, "", "counter restarts after a reconnect");
st = fresh(); probe(100000); probe(103000); probe(106000);
st = fresh(); probe(100000); probe(103000);
eq(probe(106000, { health: { [U1]: "ok" } }).reconnect, "", "an ok probe resets the count");
eq(probe(109000).reconnect, "", "...and it starts again from one");
st = fresh();
for (let t = 100000; t < 112000; t += 3000) probe(t, { health: { [U1]: "unknown" } });
eq(probe(112000, { health: { [U1]: "unknown" } }).reconnect, "", "unknown is never a reason to restart");
st = fresh();
for (let t = 100000; t < 112000; t += 3000) probe(t, { autoUuids: [] });
eq(probe(112000, { autoUuids: [] }).reconnect, "", "not marked auto: no restart");
st = fresh();
for (let t = 100000; t < 112000; t += 3000) probe(t, { info: { [U1]: { ip: "x", ts: 99 } } });
eq(probe(112000, { info: { [U1]: { ip: "x", ts: 99 } } }).reconnect, "", "first 30 s after connecting are ignored");
st = fresh(); probe(100000); probe(103000);
eq(probe(106000, { actionRunning: true }).reconnect, "", "no restart while an action runs");
st = fresh(); probe(100000); probe(103000);
eq(probe(106000, { netUp: false }).reconnect, "", "no restart without network");
r = M.parse(`${U1}:A:vpn\n---\n${U1}:activated\nNET:1\nHEALTH:${U1}:bad\nHEALTH:${U2}\n`);
eq([r.health[U1], r.health[U2]], ["bad", "unknown"], "HEALTH parsed, short line tolerated");

// ---- rtt in HEALTH ----
r = M.parse(`${U1}:A:vpn\n---\n${U1}:activated\nHEALTH:${U1}:ok:12.4\nHEALTH:${U2}:bad:\nHEALTH:${U3}:ok:abc\n`);
eq([r.health[U1], r.rtt[U1]], ["ok", 12.4], "HEALTH carries the rtt");
eq([r.rtt[U2], r.rtt[U3]], [undefined, undefined], "no rtt when bad or not a number");

// ---- latency history ----
const NOW = Date.UTC(2026, 11, 19, 14, 42, 20);
let h = M.newHistory();
for (let t = NOW - 3600000; t < NOW; t += 3000) M.histAdd(h, U1, t, 10 + (t / 3000) % 5);
M.histAdd(h, U1, NOW, -1);
M.histRestart(h, U1, NOW - 1500000);
let sr = M.histSeries(h, U1, "1h", NOW);
eq(sr.points.length, 60, "1 h = 60 one-minute points");
eq([sr.restarts, sr.points.filter(p => p.restart).length], [1, 1], "one restart, one marker");
let hl = M.newHistory();
M.histAdd(hl, U1, NOW - 30000, -1);
let sl = M.histSeries(hl, U1, "1h", NOW);
eq(sl.points.filter(p => p.lost).length, 1, "a slot with only unanswered probes is lost");
eq(sl.points.filter(p => !p.none).length, 1, "other slots stay empty (gap, not fault)");
eq(sr.points[59].lost, false, "a slot with answers and one miss is not lost");
eq(sr.lostPct > 0 && sr.lostPct < 1, true, "lost percentage counts the unanswered probe");
eq(sr.vmax % 10, 0, "vmax rounded up to 10");
eq(sr.vmax >= 20 && sr.vmax <= 30, true, "vmax is 1.5 x p95, rounded up");
let s15 = M.histSeries(h, U1, "15m", NOW);
eq(s15.points.length, 100, "15 min = 100 points of 9 s");
eq(s15.restarts, 0, "the restart is older than 15 min");
eq(M.histSeries(h, U1, "24h", NOW).points.length, 96, "24 h = 96 points of 15 min");
eq(M.histSeries(M.newHistory(), U1, "1h", NOW).points.every(p => p.none), true, "no data: every slot is a gap, not a fault");
eq(M.histSeries(M.newHistory(), U1, "1h", NOW).vmax, 30, "no data: default scale");
let w1 = M.histSeries(h, U1, "1h", NOW), w2 = M.histSeries(h, U1, "1h", NOW + 30000), w3 = M.histSeries(h, U1, "1h", NOW + 60000);
eq([w1.startMs % 60000, w3.startMs - w1.startMs], [0, 60000], "window start moves a whole slot at a time");
eq(w2.startMs, w1.startMs, "inside one slot the window does not move");
eq(M.histRecent(h, U1, 5).length, 5, "histRecent returns n samples");
// round trip and hygiene
let txt = M.histSerialize(h), h2 = M.newHistory();
M.histLoad(h2, txt, NOW);
eq(JSON.stringify(M.histSeries(h2, U1, "1h", NOW).points.map(p => p.v)), JSON.stringify(sr.points.map(p => p.v)), "save then load gives the same chart");
h2 = M.newHistory();
M.histLoad(h2, "garbage\nnot-a-uuid 1 2 3 4 5 6\n" + U1 + " 99999999999 1 1 1 0 0\n" + U1 + " -5 1 1 1 0 0\n" + U1 + " 1 x 1 1 0 0\n", NOW);
eq(Object.keys(h2.buckets).length, 0, "bad, future, negative and non-numeric lines are dropped");
h = M.newHistory();
for (let i = 0; i < 1600; i++) M.histAdd(h, U1, NOW - (1600 - i) * 60000, 10);
eq(Object.keys(h.buckets[U1]).length <= 1440, true, "buckets are capped at 24 h");
h = M.newHistory();
for (let i = 0; i < 400; i++) M.histAdd(h, U1, NOW - 3000 * (400 - i), 10);
eq(h.recent[U1].length <= 301, true, "recent samples are capped at 15 min");

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
