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
  readonly property var idle: vpns.filter(function(v) { return v.state === "down" })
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

  function setStatus(text, isError) {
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
    userFieldItem.forceActiveFocus()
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
        root.setStatus(msg, true)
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
    padding: Style.space(24)
    contentWidth: panel.fittedContentWidth(Style.space(432))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight, Style.space(560))

    content: PanelKeyCatcher {
      id: keyCatcher
      property alias userField: userField
      property alias passField: passField
      property alias importField: importField
      property alias nameField: nameField
      property alias otpField: otpField
      implicitHeight: column.implicitHeight
      anchors.fill: parent
      // The text fields own the keyboard while the settings / add view is open.
      blocked: root.view !== "list" && root.view !== "detail"
      onMoveRequested: function(dx, dy) {
        if (root.view === "detail") { if (dx < 0) root.closeDetail(); return }
        if (root.view !== "list") return
        if (blank.visible) { blank.actionFocused = true; return }
        // Right opens the details of the selected VPN.
        if (dx > 0 && root.cursorActive) { var v = root.vpnOf(root.cursorUuid); if (v) root.openDetail(v.uuid, v.name); return }
        root.moveCursor(dy)
      }
      onActivateRequested: {
        if (root.view !== "list") return
        if (blank.visible) blank.activate()
        else if (root.cursorActive) root.activateCursor()
      }
      onCloseRequested: { if (root.view === "detail") root.closeDetail(); else root.close() }
      onTabRequested: function(direction) { root.switchPanel(direction) }

      Column {
        id: column
        width: parent.width
        // The panel's padding is the only inset: everything starts at the same edge.
        spacing: Style.space(18)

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

        Item {
          visible: root.view === "list"
          width: parent.width
          height: addButton.implicitHeight

          Text {
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            textFormat: Text.PlainText
            text: "VPN"
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Math.round(Style.font.title * 1.2)
            font.weight: Font.DemiBold
          }

          ConduitIconButton {
            id: addButton
            anchors.right: parent.right
            anchors.rightMargin: -(width - Style.space(18)) / 2
            icon: "plus"
            tooltipText: strings.t("tip.add")
            foreground: root.foreground
            fontFamily: root.fontFamily
            onClicked: root.openAdd()
          }
        }

        Text {
          id: statusMessage_list
          visible: root.view === "list" && root.statusText !== ""
          onTextChanged: if (text !== "") statusFade_list.restart()
          NumberAnimation { id: statusFade_list; target: statusMessage_list; property: "opacity"; from: 0; to: 1; duration: Style.duration(160); easing.type: Easing.OutCubic }
          textFormat: Text.PlainText
          width: parent.width
          wrapMode: Text.WordWrap
          color: root.foreground
          font.bold: root.statusError
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
          text: root.statusText
        }

        ConduitEmptyState {
          id: blank
          visible: root.view === "list" && (!root.loaded || root.vpns.length === 0)
          width: parent.width
          kind: !root.loaded ? "loading" : root.unreadable ? "error" : "empty"
          icon: root.unreadable ? "unlink" : "shield"
          title: strings.t(!root.loaded ? "list.loading" : root.unreadable ? "list.errorTitle" : "list.emptyTitle")
          hint: strings.t(root.unreadable ? "list.errorHint" : "list.emptyHint")
          actionText: strings.t(root.unreadable ? "list.retry" : "list.add")
          ambient: root.opened
          foreground: root.foreground
          fontFamily: root.fontFamily
          onVisibleChanged: actionFocused = false
          onAction: root.unreadable ? root.refresh() : root.openAdd()
        }

        // Nothing connected: say so, and offer the VPN most likely wanted.
        Column {
          visible: root.view === "list" && !blank.visible && root.live.length === 0
          width: parent.width
          spacing: Style.space(12)

          Text {
            textFormat: Text.PlainText
            text: strings.t("list.offTitle")
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Math.round(Style.font.title * 1.4)
            font.weight: Font.DemiBold
          }
          Text {
            textFormat: Text.PlainText
            width: parent.width
            wrapMode: Text.WordWrap
            text: strings.t("list.offBody")
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.body
          }
          ConduitButton {
            visible: root.suggested !== null
            primary: true
            text: root.suggested ? strings.t("list.connectTo").arg(root.suggested.name) : ""
            foreground: root.foreground
            fontFamily: root.fontFamily
            enabled: root.busyUuid === ""
            onClicked: root.toggleVpn(root.suggested.uuid, "down")
          }
        }

        // Connected: one VPN gets the large latency reading, two or more get compact blocks.
        Column {
          visible: root.view === "list" && !blank.visible && root.live.length > 0
          width: parent.width
          spacing: Style.space(24)

          Repeater {
            model: root.live

            delegate: Column {
              id: hero
              required property var modelData
              readonly property bool single: root.live.length === 1
              readonly property string led: root.ledState(modelData)
              readonly property bool fault: led === "fault"
              readonly property bool isUp: modelData.state === "up"
              readonly property var series: { root.histTick; return root.seriesOf(modelData.uuid) }
              // Minutes without a sample are left out, so the line shows the recent measurements unbroken.
              readonly property var line: series.points.filter(function(p) { return !p.none })
              readonly property var inf: root.info[modelData.uuid]

              width: parent.width
              spacing: Style.space(12)

              Item {
                width: parent.width
                height: Style.space(34)

                Rectangle {
                  anchors.fill: parent
                  anchors.leftMargin: -Style.space(12)
                  anchors.rightMargin: -Style.space(12)
                  anchors.topMargin: -Style.space(6)
                  anchors.bottomMargin: -Style.space(6)
                  radius: Style.space(12)
                  color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b,
                    heroMouse.containsMouse || (root.cursorActive && root.cursorUuid === hero.modelData.uuid) ? 0.07 : 0)
                }
                MouseArea {
                  id: heroMouse
                  anchors.fill: parent
                  hoverEnabled: true
                  onClicked: root.openDetail(hero.modelData.uuid, hero.modelData.name)
                }
                ConduitStatusLED {
                  id: heroLed
                  anchors.left: parent.left
                  anchors.verticalCenter: parent.verticalCenter
                  size: Style.space(12)
                  ink: root.foreground
                  signal: root.urgent
                  state_: hero.led
                  ambient: root.opened && root.view === "list"
                }
                Text {
                  anchors.left: heroLed.right
                  anchors.leftMargin: Style.space(12)
                  anchors.right: heroControls.left
                  anchors.rightMargin: Style.space(12)
                  anchors.verticalCenter: parent.verticalCenter
                  textFormat: Text.PlainText
                  elide: Text.ElideRight
                  text: hero.modelData.name
                  color: root.foreground
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.title
                  font.weight: Font.DemiBold
                }
                Row {
                  id: heroControls
                  anchors.right: parent.right
                  anchors.verticalCenter: parent.verticalCenter
                  spacing: Style.space(6)
                  ConduitIconButton {
                    anchors.verticalCenter: parent.verticalCenter
                    icon: "gear"
                    tooltipText: strings.t("tip.settings")
                    foreground: root.foreground
                    fontFamily: root.fontFamily
                    onClicked: root.openConfig(hero.modelData.uuid, hero.modelData.name)
                  }
                  ConduitSwitch {
                    anchors.verticalCenter: parent.verticalCenter
                    checked: hero.isUp
                    busy: root.busyUuid === hero.modelData.uuid || hero.modelData.state === "connecting"
                    foreground: root.foreground
                    onToggled: root.toggleVpn(hero.modelData.uuid, hero.modelData.state)
                  }
                }
              }

              Text {
                visible: !hero.isUp
                textFormat: Text.PlainText
                text: strings.t("state.connecting")
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
              }

              // The reading: dots when this is the only VPN, a plain number when it shares the view.
              Row {
                visible: hero.isUp && !hero.fault
                spacing: Style.space(6)
                ConduitDotNumeral {
                  visible: hero.single
                  pitch: Style.space(6)
                  lit: root.foreground
                  slots: 3
                  text: root.rttText(hero.modelData.uuid)
                }
                Text {
                  visible: !hero.single
                  textFormat: Text.PlainText
                  text: root.rttText(hero.modelData.uuid)
                  color: root.foreground
                  font.family: root.monoFamily
                  font.pixelSize: Math.round(Style.font.title * 1.4)
                }
                Text {
                  anchors.bottom: parent.bottom
                  textFormat: Text.PlainText
                  text: "ms"
                  color: root.dim
                  font.family: root.monoFamily
                  font.pixelSize: Style.font.bodySmall
                }
              }

              Spark {
                visible: hero.isUp && root.answered(hero.series) >= 2
                width: parent.width
                height: hero.single ? Style.space(42) : Style.space(24)
                ink: root.foreground
                signal: root.urgent
                points: hero.line
                vmax: hero.series.vmax
              }

              // Fault: what is wrong, and the way out.
              Text {
                visible: hero.fault
                textFormat: Text.PlainText
                width: parent.width
                text: strings.t("detail.fault")
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.title
                font.weight: Font.DemiBold
              }
              Text {
                visible: hero.fault
                textFormat: Text.PlainText
                width: parent.width
                wrapMode: Text.WordWrap
                text: strings.t("detail.faultBody")
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
              }
              Row {
                visible: hero.fault
                spacing: Style.space(12)
                ConduitButton {
                  text: strings.t("detail.reconnectNow")
                  primary: true
                  foreground: root.foreground
                  fontFamily: root.fontFamily
                  enabled: root.busyUuid === ""
                  onClicked: root.runAction(hero.modelData.uuid, "reconnect", false, "")
                }
                ConduitButton {
                  text: strings.t("list.details")
                  foreground: root.foreground
                  fontFamily: root.fontFamily
                  onClicked: root.openDetail(hero.modelData.uuid, hero.modelData.name)
                }
              }

              Text {
                visible: hero.isUp
                textFormat: Text.PlainText
                width: parent.width
                elide: Text.ElideRight
                text: [hero.inf && hero.inf.ip ? hero.inf.ip : "", root.uptimeText(hero.modelData.uuid),
                  hero.single ? strings.t("hero.lost").arg(Commons.I18n.formatNumber(hero.series.lostPct, 1)) : ""]
                  .filter(function(p) { return p !== "" }).join("  ·  ")
                color: root.dim
                font.family: root.monoFamily
                font.pixelSize: Style.font.bodySmall
              }
            }
          }
        }

        Column {
          visible: root.view === "list" && !blank.visible && root.idle.length > 0
          width: parent.width

          ConduitSectionLabel {
            text: strings.t(root.live.length === 0 ? "list.all" : "list.other")
            foreground: root.foreground
            font.family: root.fontFamily
          }

          Repeater {
            model: root.idle

            delegate: ConduitRow {
              id: row
              required property var modelData
              width: parent.width
              title: modelData.name
              detail: root.typeLabel(modelData.type) + (modelData.dupe ? " · " + modelData.uuid.substring(0, 8) : "")
              busy: root.busyUuid === modelData.uuid
              selected: root.cursorActive && root.cursorUuid === modelData.uuid
              foreground: root.foreground
              fontFamily: root.fontFamily
              onClicked: root.openDetail(modelData.uuid, modelData.name)
              onToggled: root.toggleVpn(modelData.uuid, modelData.state)

              ConduitIconButton {
                icon: "key"
                tooltipText: strings.t("tip.otp")
                foreground: root.foreground
                fontFamily: root.fontFamily
                onClicked: root.openOtp(row.modelData.uuid, row.modelData.name)
              }
              ConduitIconButton {
                icon: "gear"
                tooltipText: strings.t("tip.settings")
                foreground: root.foreground
                fontFamily: root.fontFamily
                onClicked: root.openConfig(row.modelData.uuid, row.modelData.name)
              }
            }
          }
        }

        // ================= detail view =================

        Row {
          visible: root.view === "detail"
          x: -Style.space(9)
          width: parent.width + Style.space(18)
          spacing: Style.space(6)

          ConduitIconButton {
            id: detailBack
            anchors.verticalCenter: parent.verticalCenter
            icon: "back"
            tooltipText: strings.t("tip.back")
            foreground: root.foreground
            fontFamily: root.fontFamily
            onClicked: root.closeDetail()
          }

          Text {
            anchors.verticalCenter: parent.verticalCenter
            textFormat: Text.PlainText
            // Fills the row, so the settings icon ends on the same line as the "+" of the list.
            width: parent.width - detailBack.width - detailGear.width - 2 * parent.spacing - Style.space(9) + (detailGear.width - Style.space(18)) / 2
            elide: Text.ElideRight
            text: root.detailName
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.title
            font.weight: Font.DemiBold
          }

          ConduitIconButton {
            id: detailGear
            anchors.verticalCenter: parent.verticalCenter
            icon: "gear"
            tooltipText: strings.t("tip.settings")
            foreground: root.foreground
            fontFamily: root.fontFamily
            onClicked: root.openConfig(root.detailUuid, root.detailName)
          }
        }

        Item {
          id: heroRow
          visible: root.view === "detail"
          width: parent.width
          height: Style.space(64)
          readonly property var vpn: { root.vpns; return root.vpnOf(root.detailUuid) }
          readonly property string led: root.ledState(vpn)
          readonly property bool fault: led === "fault"

          ConduitDotNumeral {
            id: heroNum
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            pitch: Style.space(8)
            lit: root.foreground
            slots: 3
            text: {
              var ms = root.rtt[root.detailUuid]
              return (heroRow.led === "up" && ms !== undefined) ? String(Math.min(999, Math.round(ms))) : "-"
            }
          }

          Column {
            anchors.left: heroNum.right
            anchors.leftMargin: Style.space(12)
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(6)

            Row {
              spacing: Style.space(6)
              ConduitStatusLED {
                anchors.verticalCenter: parent.verticalCenter
                state_: heroRow.led
                ambient: root.opened && root.view === "detail"
                ink: root.foreground
                size: Style.space(16)
              }
              Text {
                anchors.verticalCenter: parent.verticalCenter
                textFormat: Text.PlainText
                text: heroRow.fault ? strings.t("detail.fault") : (heroRow.led === "up" ? strings.t("state.connected") : (heroRow.led === "connecting" ? strings.t("state.connecting") : strings.t("state.disconnected")))
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
                font.bold: true
              }
            }
            Text {
              textFormat: Text.PlainText
              text: "ms"
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
            }
          }
        }

        Row {
          id: rangeRow
          visible: root.view === "detail"
          spacing: Style.space(6)
          Repeater {
            model: ["15m", "1h", "24h"]
            delegate: Rectangle {
              required property string modelData
              readonly property bool on: root.range === modelData
              width: Style.space(64); height: Style.space(30)
              radius: height / 2
              color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, on ? 0.20 : (rangeMouse.containsMouse ? 0.10 : 0.06))
              Behavior on color { ColorAnimation { duration: Style.duration(90) } }
              Text {
                anchors.centerIn: parent
                textFormat: Text.PlainText
                text: strings.t("range." + modelData)
                color: parent.on ? root.foreground : root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
              }
              MouseArea { id: rangeMouse; anchors.fill: parent; hoverEnabled: true; onClicked: root.range = modelData }
            }
          }
        }

        LatencyChart {
          id: detailChart
          visible: root.view === "detail"
          width: parent.width
          height: Style.space(96)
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
          visible: root.view === "detail"
          width: parent.width
          spacing: Style.space(6)
          Repeater {
            model: [
              { key: "stat.lost", value: Commons.I18n.formatNumber(detailChart.s.lostPct, 1) + " %" },
              { key: "stat.restarts", value: Commons.I18n.formatNumber(detailChart.s.restarts, 0) }
            ]
            delegate: Rectangle {
              required property var modelData
              width: (parent.width - Style.space(8)) / 2
              height: Style.space(52)
              radius: Style.space(16)
              color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.06)
              Column {
                anchors.centerIn: parent
                spacing: Style.space(6)
                Text {
                  anchors.horizontalCenter: parent.horizontalCenter
                  textFormat: Text.PlainText
                  text: modelData.value
                  color: root.foreground
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.title
                  font.weight: Font.DemiBold
                }
                Text {
                  anchors.horizontalCenter: parent.horizontalCenter
                  textFormat: Text.PlainText
                  text: strings.t(modelData.key).arg(strings.t("range." + root.range))
                  color: root.dim
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.bodySmall
                }
              }
            }
          }
        }

        Text {
          visible: root.view === "detail" && heroRow.fault
          width: parent.width
          wrapMode: Text.WordWrap
          textFormat: Text.PlainText
          text: strings.t("detail.faultBody")
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
        }

        ConduitButton {
          visible: root.view === "detail" && heroRow.led !== "down"
          width: parent.width
          text: heroRow.fault ? strings.t("detail.reconnectNow") : strings.t("detail.reconnect")
          primary: heroRow.fault
          foreground: root.foreground
          fontFamily: root.fontFamily
          enabled: root.busyUuid === "" && heroRow.led !== "connecting"
          onClicked: root.runAction(root.detailUuid, "reconnect", false, "")
        }

        // ================= add view =================

        Row {
          visible: root.view === "add"
          x: -Style.space(9)
          width: parent.width + Style.space(18)
          spacing: Style.space(6)

          ConduitIconButton {
            anchors.verticalCenter: parent.verticalCenter
            icon: "back"
            tooltipText: strings.t("tip.back")
            foreground: root.foreground
            fontFamily: root.fontFamily
            onClicked: root.closeConfig()
          }

          Text {
            anchors.verticalCenter: parent.verticalCenter
            textFormat: Text.PlainText
            text: strings.t("add.title")
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.title
            font.weight: Font.DemiBold
          }
        }

        Column {
          visible: root.view === "add"
          width: parent.width
          spacing: Style.space(6)

          Text {
            textFormat: Text.PlainText
            text: strings.t("add.fileLabel")
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
          }

          ConduitField {
            id: importField
            width: parent.width
            enabled: !root.importing
            placeholderText: strings.t("add.placeholder")
            font.family: root.fontFamily
            font.pixelSize: Style.font.body
            foreground: root.foreground
            horizontalPadding: Style.spacing.controlGap
            verticalPadding: Style.spacing.controlPaddingY
            onAccepted: root.importVpn()
            Keys.onEscapePressed: root.closeConfig()
          }
        }

        Row {
          visible: root.view === "add"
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

        Text {
          id: statusMessage_add
          visible: root.view === "add" && root.statusText !== ""
          onTextChanged: if (text !== "") statusFade_add.restart()
          NumberAnimation { id: statusFade_add; target: statusMessage_add; property: "opacity"; from: 0; to: 1; duration: Style.duration(160); easing.type: Easing.OutCubic }
          textFormat: Text.PlainText
          width: parent.width
          wrapMode: Text.WordWrap
          color: root.foreground
          font.bold: root.statusError
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
          text: root.statusText
        }

        Text {
          visible: root.view === "add"
          textFormat: Text.PlainText
          width: parent.width
          wrapMode: Text.WordWrap
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
          text: strings.t("add.hint")
        }

        // ================= one-time password view =================

        Row {
          visible: root.view === "otp"
          x: -Style.space(9)
          width: parent.width + Style.space(18)
          spacing: Style.space(6)

          ConduitIconButton {
            anchors.verticalCenter: parent.verticalCenter
            icon: "back"
            tooltipText: strings.t("tip.back")
            foreground: root.foreground
            fontFamily: root.fontFamily
            onClicked: root.closeConfig()
          }

          Text {
            anchors.verticalCenter: parent.verticalCenter
            textFormat: Text.PlainText
            width: parent.width - Style.space(40)
            elide: Text.ElideRight
            text: strings.t("otp.title").arg(root.otpName)
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.title
            font.weight: Font.DemiBold
          }
        }

        Column {
          visible: root.view === "otp"
          width: parent.width
          spacing: Style.space(6)

          Text {
            textFormat: Text.PlainText
            text: strings.t("otp.label")
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
          }

          ConduitField {
            id: otpField
            width: parent.width
            password: true
            placeholderText: strings.t("otp.placeholder")
            font.family: root.fontFamily
            font.pixelSize: Style.font.body
            foreground: root.foreground
            horizontalPadding: Style.spacing.controlGap
            verticalPadding: Style.spacing.controlPaddingY
            onAccepted: root.connectOtp()
            Keys.onEscapePressed: root.closeConfig()
          }
        }

        ConduitButton {
          visible: root.view === "otp"
          text: strings.t("otp.connect")
          primary: true
          foreground: root.foreground
          fontFamily: root.fontFamily
          onClicked: root.connectOtp()
        }

        Text {
          id: statusMessage_otp
          visible: root.view === "otp" && root.statusText !== ""
          onTextChanged: if (text !== "") statusFade_otp.restart()
          NumberAnimation { id: statusFade_otp; target: statusMessage_otp; property: "opacity"; from: 0; to: 1; duration: Style.duration(160); easing.type: Easing.OutCubic }
          textFormat: Text.PlainText
          width: parent.width
          wrapMode: Text.WordWrap
          color: root.foreground
          font.bold: root.statusError
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
          text: root.statusText
        }

        Text {
          visible: root.view === "otp"
          textFormat: Text.PlainText
          width: parent.width
          wrapMode: Text.WordWrap
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
          text: strings.t("otp.hint")
        }

        // ================= settings view =================

        Row {
          visible: root.view === "config"
          x: -Style.space(9)
          width: parent.width + Style.space(18)
          spacing: Style.space(6)

          ConduitIconButton {
            anchors.verticalCenter: parent.verticalCenter
            icon: "back"
            tooltipText: strings.t("tip.back")
            foreground: root.foreground
            fontFamily: root.fontFamily
            onClicked: root.closeConfig()
          }

          Text {
            anchors.verticalCenter: parent.verticalCenter
            textFormat: Text.PlainText
            width: parent.width - Style.space(40)
            elide: Text.ElideRight
            text: root.configName
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.title
            font.weight: Font.DemiBold
          }
        }

        Column {
          visible: root.view === "config"
          width: parent.width

          ConduitSectionLabel {
            text: strings.t("cfg.account")
            foreground: root.foreground
            font.family: root.fontFamily
          }
          Item {
            width: parent.width
            height: Style.space(48)
            Text {
              id: nameFieldLabel
              anchors.left: parent.left
              anchors.verticalCenter: parent.verticalCenter
              width: Style.space(96)
              elide: Text.ElideRight
              textFormat: Text.PlainText
              text: strings.t("cfg.name")
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.body
            }

            ConduitField {
              id: nameField
              anchors.left: nameFieldLabel.right
              anchors.leftMargin: Style.space(12)
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              enabled: !root.configLoading && !root.configSaving
              placeholderText: strings.t("cfg.namePlaceholder")
              onAccepted: userField.forceActiveFocus()
              font.family: root.fontFamily
              font.pixelSize: Style.font.body
              foreground: root.foreground
              horizontalPadding: Style.spacing.controlGap
              verticalPadding: Style.spacing.controlPaddingY
              Keys.onEscapePressed: root.closeConfig()
            }
          }
          Item {
            width: parent.width
            height: Style.space(48)
            Text {
              id: userFieldLabel
              anchors.left: parent.left
              anchors.verticalCenter: parent.verticalCenter
              width: Style.space(96)
              elide: Text.ElideRight
              textFormat: Text.PlainText
              text: strings.t("cfg.username")
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.body
            }

            ConduitField {
              id: userField
              anchors.left: userFieldLabel.right
              anchors.leftMargin: Style.space(12)
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              enabled: !root.configLoading && !root.configSaving
              placeholderText: strings.t("cfg.usernamePlaceholder")
              onAccepted: passField.forceActiveFocus()
              font.family: root.fontFamily
              font.pixelSize: Style.font.body
              foreground: root.foreground
              horizontalPadding: Style.spacing.controlGap
              verticalPadding: Style.spacing.controlPaddingY
              Keys.onEscapePressed: root.closeConfig()
            }
          }
          Item {
            width: parent.width
            height: Style.space(48)
            Text {
              id: passFieldLabel
              anchors.left: parent.left
              anchors.verticalCenter: parent.verticalCenter
              width: Style.space(96)
              elide: Text.ElideRight
              textFormat: Text.PlainText
              text: strings.t("cfg.password")
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.body
            }

            ConduitField {
              id: passField
              anchors.left: passFieldLabel.right
              anchors.leftMargin: Style.space(12)
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              enabled: !root.configLoading && !root.configSaving
              password: true
              placeholderText: root.hasSavedPassword ? strings.t("cfg.passwordSaved") : strings.t("cfg.passwordPlaceholder")
              onAccepted: root.saveConfig(true)
              font.family: root.fontFamily
              font.pixelSize: Style.font.body
              foreground: root.foreground
              horizontalPadding: Style.spacing.controlGap
              verticalPadding: Style.spacing.controlPaddingY
              Keys.onEscapePressed: root.closeConfig()
            }
          }
        }

        Column {
          visible: root.view === "config"
          width: parent.width
          spacing: Style.space(12)

          ConduitSectionLabel {
            text: strings.t("cfg.connection")
            foreground: root.foreground
            font.family: root.fontFamily
            height: implicitHeight
          }

          ConduitToggleRow {
            width: parent.width
            title: strings.t("cfg.split.title")
            subtitle: root.splitTunnel
              ? strings.t("cfg.split.on")
              : strings.t("cfg.split.off")
            checked: root.splitTunnel
            foreground: root.foreground
            fontFamily: root.fontFamily
            onToggled: root.splitTunnel = !root.splitTunnel
          }

          ConduitToggleRow {
            width: parent.width
            title: strings.t("cfg.dns.title")
            subtitle: root.useVpnDns
              ? strings.t("cfg.dns.on")
              : strings.t("cfg.dns.off")
            checked: root.useVpnDns
            foreground: root.foreground
            fontFamily: root.fontFamily
            onToggled: root.useVpnDns = !root.useVpnDns
          }

          ConduitToggleRow {
            width: parent.width
            title: strings.t("cfg.auto.title")
            subtitle: root.autoConnect
              ? strings.t("cfg.auto.on")
              : strings.t("cfg.auto.off")
            checked: root.autoConnect
            foreground: root.foreground
            fontFamily: root.fontFamily
            onToggled: root.autoConnect = !root.autoConnect
          }
        }

        Item {
          visible: root.view === "config"
          width: parent.width
          height: saveActions.implicitHeight

          ConduitButton {
            anchors.left: parent.left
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
            spacing: Style.space(12)

            ConduitButton {
              text: strings.t("cfg.save")
              enabled: !root.configLoading && !root.configSaving
              foreground: root.foreground
              fontFamily: root.fontFamily
              onClicked: root.saveConfig(false)
            }

            ConduitButton {
              text: root.configSaving ? strings.t("cfg.saving") : strings.t("cfg.saveConnect")
              primary: true
              enabled: !root.configLoading && !root.configSaving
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
