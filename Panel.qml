import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

// VPN manager for the bar. Lists every VPN / WireGuard connection that
// NetworkManager knows about. Everything is addressed by UUID, because
// NetworkManager happily allows several connections with the same name.
//
//   bar icon, left click  : open the list
//   bar icon, right click : quick toggle (the VPN that is up, else the preferred one)
//   row: gear   : saved username / password, split tunnel, delete
//   row: key    : connect in a terminal and ask for password / OTP
//   row: trash  : delete (asks to confirm)
//   header: +   : import a .ovpn / .conf file
Panel {
  id: root
  moduleName: "io.github.andriar.conduit-vpn"
  ipcTarget: "io.github.andriar.conduit-vpn"

  // Optional: which VPN the right-click shortcut should use when none is up.
  readonly property string preferredName: String(setting("connectionName", ""))
  readonly property int refreshSec: Math.max(1, Number(setting("refreshIntervalSec", 3)))

  // [{ uuid, name, type, state: "up" | "connecting" | "down", dupe: bool }]
  property var vpns: []
  // False until the first list has been read, so "no VPNs" is never claimed too early.
  property bool loaded: false
  // The last read failed. What was listed before stays on screen.
  property bool unreadable: false
  property string busyUuid: ""
  // The keyboard cursor follows a VPN, not a position: rows move when one connects.
  property string cursorUuid: ""
  property bool cursorActive: false
  // The VPN last seen connected, offered again while nothing is.
  property string lastUpUuid: ""

  // "list" | "detail" | "config" | "add" | "otp"
  property string view: "list"
  // Latency history (see Model.hist*), the VPN shown in the detail view and its time range.
  property var hist: Model.newHistory()
  property var rtt: ({})
  property int histTick: 0
  property string detailUuid: ""
  property string detailName: ""
  property string range: "1h"
  property var histSaveQueue: []
  property double histSavedAt: 0
  property string configUuid: ""
  property string configName: ""
  property bool splitTunnel: true
  property bool hasSavedPassword: false
  property bool configLoading: false
  property bool configSaving: false
  property bool confirmDelete: false

  // "Save & Connect": connect (or reconnect) once the settings are saved.
  property bool connectAfterSave: false

  property bool importing: false
  property string statusText: ""
  property bool statusError: false
  property string statusUuid: ""

  // Reopen the popup on a given view (the file dialog closes it).
  property string pendingView: ""
  property string pendingUuid: ""
  property string pendingName: ""
  property string pendingLoad: ""
  property int loadTries: 0

  // Automation: VPNs that should connect by themselves (kept in a small state file),
  // plus what is needed to notice a dropped connection or a user-made disconnect.
  property var autoUuids: []
  property bool autoSaveDirty: false
  property var prevState: ({})
  property var manualDown: ({})
  property var autoTried: ({})
  property var autoFailed: ({})
  property var autoFails: ({})
  property bool actionAuto: false
  property bool netUp: false
  property var info: ({})          // uuid -> { ip, ts } for connected VPNs
  property var health: ({})        // uuid -> "ok" | "bad" | "unknown": does the tunnel carry traffic
  property var badProbes: ({})
  property double nowMs: 0

  // Extra settings in the settings view.
  property bool useVpnDns: true
  // What the profile held when the settings opened: only what the user changed is written back.
  property string loadedUser: ""
  property bool loadedSplit: true
  property bool loadedDns: true
  property bool autoConnect: false
  property string otpUuid: ""
  property string otpName: ""

  readonly property Item importFieldItem: panel.loadedContent ? panel.loadedContent.importField : null
  readonly property Item userFieldItem: panel.loadedContent ? panel.loadedContent.userField : null
  readonly property Item passFieldItem: panel.loadedContent ? panel.loadedContent.passField : null
  readonly property Item nameFieldItem: panel.loadedContent ? panel.loadedContent.nameField : null
  readonly property Item otpFieldItem: panel.loadedContent ? panel.loadedContent.otpField : null

  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property color urgent: bar ? bar.urgent : Commons.Color.urgent
  readonly property color dim: Qt.tint(Commons.Color.background, Qt.alpha(foreground, 0.65))
  // Words are set in a sans; addresses and measurements keep the bar's monospace.
  readonly property string fontFamily: "Adwaita Sans"
  readonly property string monoFamily: bar ? bar.fontFamily : Style.font.family

  // Connected and connecting VPNs lead the list view; the rest follow. The keyboard walks the same order.
  readonly property var live: vpns.filter(function(v) { return v.state !== "down" })
  // With nothing connected, the VPN most likely wanted comes first.
  readonly property var idle: {
    var first = live.length === 0 && suggested ? suggested.uuid : ""
    var off = vpns.filter(function(v) { return v.state === "down" })
    return off.filter(function(v) { return v.uuid === first }).concat(off.filter(function(v) { return v.uuid !== first }))
  }
  readonly property var order: live.concat(idle)
  readonly property var suggested: vpnOf(lastUpUuid) || vpns.filter(function(v) { return v.name === preferredName })[0] || (vpns.length === 1 ? vpns[0] : null)

  readonly property var upNames: {
    var names = []
    for (var i = 0; i < vpns.length; i++) if (vpns[i].state === "up") names.push(vpns[i].name)
    return names
  }
  readonly property bool anyUp: upNames.length > 0
  readonly property bool anyConnecting: {
    for (var i = 0; i < vpns.length; i++) if (vpns[i].state === "connecting") return true
    return false
  }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  // Strings live in i18n/<language>.json and follow Setup > Language.
  readonly property string scriptsDir: String(Qt.resolvedUrl("scripts")).replace(/^file:\/\//, "")
  readonly property string i18nDir: String(Qt.resolvedUrl("i18n")).replace(/^qs:\/\//, "")
  Commons.Translations { id: strings; directory: root.i18nDir }

  // ---- data ----------------------------------------------------------------

  function refresh() {
    if (!listProc.running) listProc.running = true
  }

  // Parsing and the notify command live in Model.js (unit-tested with node).
  function parse(text) {
    var r = Model.parse(text)
    root.info = r.info
    root.health = r.health
    root.rtt = r.rtt
    root.netUp = r.netUp
    root.nowMs = Date.now()
    root.vpns = r.vpns
    root.loaded = true
    for (var k = 0; k < r.vpns.length; k++) if (r.vpns[k].state === "up") { root.lastUpUuid = r.vpns[k].uuid; break }
    root.recordSamples(r.vpns)
    root.evaluate(r.vpns)
  }

  // One latency sample per connected VPN per refresh. A probe with no answer is stored as lost.
  function recordSamples(list) {
    var now = Date.now(), any = false
    for (var i = 0; i < list.length; i++) {
      var v = list[i]
      if (v.state !== "up") continue
      var h = root.health[v.uuid]
      if (h === "bad") { Model.histAdd(root.hist, v.uuid, now, -1); any = true }
      else if (h === "ok" && root.rtt[v.uuid] !== undefined) { Model.histAdd(root.hist, v.uuid, now, root.rtt[v.uuid]); any = true }
    }
    if (any) root.histTick++
    if (root.hist.dirty && now - root.histSavedAt > 60000) saveHistory()
  }

  function saveHistory() {
    root.histSavedAt = Date.now()
    root.hist.dirty = false
    var q = []
    for (var u in root.hist.buckets) q.push(u)
    root.histSaveQueue = q
    nextHistorySave()
  }

  function nextHistorySave() {
    if (histSaveProc.running || root.histSaveQueue.length === 0) return
    var q = root.histSaveQueue.slice()
    var u = q.shift()
    root.histSaveQueue = q
    histSaveProc.environment = { "HIST_UUID": u, "HIST_TEXT": Model.histSerialize(root.hist, u) }
    histSaveProc.running = true
  }

  // ---- detail view ---------------------------------------------------------

  function openDetail(uuid, name) {
    if (!uuid) return
    root.detailUuid = uuid
    root.detailName = name
    root.view = "detail"
  }

  function closeDetail() {
    root.view = "list"
    Qt.callLater(function() { if (panel.loadedContent) panel.loadedContent.forceActiveFocus() })
  }

  function vpnOf(uuid) {
    for (var i = 0; i < vpns.length; i++) if (vpns[i].uuid === uuid) return vpns[i]
    return null
  }

  // "up" | "connecting" | "down" | "fault": a tunnel that is up but passes no traffic is a fault.
  function ledState(v) {
    if (!v) return "down"
    if (v.state === "up") return root.health[v.uuid] === "bad" ? "fault" : "up"
    return v.state === "connecting" ? "connecting" : "down"
  }

  function clockLabel(ms) {
    return Qt.locale(Commons.I18n.formatLocale).toString(new Date(ms), "HH:mm")
  }

  function notify(summary, body, critical) {
    Quickshell.execDetached(Model.notifyCommand(summary, body, critical))
  }

  function isAuto(uuid) {
    return root.autoUuids.indexOf(uuid) >= 0
  }

  function setAuto(uuid, on) {
    var list = root.autoUuids.filter(function(u) { return u !== uuid })
    if (on) list.push(uuid)
    root.autoUuids = list
    if (autoSaveProc.running) {
      root.autoSaveDirty = true
    } else {
      autoSaveProc.environment = { "AUTO_LIST": list.join("\n") }
      autoSaveProc.running = true
    }
  }

  // Runs after every refresh: tells the user when a VPN dropped by itself, and
  // connects VPNs marked "sambung otomatis" once the network is up. A VPN the
  // user switched off stays off, and a failed login is not retried in a loop.
  function evaluate(list) {
    var st = { prevState: root.prevState, manualDown: root.manualDown, autoFailed: root.autoFailed,
               autoFails: root.autoFails, autoTried: root.autoTried, badProbes: root.badProbes }
    var r = Model.evaluate(list, st,
      { autoUuids: root.autoUuids, busyUuid: root.busyUuid, netUp: root.netUp, actionRunning: actionProc.running,
        health: root.health, info: root.info },
      Date.now())
    for (var i = 0; i < r.drops.length; i++) {
      root.notify(strings.t("drop.title"),
        (r.drops[i].auto ? strings.t("drop.bodyAuto") : strings.t("drop.body")).arg(r.drops[i].name), true)
    }
    if (r.connect !== "") root.runAction(r.connect, "up", true, "")
    // Connected on paper but nothing passes: restart it, as the user would by toggling it off and on.
    if (r.reconnect !== "") {
      root.notify(strings.t("stale.title"), strings.t("stale.body").arg(root.nameOf(r.reconnect)), false)
      root.runAction(r.reconnect, "reconnect", true, "")
    }
  }

  // "11 min", "1 h 05 m", "2 d 3 h" since the VPN came up (wording from the catalog).
  function uptimeText(uuid) {
    var inf = root.info[uuid]
    if (!inf || !inf.ts) return ""
    var s = Math.max(0, Math.floor(root.nowMs / 1000) - inf.ts)
    if (s < 60) return strings.t("time.justNow")
    var m = Math.floor(s / 60)
    if (m < 60) return strings.t("time.minutes").arg(m)
    var h = Math.floor(m / 60)
    m = m % 60
    if (h < 24) return strings.t("time.hoursMinutes").arg(h).arg((m < 10 ? "0" : "") + m)
    return strings.t("time.daysHours").arg(Math.floor(h / 24)).arg(h % 24)
  }

  function nameOf(uuid) {
    for (var i = 0; i < vpns.length; i++) if (vpns[i].uuid === uuid) return vpns[i].name
    return uuid
  }

  function stateLabel(state) {
    if (state === "up") return strings.t("state.connected")
    if (state === "connecting") return strings.t("state.connecting")
    return strings.t("state.disconnected")
  }

  function typeLabel(type) {
    return type === "wireguard" ? "WireGuard" : "OpenVPN"
  }

  // `uuid`: the VPN it is about, so the message can lead to its settings.
  function setStatus(text, isError, uuid) {
    root.statusUuid = uuid || ""
    root.statusText = text
    root.statusError = isError
  }

  // ---- connect / disconnect ------------------------------------------------

  // act: "up" | "down" | "reconnect" (down, then up again). `secret` is a
  // one-time password / OTP for this connection only; it is never stored.
  function runAction(uuid, act, isAuto, secret) {
    if (actionProc.running || !uuid) return
    root.actionAuto = isAuto === true
    if (!root.actionAuto) {
      root.autoFailed[uuid] = false
      root.autoFails[uuid] = 0
      root.manualDown[uuid] = act === "down"
    }
    root.busyUuid = uuid
    if (act === "reconnect") Model.histRestart(root.hist, uuid, Date.now())
    setStatus("", false)
    actionProc.environment = { "VPN_UUID": uuid, "VPN_ACT": act, "VPN_SECRET": secret || "" }
    actionProc.running = true
  }

  function toggleVpn(uuid, state) {
    runAction(uuid, state === "down" ? "up" : "down", false, "")
  }

  function stateOf(uuid) {
    for (var i = 0; i < vpns.length; i++) if (vpns[i].uuid === uuid) return vpns[i].state
    return "down"
  }

  // ---- one-time password / OTP ---------------------------------------------

  function openOtp(uuid, name) {
    root.otpUuid = uuid
    root.otpName = name
    setStatus("", false)
    root.view = "otp"
    if (otpFieldItem) otpFieldItem.text = ""
    Qt.callLater(function() { if (root.otpFieldItem) root.otpFieldItem.forceActiveFocus() })
  }

  function connectOtp() {
    if (!otpFieldItem) return
    var secret = otpFieldItem.text
    if (secret === "") {
      setStatus(strings.t("status.enterSecret"), true)
      return
    }
    otpFieldItem.text = ""
    var uuid = root.otpUuid
    closeConfig()
    runAction(uuid, "up", false, secret)
  }

  function quickToggle() {
    if (vpns.length === 0) { root.open(); return }
    for (var i = 0; i < vpns.length; i++)
      if (vpns[i].state !== "down") { toggleVpn(vpns[i].uuid, vpns[i].state); return }
    for (var j = 0; j < vpns.length; j++)
      if (vpns[j].name === preferredName) { toggleVpn(vpns[j].uuid, vpns[j].state); return }
    if (vpns.length === 1) toggleVpn(vpns[0].uuid, vpns[0].state)
    else root.open()
  }

  function cursorIndex() {
    for (var i = 0; i < order.length; i++) if (order[i].uuid === cursorUuid) return i
    return -1
  }

  function moveCursor(dy) {
    if (order.length === 0) return
    var i = cursorIndex()
    if (!cursorActive || i < 0) { cursorActive = true; cursorUuid = order[Math.max(0, i)].uuid; return }
    cursorUuid = order[Math.max(0, Math.min(order.length - 1, i + dy))].uuid
  }

  function activateCursor() {
    var v = vpnOf(cursorUuid)
    if (v) toggleVpn(v.uuid, v.state)
  }

  // Latency of one VPN over the last hour, for the list view.
  function seriesOf(uuid) { return Model.histSeries(root.hist, uuid, "1h", root.nowMs) }
  function answered(series) { return series.points.filter(function(p) { return !p.none && !p.lost }).length }
  function rttText(uuid) {
    var ms = root.rtt[uuid]
    return root.health[uuid] !== "bad" && ms !== undefined ? String(Math.min(999, Math.round(ms))) : "-"
  }

  // ---- settings view -------------------------------------------------------

  function openConfig(uuid, name) {
    if (!uuid) return
    root.configUuid = uuid
    root.configName = name
    root.hasSavedPassword = false
    root.splitTunnel = true
    root.useVpnDns = true
    root.autoConnect = root.isAuto(uuid)
    root.configLoading = true
    root.loadedUser = ""
    root.loadedSplit = true
    root.loadedDns = true
    root.confirmDelete = false
    root.view = "config"
    root.pendingLoad = uuid
    root.loadTries = 0
    tryLoad()
  }

  // The popup builds its content lazily, so right after a reopen the text fields
  // may not exist yet: wait for them before reading the saved settings.
  function tryLoad() {
    if (root.pendingLoad === "") return
    if (!userFieldItem || !passFieldItem || !nameFieldItem) {
      if (root.loadTries++ < 30) loadWait.restart()
      return
    }
    var uuid = root.pendingLoad
    root.pendingLoad = ""
    nameFieldItem.text = root.configName
    userFieldItem.text = ""
    passFieldItem.text = ""
    loadProc.command = ["bash", root.scriptsDir + "/vpn-load.sh", uuid]
    loadProc.running = true
    focusForm()
  }

  // WireGuard has no login fields, so its form starts at the name.
  function focusForm() {
    var v = vpnOf(root.configUuid)
    if (v && v.type === "wireguard") nameFieldItem.forceActiveFocus()
    else userFieldItem.forceActiveFocus()
  }

  function closeConfig() {
    root.view = "list"
    root.confirmDelete = false
    if (passFieldItem) passFieldItem.text = ""
    Qt.callLater(function() { if (panel.loadedContent) panel.loadedContent.forceActiveFocus() })
  }

  function saveConfig(connectAfter) {
    if (saveProc.running || !userFieldItem || !passFieldItem || !nameFieldItem) return
    var pass = String(passFieldItem.text)
    // nmcli's secret syntax is comma separated with no way to escape a comma, and the settings
    // editor trims spaces at both ends: refuse what would be stored wrongly instead of saving it.
    if (pass.indexOf(",") >= 0 || pass.indexOf("\n") >= 0 || pass !== pass.trim()) {
      root.notify("VPN", strings.t("save.passwordInvalid"), true)
      return
    }
    root.connectAfterSave = connectAfter === true
    root.configSaving = true
    var newName = String(nameFieldItem.text).trim()
    root.setAuto(root.configUuid, root.autoConnect)
    // Passed through the environment so nothing needs shell quoting.
    saveProc.environment = {
      "VPN_UUID": root.configUuid,
      "VPN_NEWNAME": newName !== root.configName ? newName : "",
      "VPN_IGNDNS": root.useVpnDns ? "no" : "yes",
      "VPN_USER": userFieldItem.text,
      "VPN_PASS": pass,
      "VPN_SPLIT": root.splitTunnel ? "yes" : "no",
      "VPN_USER_CHANGED": userFieldItem.text !== root.loadedUser ? "1" : "",
      "VPN_SPLIT_CHANGED": root.splitTunnel !== root.loadedSplit ? "1" : "",
      "VPN_DNS_CHANGED": root.useVpnDns !== root.loadedDns ? "1" : ""
    }
    saveProc.running = true
  }

  // ---- add -----------------------------------------------------------------

  function openAdd(keepStatus) {
    if (keepStatus !== true) setStatus("", false)
    root.view = "add"
    if (importFieldItem) importFieldItem.text = ""
    Qt.callLater(function() { if (root.importFieldItem) root.importFieldItem.forceActiveFocus() })
  }

  // The file dialog takes focus, which closes this popup. So picking a file
  // imports it right away, and the popup reopens on the new VPN's settings.
  function pickFile() {
    if (pickProc.running || importProc.running) return
    pickProc.running = true
  }

  function importVpn() {
    if (!importFieldItem) return
    var path = String(importFieldItem.text).trim()
    if (path === "") {
      setStatus(strings.t("status.enterPath"), true)
      return
    }
    importFile(path)
  }

  function importFile(path) {
    if (importProc.running) return
    if (path.indexOf("~/") === 0) path = Quickshell.env("HOME") + path.substring(1)
    setStatus(strings.t("status.importing").arg(path), false)
    root.importing = true
    importProc.environment = { "VPN_FILE": path }
    importProc.running = true
  }

  // ---- delete --------------------------------------------------------------

  function deleteVpn(uuid, name) {
    if (deleteProc.running || !uuid) return
    root.configName = name
    deleteProc.environment = { "VPN_UUID": uuid }
    deleteProc.running = true
  }

  function deleteFromConfig() {
    if (!root.confirmDelete) { root.confirmDelete = true; return }
    deleteVpn(root.configUuid, root.configName)
  }

  // ---- reopen on a view (after the file dialog) ----------------------------

  function resumeAt(targetView, uuid, name) {
    root.pendingView = targetView
    root.pendingUuid = uuid
    root.pendingName = name
    if (root.opened) applyPending()
    else root.open()
  }

  function applyPending() {
    var targetView = root.pendingView
    var uuid = root.pendingUuid
    var name = root.pendingName
    root.pendingView = ""
    root.pendingUuid = ""
    root.pendingName = ""
    if (targetView === "config") openConfig(uuid, name)
    else if (targetView === "add") openAdd(true)
    else if (targetView === "list") closeConfig()
  }

  onOpenedChanged: if (opened) {
    cursorActive = false
    cursorUuid = ""
    view = "list"
    refresh()
    if (pendingView !== "") resumeTimer.restart()
    else {
      setStatus("", false)
      Qt.callLater(function() { if (panel.loadedContent) panel.loadedContent.forceActiveFocus() })
    }
  }

  Timer {
    id: resumeTimer
    interval: 150
    onTriggered: root.applyPending()
  }

  Timer {
    id: loadWait
    interval: 100
    onTriggered: root.tryLoad()
  }

  // ---- processes -----------------------------------------------------------

  Process {
    id: listProc
    command: ["bash", root.scriptsDir + "/vpn-list.sh"]
    stdout: StdioCollector {
      id: listOut
      waitForEnd: true
    }
    onExited: function(exitCode) {
      // Let the collector finish before reading it.
      Qt.callLater(function() {
        root.unreadable = exitCode !== 0
        if (root.unreadable) root.loaded = true
        else root.parse(listOut.text)
      })
    }
  }

  Process {
    id: actionProc
    // On failure it also looks for the server rejecting the login (see scripts/vpn-action.sh).
    command: ["bash", root.scriptsDir + "/vpn-action.sh"]
    stdout: StdioCollector {
      id: actionOut
      waitForEnd: true
    }
    onExited: function(exitCode) {
      var uuid = root.busyUuid
      root.busyUuid = ""
      if (exitCode !== 0) {
        var out = String(actionOut.text).trim()
        var msg
        if (out === "AUTH_FAILED")
          msg = strings.t("err.authFailed").arg(root.nameOf(uuid))
        else if (out.indexOf("No valid secrets") >= 0)
          msg = strings.t("err.noSecret").arg(root.nameOf(uuid))
        else
          msg = strings.t("err.generic").arg(root.nameOf(uuid)).arg(out !== "" ? out.split("\n").pop().substring(0, 160) : strings.t("err.code").arg(exitCode))
        if (root.actionAuto) {
          // A rejected login is never retried (it would only fail again, and could lock the account).
          // Any other failure (no network yet after a resume, DNS not ready) is retried every 30 s,
          // up to five times in a row, so a VPN you rely on does not stay off after one bad attempt.
          var credential = out === "AUTH_FAILED" || out.indexOf("No valid secrets") >= 0
          root.autoFails[uuid] = (root.autoFails[uuid] || 0) + 1
          if (credential || root.autoFails[uuid] >= 5) root.autoFailed[uuid] = true
          msg = strings.t("err.autoPrefix").arg(msg)
        }
        root.setStatus(msg, true, uuid)
        // Automatic retries stay quiet until the last one, so a flaky network does not bury you in notifications.
        if (!root.actionAuto || root.autoFailed[uuid]) root.notify("VPN", msg, true)
      }
      root.refresh()
    }
  }

  Process {
    id: loadProc
    stdout: StdioCollector {
      id: loadOut
      waitForEnd: true
    }
    onExited: function(exitCode) {
      var r = {}
      String(loadOut.text).split("\n").forEach(function(l) {
        var i = l.indexOf("=")
        if (i > 0) r[l.substring(0, i)] = l.substring(i + 1)
      })
      if (root.view !== "config" || !root.configLoading) return
      if (r.UUID !== root.configUuid) {
        // Answer for a VPN opened earlier (the user moved on quickly): ask again for the current one.
        root.pendingLoad = root.configUuid
        root.tryLoad()
        return
      }
      var never = (r.NEVER || "").trim()
      if (loadOut.text.indexOf("END") < 0 || (never !== "yes" && never !== "no")) {
        // Never open the form on guessed values: a Save would write them back.
        root.notify("VPN", strings.t("cfg.loadFailed").arg(root.configName), true)
        root.closeConfig()
        return
      }
      root.loadedUser = r.USER || ""
      root.loadedSplit = never === "yes"
      root.loadedDns = (r.DNS || "").trim() !== "yes"
      if (root.userFieldItem) root.userFieldItem.text = root.loadedUser
      root.splitTunnel = root.loadedSplit
      root.useVpnDns = root.loadedDns
      root.hasSavedPassword = (r.PASS || "").trim() === "saved"
      root.configLoading = false
      // The form is disabled while it loads, and an imported VPN's type is known only now.
      if (!root.nameFieldItem.activeFocus || root.nameFieldItem.text === root.configName) root.focusForm()
    }
  }

  Process {
    id: saveProc
    command: ["bash", root.scriptsDir + "/vpn-save.sh"]
    onExited: function(exitCode) {
      root.configSaving = false
      if (root.passFieldItem) root.passFieldItem.text = ""
      if (exitCode === 0) {
        var uuid = root.configUuid
        root.closeConfig()
        if (root.connectAfterSave) {
          // Already up: reconnect so the new login is used.
          root.runAction(uuid, root.stateOf(uuid) === "down" ? "up" : "reconnect")
        } else {
          root.notify("VPN", strings.t("save.done").arg(root.configName), false)
        }
      } else {
        root.notify("VPN", strings.t("save.failed").arg(root.configName), true)
      }
      root.refresh()
    }
  }

  // Which VPNs connect automatically is kept outside NetworkManager, in a
  // small state file (NetworkManager does not auto-start VPNs by itself).
  Process {
    id: autoLoadProc
    command: ["bash", "-c", "cat \"${XDG_STATE_HOME:-$HOME/.local/state}/omarchy-conduit/autoconnect\" 2>/dev/null"]
    stdout: StdioCollector {
      onStreamFinished: {
        root.autoUuids = String(text).split("\n").map(function(s) { return s.trim() })
          .filter(function(s) { return s !== "" })
      }
    }
  }

  Process {
    id: autoSaveProc
    command: ["bash", root.scriptsDir + "/vpn-auto-save.sh"]
    // A toggle made while a save is still running is saved right after it, not dropped.
    onExited: {
      if (root.autoSaveDirty) {
        root.autoSaveDirty = false
        autoSaveProc.environment = { "AUTO_LIST": root.autoUuids.join("\n") }
        autoSaveProc.running = true
      }
    }
  }

  Process {
    id: histLoadProc
    command: ["bash", root.scriptsDir + "/vpn-history-load.sh"]
    stdout: StdioCollector {
      onStreamFinished: {
        Model.histLoad(root.hist, text, Date.now())
        root.histTick++
      }
    }
  }

  Process {
    id: histSaveProc
    command: ["bash", root.scriptsDir + "/vpn-history-save.sh"]
    onExited: root.nextHistorySave()
  }

  Component.onCompleted: { autoLoadProc.running = true; histLoadProc.running = true }

  Process {
    id: pickProc
    command: [
      "zenity", "--file-selection", "--title=" + strings.t("pick.title"),
      "--file-filter=" + strings.t("pick.filterVpn") + " | *.ovpn *.conf", "--file-filter=" + strings.t("pick.filterAll") + " | *",
      "--filename=" + Quickshell.env("HOME") + "/Downloads/"
    ]
    stdout: StdioCollector {
      onStreamFinished: {
        var path = String(text).trim()
        if (path !== "") root.importFile(path)
        else root.resumeAt("add", "", "")   // dialog cancelled
      }
    }
  }

  Process {
    id: importProc
    // .conf is taken as WireGuard, anything else (.ovpn) as OpenVPN. A new VPN
    // gets a unique name (NAME-2, NAME-3, ...) and starts as split tunnel.
    // Output on success: line 1 = uuid, line 2 = final name.
    command: ["bash", root.scriptsDir + "/vpn-import.sh"]
    stdout: StdioCollector {
      id: importOut
      waitForEnd: true
    }
    stderr: StdioCollector {
      id: importErr
      waitForEnd: true
    }
    onExited: function(exitCode) {
      root.importing = false
      if (exitCode === 0) {
        var lines = String(importOut.text).trim().split("\n")
        var uuid = lines[0] || ""
        var name = lines[1] || uuid
        root.setStatus("", false)
        root.refresh()
        root.notify("VPN", strings.t("import.added").arg(name), false)
        root.resumeAt("config", uuid, name)
      } else {
        var msg = String(importErr.text).trim()
        root.setStatus(strings.t("import.failedStatus").arg(msg !== "" ? msg.substring(0, 220) : strings.t("err.code").arg(exitCode)), true)
        root.notify("VPN", strings.t("import.failedNotice").arg(msg.substring(0, 200)), true)
        // Back to the add view (keeping the error) so the problem stays visible.
        root.resumeAt("add", "", "")
      }
    }
  }

  Process {
    id: deleteProc
    command: ["bash", "-c", "nmcli connection delete uuid \"$VPN_UUID\""]
    onExited: function(exitCode) {
      root.confirmDelete = false
      if (exitCode === 0) {
        root.notify("VPN", strings.t("delete.done").arg(root.configName), false)
        if (root.isAuto(root.configUuid)) root.setAuto(root.configUuid, false)
        if (root.view === "config") root.closeConfig()
      } else {
        root.notify("VPN", strings.t("delete.failed").arg(root.configName), true)
      }
      root.refresh()
    }
  }

  Timer {
    interval: root.refreshSec * 1000
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: root.refresh()
  }

  // ---- bar icon ------------------------------------------------------------

  ConduitBarIcon {
    id: button
    anchors.fill: parent
    bar: root.bar
    icon: root.anyUp ? "shield-on" : "shield-off"
    active: root.anyUp
    activeColor: root.foreground
    opacity: root.busyUuid !== "" || root.anyConnecting ? 0.5 : (root.anyUp ? 1.0 : 0.7)
    tooltipText: root.anyUp
      ? strings.t("bar.up").arg(root.upNames.join(", "))
      : (root.anyConnecting ? strings.t("bar.connecting") : strings.t("bar.down"))
    onPressed: function(buttonCode) {
      if (buttonCode === Qt.RightButton) root.quickToggle()
      else root.toggle()
    }
  }

  // ---- popup ---------------------------------------------------------------

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: panel.loadedContent
    padding: Style.space(15)
    contentWidth: panel.fittedContentWidth(Style.space(351))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight, Style.space(552))

    content: PanelKeyCatcher {
      id: keyCatcher
      property alias userField: userRow.field
      property alias passField: passRow.field
      property alias importField: importRow.field
      property alias nameField: nameRow.field
      property alias otpField: otpRow.field
      implicitHeight: column.implicitHeight
      anchors.fill: parent
      // The text fields own the keyboard while the settings / add view is open.
      blocked: root.view !== "list" && root.view !== "detail"
      onMoveRequested: function(dx, dy) {
        if (root.view === "detail") { if (dx < 0) root.closeDetail(); return }
        if (root.view !== "list") return
        if (blank.needed) { blank.actionFocused = true; return }
        // Right opens the details of the selected VPN.
        if (dx > 0 && root.cursorActive) { var v = root.vpnOf(root.cursorUuid); if (v) root.openDetail(v.uuid, v.name); return }
        root.moveCursor(dy)
      }
      onActivateRequested: {
        if (root.view !== "list") return
        if (blank.needed) blank.activate()
        else if (root.cursorActive) root.activateCursor()
      }
      onCloseRequested: { if (root.view === "detail") root.closeDetail(); else root.close() }
      onTabRequested: function(direction) { root.switchPanel(direction) }

      Column {
        id: column
        width: parent.width
        spacing: Style.space(12)

        // A short fade when the view changes (list, add, code, settings), so the swap is not a hard cut.
        Connections {
          target: root
          function onViewChanged() { viewFade.restart() }
        }
        NumberAnimation {
          id: viewFade
          target: column
          property: "opacity"
          from: 0; to: 1
          duration: Style.duration(160)
          easing.type: Easing.OutCubic
        }

        // ================= list view =================

        ConduitHeader {
          id: listHeader
          visible: root.view === "list"
          width: parent.width
          title: "VPN"
          status: blank.needed ? "" : root.live.length === 0 ? strings.t("list.offTitle")
            : strings.t("list.count").arg(Commons.I18n.formatNumber(root.upNames.length)).arg(Commons.I18n.formatNumber(root.vpns.length))
          foreground: root.foreground
          fontFamily: root.fontFamily

          ConduitIconButton {
            icon: "plus"
            tooltipText: strings.t("tip.add")
            foreground: root.foreground
            fontFamily: root.fontFamily
            onClicked: root.openAdd()
          }
        }

        Item {
          visible: root.view === "list" && blank.needed
          width: parent.width
          height: blank.implicitHeight

          ConduitSurface { anchors.fill: parent; foreground: root.foreground }
          ConduitEmptyState {
            id: blank
            readonly property bool needed: !root.loaded || root.vpns.length === 0
            width: parent.width
            kind: !root.loaded ? "loading" : root.unreadable ? "error" : "empty"
            glyph: root.unreadable ? "!" : "0"
            glyphColor: root.unreadable ? root.urgent : root.foreground
            title: strings.t(!root.loaded ? "list.loading" : root.unreadable ? "list.errorTitle" : "list.emptyTitle")
            hint: strings.t(root.unreadable ? "list.errorHint" : "list.emptyHint")
            actionText: strings.t(root.unreadable ? "list.retry" : "list.add")
            ambient: root.opened
            foreground: root.foreground
            fontFamily: root.fontFamily
            onVisibleChanged: actionFocused = false
            onAction: root.unreadable ? root.refresh() : root.openAdd()
          }
        }

        Flickable {
          id: list
          visible: root.view === "list" && !blank.needed
          width: parent.width
          // What the header and the message below leave of the popup.
          height: Math.min(contentHeight, Style.space(522) - listHeader.height - column.spacing
            - (message.visible ? message.height + column.spacing : 0))
          contentHeight: groups.implicitHeight
          clip: true
          boundsBehavior: Flickable.StopAtBounds

          // Scroll just enough to show the row the keyboard moved to.
          function reveal(item) {
            var y = item.mapToItem(groups, 0, 0).y
            if (y < contentY) contentY = y
            else if (y + item.height > contentY + height) contentY = y + item.height - height
          }

          Column {
            id: groups
            width: list.width
            spacing: Style.space(6)

            // Every connected VPN has its own surface; the rest share one. The models are counts, not the
            // arrays, so a refresh does not rebuild the row under the pointer.
            Repeater {
              model: root.live.length

              delegate: ConduitRow {
                id: up
                required property int index
                readonly property var vpn: root.live[index] || ({ uuid: "", name: "", state: "down" })
                readonly property string led: root.ledState(vpn)
                readonly property bool fault: led === "fault"
                readonly property var inf: root.info[vpn.uuid]
                readonly property var series: { root.histTick; return root.seriesOf(vpn.uuid) }

                width: groups.width
                title: vpn.name
                mark: fault ? "alert" : led
                ambient: root.opened && root.view === "list"
                detail: vpn.state !== "up" ? strings.t("state.connecting")
                  : fault ? strings.t("list.fault")
                  : [inf && inf.ip ? inf.ip : "", root.uptimeText(vpn.uuid)].filter(function(p) { return p !== "" }).join(" · ") || strings.t("state.connected")
                wrapDetail: fault
                value: led === "up" && root.rttText(vpn.uuid) !== "-" ? root.rttText(vpn.uuid) : ""
                meta: value !== "" ? "ms" : ""
                checked: vpn.state === "up"
                busy: root.busyUuid === vpn.uuid || vpn.state === "connecting"
                selected: root.cursorActive && root.cursorUuid === vpn.uuid
                onSelectedChanged: if (selected) list.reveal(up)
                foreground: root.foreground
                signal: root.urgent
                fontFamily: root.fontFamily
                onClicked: root.openDetail(vpn.uuid, vpn.name)
                onToggled: root.toggleVpn(vpn.uuid, vpn.state)

                ConduitIconButton {
                  size: Style.space(26)
                  icon: "gear"
                  tooltipText: strings.t("tip.settings")
                  foreground: root.foreground
                  fontFamily: root.fontFamily
                  onClicked: root.openConfig(up.vpn.uuid, up.vpn.name)
                }

                // A fault offers the way out. A single healthy VPN shows its last hour.
                below: fault ? faultActions : root.live.length === 1 && led === "up" && root.answered(series) >= 2 ? lastHour : null

                Component {
                  id: lastHour
                  Item {
                    implicitHeight: Style.space(39)
                    Spark {
                      x: Style.space(12)
                      width: parent.width - Style.space(24)
                      height: Style.space(30)
                      ink: root.foreground
                      signal: root.urgent
                      // Minutes without a sample are left out, so the line shows the recent measurements unbroken.
                      points: up.series.points.filter(function(p) { return !p.none })
                      vmax: up.series.vmax
                    }
                  }
                }
                Component {
                  id: faultActions
                  Item {
                    implicitHeight: Style.space(42)
                    Row {
                      x: Style.space(41)
                      spacing: Style.space(6)
                      ConduitButton {
                        implicitHeight: Style.space(30)
                        text: strings.t("detail.reconnect")
                        primary: true
                        foreground: root.foreground
                        fontFamily: root.fontFamily
                        enabled: root.busyUuid === ""
                        onClicked: root.runAction(up.vpn.uuid, "reconnect", false, "")
                      }
                      ConduitButton {
                        implicitHeight: Style.space(30)
                        text: strings.t("list.details")
                        foreground: root.foreground
                        fontFamily: root.fontFamily
                        onClicked: root.openDetail(up.vpn.uuid, up.vpn.name)
                      }
                    }
                  }
                }
              }
            }

            Column {
              visible: root.idle.length > 0
              width: parent.width

              Repeater {
                model: root.idle.length

                delegate: ConduitRow {
                  id: row
                  required property int index
                  readonly property var vpn: root.idle[index] || ({ uuid: "", name: "", type: "", state: "down", dupe: false })

                  width: groups.width
                  first: index === 0
                  last: index === root.idle.length - 1
                  title: vpn.name
                  meta: root.busyUuid === vpn.uuid ? strings.t("state.connecting")
                    : [root.live.length === 0 && root.lastUpUuid === vpn.uuid ? strings.t("list.lastUsed") : root.typeLabel(vpn.type),
                       vpn.dupe ? vpn.uuid.substring(0, 8) : ""].filter(function(p) { return p !== "" }).join(" · ")
                  busy: root.busyUuid === vpn.uuid
                  selected: root.cursorActive && root.cursorUuid === vpn.uuid
                  onSelectedChanged: if (selected) list.reveal(row)
                  foreground: root.foreground
                  fontFamily: root.fontFamily
                  onClicked: root.openDetail(vpn.uuid, vpn.name)
                  onToggled: root.toggleVpn(vpn.uuid, vpn.state)

                  ConduitIconButton {
                    size: Style.space(26)
                    icon: "key"
                    tooltipText: strings.t("tip.otp")
                    foreground: root.foreground
                    fontFamily: root.fontFamily
                    onClicked: root.openOtp(row.vpn.uuid, row.vpn.name)
                  }
                  ConduitIconButton {
                    size: Style.space(26)
                    icon: "gear"
                    tooltipText: strings.t("tip.settings")
                    foreground: root.foreground
                    fontFamily: root.fontFamily
                    onClicked: root.openConfig(row.vpn.uuid, row.vpn.name)
                  }
                }
              }
            }
          }
        }

        // ================= detail view =================

        ConduitHeader {
          visible: root.view === "detail"
          width: parent.width
          title: root.detailName
          backText: strings.t("tip.back")
          foreground: root.foreground
          fontFamily: root.fontFamily
          onBack: root.closeDetail()

          ConduitIconButton {
            icon: "gear"
            tooltipText: strings.t("tip.settings")
            foreground: root.foreground
            fontFamily: root.fontFamily
            onClicked: root.openConfig(root.detailUuid, root.detailName)
          }
        }

        Column {
          visible: root.view === "detail"
          width: parent.width
          spacing: Style.space(6)

          Item {
            id: heroRow
            width: parent.width
            height: heroNum.implicitHeight + Style.space(30)
            readonly property var vpn: { root.vpns; return root.vpnOf(root.detailUuid) }
            readonly property string led: root.ledState(vpn)
            readonly property bool fault: led === "fault"
            readonly property var inf: root.info[root.detailUuid]

            ConduitSurface { anchors.fill: parent; foreground: root.foreground }
            ConduitDotNumeral {
              id: heroNum
              x: Style.space(12)
              anchors.verticalCenter: parent.verticalCenter
              pitch: Style.space(7)
              lit: root.foreground
              slots: Math.max(2, text.length)
              text: heroRow.led === "up" ? root.rttText(root.detailUuid) : "-"
            }
            Column {
              anchors.left: heroNum.right
              anchors.leftMargin: Style.space(15)
              anchors.right: parent.right
              anchors.rightMargin: Style.space(12)
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(3)

              Row {
                spacing: Style.space(6)
                ConduitStatusLED {
                  anchors.verticalCenter: parent.verticalCenter
                  state_: heroRow.led
                  ambient: root.opened && root.view === "detail"
                  ink: root.foreground
                  signal: root.urgent
                  size: Style.space(15)
                }
                Text {
                  textFormat: Text.PlainText
                  text: heroRow.fault ? strings.t("detail.fault") : root.stateLabel(heroRow.led)
                  color: root.foreground
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.subtitle
                  font.weight: Font.DemiBold
                }
              }
              Text {
                textFormat: Text.PlainText
                width: parent.width
                wrapMode: Text.Wrap
                text: heroRow.fault ? strings.t("detail.faultBody")
                  : heroRow.led === "up" ? [root.rttText(root.detailUuid) !== "-" ? "ms" : "", heroRow.inf && heroRow.inf.ip ? heroRow.inf.ip : "", root.uptimeText(root.detailUuid)]
                    .filter(function(p) { return p !== "" }).join(" · ")
                  : heroRow.vpn ? root.typeLabel(heroRow.vpn.type) : ""
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
              }
            }
          }

          // The range, its chart and its two totals belong together.
          Item {
            width: parent.width
            height: history.implicitHeight + Style.space(24)

            ConduitSurface { anchors.fill: parent; foreground: root.foreground }
            Column {
              id: history
              x: Style.space(12)
              y: Style.space(12)
              width: parent.width - Style.space(24)
              spacing: Style.space(12)

              ConduitSegmented {
                width: parent.width
                options: ["15m", "1h", "24h"].map(function(r) { return { value: r, label: strings.t("range." + r) } })
                value: root.range
                foreground: root.foreground
                fontFamily: root.fontFamily
                onChanged: function(v) { root.range = v; keyCatcher.forceActiveFocus() }
              }

              LatencyChart {
                id: detailChart
                width: parent.width
                height: Style.space(102)
                readonly property var s: { root.histTick; root.range; return Model.histSeries(root.hist, root.detailUuid, root.range, root.nowMs) }
                series: s
                ink: root.foreground
                fontFamily: root.monoFamily
                msUnit: "ms"
                emptyText: strings.t("chart.collecting")
                lostText: strings.t("chart.lost")
                restartText: strings.t("chart.restart")
                timeLabels: [root.clockLabel(s.startMs), root.clockLabel(s.startMs + (root.nowMs - s.startMs) / 2), strings.t("chart.now")]
              }

              Row {
                width: parent.width
                Repeater {
                  model: [
                    { key: "stat.lost", value: Commons.I18n.formatNumber(detailChart.s.lostPct, 1) + " %" },
                    { key: "stat.restarts", value: Commons.I18n.formatNumber(detailChart.s.restarts, 0) }
                  ]
                  delegate: Column {
                    required property var modelData
                    width: parent.width / 2
                    Text {
                      textFormat: Text.PlainText
                      // Nothing measured is not the same as nothing lost.
                      text: detailChart.s.samples > 0 ? modelData.value : "–"
                      color: root.foreground
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.subtitle
                      font.weight: Font.DemiBold
                    }
                    Text {
                      textFormat: Text.PlainText
                      text: strings.t(modelData.key).arg(strings.t("range." + root.range))
                      color: root.dim
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.body
                    }
                  }
                }
              }
            }
          }
        }

        ConduitButton {
          readonly property bool off: heroRow.led === "down"
          visible: root.view === "detail" && heroRow.vpn !== null
          width: parent.width
          text: strings.t(heroRow.led === "connecting" || root.busyUuid === root.detailUuid ? "state.connecting"
            : off ? "detail.connect" : heroRow.fault ? "detail.reconnectNow" : "detail.reconnect")
          primary: heroRow.fault || off
          foreground: root.foreground
          fontFamily: root.fontFamily
          enabled: root.busyUuid === "" && heroRow.led !== "connecting"
          onClicked: root.runAction(root.detailUuid, off ? "up" : "reconnect", false, "")
        }

        // ================= add view =================

        ConduitHeader {
          visible: root.view === "add"
          width: parent.width
          title: strings.t("add.title")
          backText: strings.t("tip.back")
          foreground: root.foreground
          fontFamily: root.fontFamily
          onBack: root.closeConfig()
        }

        ConduitFieldRow {
          id: importRow
          visible: root.view === "add"
          width: parent.width
          enabled: !root.importing
          label: strings.t("add.fileLabel")
          placeholderText: strings.t("add.placeholder")
          foreground: root.foreground
          fontFamily: root.fontFamily
          onAccepted: root.importVpn()
          onEscaped: root.closeConfig()
        }

        // ================= one-time password view =================

        ConduitHeader {
          visible: root.view === "otp"
          width: parent.width
          title: strings.t("otp.title").arg(root.otpName)
          backText: strings.t("tip.back")
          foreground: root.foreground
          fontFamily: root.fontFamily
          onBack: root.closeConfig()
        }

        ConduitFieldRow {
          id: otpRow
          visible: root.view === "otp"
          width: parent.width
          password: true
          label: strings.t("cfg.password")
          placeholderText: strings.t("otp.placeholder")
          foreground: root.foreground
          fontFamily: root.fontFamily
          onAccepted: root.connectOtp()
          onEscaped: root.closeConfig()
        }

        Text {
          visible: root.view === "add" || root.view === "otp"
          textFormat: Text.PlainText
          leftPadding: Style.space(3)
          width: parent.width
          wrapMode: Text.WordWrap
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
          text: strings.t(root.view === "add" ? "add.hint" : "otp.hint")
        }

        // What went wrong, under what it is about. It stays put while the list scrolls.
        ConduitMessage {
          id: message
          visible: text !== "" && root.view !== "config" && !(root.view === "list" && blank.needed)
          width: parent.width
          text: root.statusText
          error: root.statusError
          actionText: root.view === "list" && root.statusUuid !== "" && root.vpnOf(root.statusUuid) ? strings.t("tip.settings") : ""
          foreground: root.foreground
          signal: root.urgent
          fontFamily: root.fontFamily
          onAction: root.openConfig(root.statusUuid, root.nameOf(root.statusUuid))
        }

        Row {
          visible: root.view === "add"
          anchors.right: parent.right
          spacing: Style.space(6)

          ConduitButton {
            text: strings.t("add.choose")
            enabled: !root.importing
            foreground: root.foreground
            fontFamily: root.fontFamily
            onClicked: root.pickFile()
          }
          ConduitButton {
            text: root.importing ? strings.t("add.importing") : strings.t("add.import")
            primary: true
            enabled: !root.importing
            foreground: root.foreground
            fontFamily: root.fontFamily
            onClicked: root.importVpn()
          }
        }

        ConduitButton {
          visible: root.view === "otp"
          anchors.right: parent.right
          text: strings.t("otp.connect")
          primary: true
          foreground: root.foreground
          fontFamily: root.fontFamily
          onClicked: root.connectOtp()
        }

        // ================= settings view =================

        ConduitHeader {
          visible: root.view === "config"
          width: parent.width
          title: root.configName
          backText: strings.t("tip.back")
          foreground: root.foreground
          fontFamily: root.fontFamily
          onBack: root.closeConfig()
        }

        Column {
          id: settings
          visible: root.view === "config"
          width: parent.width
          spacing: Style.space(6)
          enabled: !root.configLoading && !root.configSaving
          // WireGuard has no username or password.
          readonly property bool login: { var v = root.vpnOf(root.configUuid); return !v || v.type !== "wireguard" }
          // Right after an import the type is known only once the list has been read again. The login
          // fields then go away, and the cursor with them: put it on the name.
          onLoginChanged: Qt.callLater(function() {
            if (root.view === "config" && !settings.login && !root.nameFieldItem.activeFocus) root.focusForm()
          })

          Column {
            width: parent.width

            ConduitFieldRow {
              id: nameRow
              width: parent.width
              last: !settings.login
              label: strings.t("cfg.name")
              placeholderText: strings.t("cfg.namePlaceholder")
              foreground: root.foreground
              fontFamily: root.fontFamily
              onAccepted: settings.login ? userRow.field.forceActiveFocus() : root.saveConfig(true)
              onEscaped: root.closeConfig()
            }
            ConduitFieldRow {
              id: userRow
              visible: settings.login
              width: parent.width
              first: false
              last: false
              label: strings.t("cfg.username")
              placeholderText: strings.t("cfg.usernamePlaceholder")
              foreground: root.foreground
              fontFamily: root.fontFamily
              onAccepted: passRow.field.forceActiveFocus()
              onEscaped: root.closeConfig()
            }
            ConduitFieldRow {
              id: passRow
              visible: settings.login
              width: parent.width
              first: false
              password: true
              label: strings.t("cfg.password")
              placeholderText: root.hasSavedPassword ? strings.t("cfg.passwordSaved") : strings.t("cfg.passwordPlaceholder")
              foreground: root.foreground
              fontFamily: root.fontFamily
              onAccepted: root.saveConfig(true)
              onEscaped: root.closeConfig()
            }
          }

          Column {
            width: parent.width

            ConduitToggleRow {
              surface: true
              last: false
              width: parent.width
              title: strings.t("cfg.split.title")
              subtitle: strings.t(root.splitTunnel ? "cfg.split.on" : "cfg.split.off")
              checked: root.splitTunnel
              foreground: root.foreground
              fontFamily: root.fontFamily
              onToggled: root.splitTunnel = !root.splitTunnel
            }
            ConduitToggleRow {
              surface: true
              first: false
              last: false
              width: parent.width
              title: strings.t("cfg.dns.title")
              subtitle: strings.t(root.useVpnDns ? "cfg.dns.on" : "cfg.dns.off")
              checked: root.useVpnDns
              foreground: root.foreground
              fontFamily: root.fontFamily
              onToggled: root.useVpnDns = !root.useVpnDns
            }
            ConduitToggleRow {
              surface: true
              first: false
              width: parent.width
              title: strings.t("cfg.auto.title")
              subtitle: strings.t(root.autoConnect ? "cfg.auto.on" : "cfg.auto.off")
              checked: root.autoConnect
              foreground: root.foreground
              fontFamily: root.fontFamily
              onToggled: root.autoConnect = !root.autoConnect
            }
          }
        }

        Item {
          visible: root.view === "config"
          width: parent.width
          height: saveActions.implicitHeight

          ConduitButton {
            anchors.left: parent.left
            anchors.leftMargin: Style.space(3)
            anchors.verticalCenter: parent.verticalCenter
            quiet: true
            danger: true
            text: root.confirmDelete ? strings.t("cfg.deleteConfirm") : strings.t("cfg.delete")
            foreground: root.foreground
            fontFamily: root.fontFamily
            onClicked: root.deleteFromConfig()
          }
          Row {
            id: saveActions
            anchors.right: parent.right
            spacing: Style.space(6)

            ConduitButton {
              text: strings.t("cfg.save")
              enabled: settings.enabled
              foreground: root.foreground
              fontFamily: root.fontFamily
              onClicked: root.saveConfig(false)
            }
            ConduitButton {
              text: root.configSaving ? strings.t("cfg.saving") : strings.t("cfg.saveConnect")
              primary: true
              enabled: settings.enabled
              foreground: root.foreground
              fontFamily: root.fontFamily
              onClicked: root.saveConfig(true)
            }
          }
        }
      }
    }
  }
}
