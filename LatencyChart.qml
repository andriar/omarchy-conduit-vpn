import QtQuick
import qs.Commons
import qs.Commons as Commons

// Latency chart of the Conduit Dot design: one precise line on a dotted grid, a dotted fill under
// it, lost probes as a red dot band, restarts as a dotted red rule. Data comes from Model.histSeries:
//   { points: [{ v, lost, none, restart }], vmax, startMs, bucketMs }
// Hover (or the mouse over it) snaps to the nearest slot and shows its time and value.
Item {
  id: root

  property var series: ({ points: [], vmax: 30, startMs: 0, bucketMs: 60000 })
  property var timeLabels: ["", "", ""]      // left, middle, right
  property string emptyText: ""
  property string msUnit: "ms"
  property string lostText: "no answer"
  property string restartText: "restart"
  property color ink: Commons.Color.foreground
  property color dim: Qt.tint(Commons.Color.background, Qt.alpha(Commons.Color.foreground, 0.65))
  property color dotOff: Qt.rgba(ink.r, ink.g, ink.b, 0.16)
  property color signal: Commons.Color.urgent
  property color surface: Qt.rgba(ink.r, ink.g, ink.b, 0.08)
  property string fontFamily: Style.font.family

  readonly property int gutter: 40
  readonly property int topPad: 8
  readonly property int bottomPad: 16
  readonly property int n: series.points ? series.points.length : 0
  readonly property bool hasData: {
    var p = series.points || []
    for (var i = 0; i < p.length; i++) if (!p[i].none) return true
    return false
  }
  property int hoverIndex: -1

  // Motion: new data scrolls the line left by the slots that were added, and the values of slots
  // that kept their place glide to the new value. 280 ms, ease-out, off when animations are off.
  property real _p: 1
  property int _k: 0
  property var _prev: null
  property var _last: null
  property real _prevMax: 30
  function vmaxNow() { return _prev ? _prevMax + (series.vmax - _prevMax) * _p : series.vmax }
  on_PChanged: canvas.requestPaint()
  NumberAnimation { id: slide; target: root; property: "_p"; from: 0; to: 1; duration: Style.duration(280); easing.type: Easing.OutCubic }

  implicitWidth: Style.space(336)
  implicitHeight: Style.space(96)

  Accessible.role: Accessible.Graphic
  Accessible.name: hasData ? (series.vmax + " " + msUnit) : emptyText

  readonly property real plotX: gutter
  readonly property real plotW: Math.max(1, width - gutter - 6)   // 6 px kept free so the end dot and its halo are not cut
  readonly property real plotY: topPad
  readonly property real plotH: Math.max(1, height - topPad - bottomPad)

  function xOf(i) { return plotX + (i + 0.5) / Math.max(1, n) * plotW }
  function yOf(v) { return plotY + plotH - Math.min(1, v / Math.max(1, vmaxNow())) * plotH }
  function css(c, a) {
    return "rgba(" + Math.round(c.r * 255) + "," + Math.round(c.g * 255) + "," + Math.round(c.b * 255) + "," + (a === undefined ? c.a : a) + ")"
  }

  function xAt(i) { return xOf(i) + (1 - _p) * _k * (plotW / Math.max(1, n)) }
  function vAt(i) {
    var c = series.points[i]
    if (_prev && _p < 1) {
      var o = _prev[i + _k]
      if (o && !o.none && !o.lost && !c.none && !c.lost) return o.v + (c.v - o.v) * _p
    }
    return c.v
  }
  function lastValue(sr) {
    var p = sr && sr.points ? sr.points : []
    for (var i = p.length - 1; i >= 0; i--) if (!p[i].none && !p[i].lost) return p[i].v
    return -1
  }

  onSeriesChanged: {
    var old = _last
    _last = series
    slide.stop()
    if (old && old.points && series.points && old.bucketMs === series.bucketMs
        && old.points.length === series.points.length && series.points.length > 0 && Style.duration(1) > 0) {
      var k = Math.round((series.startMs - old.startMs) / series.bucketMs)
      if (Math.abs(k) <= 3 && (k !== 0 || lastValue(old) !== lastValue(series) || old.vmax !== series.vmax)) {
        _prev = old.points
        _prevMax = old.vmax
        _k = k
        _p = 0
        slide.start()
        return
      }
    }
    _prev = null; _k = 0; _p = 1
    canvas.requestPaint()
  }
  onInkChanged: canvas.requestPaint()
  onWidthChanged: canvas.requestPaint()
  onHoverIndexChanged: canvas.requestPaint()
  onTimeLabelsChanged: canvas.requestPaint()

  Canvas {
    id: canvas
    anchors.fill: parent
    onPaint: {
      var ctx = getContext("2d")
      ctx.clearRect(0, 0, width, height)
      var pts = root.series.points || []
      var base = root.plotY + root.plotH
      var font = "10px " + root.fontFamily
      ctx.font = font
      ctx.textBaseline = "middle"
      ctx.fillStyle = root.css(root.dim)

      // y labels and dotted grid rules
      var ylabels = [[root.plotY, root.series.vmax + " " + root.msUnit],
                     [root.plotY + root.plotH / 2, String(Math.round(root.series.vmax / 2))],
                     [base, "0"]]
      for (var g = 0; g < ylabels.length; g++) {
        ctx.fillStyle = root.css(root.dim)
        ctx.fillText(ylabels[g][1], 0, ylabels[g][0])
        ctx.fillStyle = root.css(root.dotOff)
        for (var gx = root.plotX; gx < root.plotX + root.plotW + 6; gx += 6) { ctx.beginPath(); ctx.arc(gx + 1, ylabels[g][0], 0.8, 0, 6.2832); ctx.fill() }
      }
      // time labels
      ctx.fillStyle = root.css(root.dim)
      ctx.textBaseline = "alphabetic"
      var tl = root.timeLabels
      ctx.textAlign = "left";   ctx.fillText(tl[0] || "", root.plotX, height - 3)
      ctx.textAlign = "center"; ctx.fillText(tl[1] || "", root.plotX + root.plotW / 2, height - 3)
      ctx.textAlign = "right";  ctx.fillText(tl[2] || "", width, height - 3)
      ctx.textAlign = "left"
      if (root.n === 0) return
      ctx.save()
      ctx.beginPath(); ctx.rect(root.plotX, 0, root.plotW + 6, base + 6); ctx.clip()

      var slotW = root.plotW / root.n
      var lastI = -1

      // lost: red dot band, at least 14 px wide, full height
      for (var i = 0; i < pts.length; i++) {
        if (!pts[i].lost) continue
        var bw = Math.max(14, slotW), cx = root.xAt(i)
        ctx.fillStyle = root.css(root.signal, 0.55)
        for (var bx = cx - bw / 2 + 3; bx < cx + bw / 2; bx += 6)
          for (var by = root.plotY + 3; by < base; by += 6) { ctx.beginPath(); ctx.arc(bx, by, 1, 0, 6.2832); ctx.fill() }
      }

      // restarts: dotted red rule with a dot on top
      for (var k = 0; k < pts.length; k++) {
        if (!pts[k].restart) continue
        var rx = root.xAt(k)
        ctx.fillStyle = root.css(root.signal, 0.8)
        for (var ry = root.plotY + 6; ry < base; ry += 4) { ctx.beginPath(); ctx.arc(rx, ry, 0.8, 0, 6.2832); ctx.fill() }
        ctx.beginPath(); ctx.arc(rx, root.plotY + 2, 2.2, 0, 6.2832); ctx.fill()
      }

      // dotted fill under the line (30 %), column by column
      ctx.fillStyle = root.css(root.ink, 0.3)
      for (var j = 0; j < pts.length; j++) {
        if (pts[j].none || pts[j].lost) continue
        var fx = root.xAt(j), fy = root.yOf(root.vAt(j))
        for (var dy = fy + 5; dy < base - 1; dy += 6) { ctx.beginPath(); ctx.arc(fx, dy, 0.9, 0, 6.2832); ctx.fill() }
      }

      // the line: breaks at gaps and at lost samples
      ctx.strokeStyle = root.css(root.ink)
      ctx.lineWidth = 1.75
      ctx.lineJoin = "round"
      var pen = false
      ctx.beginPath()
      for (var m = 0; m < pts.length; m++) {
        if (pts[m].none || pts[m].lost) { pen = false; continue }
        var px = root.xAt(m), py = root.yOf(root.vAt(m))
        if (!pen) { ctx.moveTo(px, py); pen = true } else ctx.lineTo(px, py)
        lastI = m
      }
      ctx.stroke()

      // end dot with a halo
      if (lastI >= 0) {
        var ex = root.xAt(lastI), ey = root.yOf(root.vAt(lastI))
        ctx.fillStyle = root.css(root.ink, 0.18)
        ctx.beginPath(); ctx.arc(ex, ey, 6, 0, 6.2832); ctx.fill()
        ctx.fillStyle = root.css(root.ink)
        ctx.beginPath(); ctx.arc(ex, ey, 3, 0, 6.2832); ctx.fill()
      }

      ctx.restore()

      // hover crosshair
      var hi = root.hoverIndex
      if (hi >= 0 && hi < pts.length) {
        var hx = root.xOf(hi) /*static*/
        ctx.fillStyle = root.css(root.dim)
        for (var cy = root.plotY; cy < base; cy += 4) { ctx.beginPath(); ctx.arc(hx, cy, 0.8, 0, 6.2832); ctx.fill() }
        if (!pts[hi].none && !pts[hi].lost) {
          var hy = root.yOf(root.vAt(hi))
          ctx.fillStyle = root.css(Commons.Color.background)
          ctx.beginPath(); ctx.arc(hx, hy, 5, 0, 6.2832); ctx.fill()
          ctx.strokeStyle = root.css(root.ink); ctx.lineWidth = 1.5
          ctx.beginPath(); ctx.arc(hx, hy, 4, 0, 6.2832); ctx.stroke()
        }
      }
    }
  }

  // Shown until there is something to draw.
  Text {
    visible: !root.hasData
    textFormat: Text.PlainText
    text: root.emptyText
    color: root.dim
    font.family: root.fontFamily
    font.pixelSize: Style.font.bodySmall
    x: root.plotX
    width: root.plotW
    horizontalAlignment: Text.AlignHCenter
    y: root.plotY + root.plotH / 4 + 4
  }

  MouseArea {
    anchors.fill: parent
    hoverEnabled: true
    acceptedButtons: Qt.NoButton
    onPositionChanged: function(mouse) {
      var i = Math.floor((mouse.x - root.plotX) / root.plotW * root.n)
      root.hoverIndex = (i >= 0 && i < root.n && root.hasData) ? i : -1
    }
    onExited: root.hoverIndex = -1
  }

  // Tooltip: time and value of the hovered slot. Fades in 90 ms, out 120 ms.
  Rectangle {
    id: tip
    readonly property var pt: root.hoverIndex >= 0 && root.hoverIndex < root.n ? root.series.points[root.hoverIndex] : null
    visible: opacity > 0
    opacity: pt ? 1 : 0
    Behavior on opacity { NumberAnimation { duration: Style.duration(tip.pt ? 90 : 120); easing.type: Easing.OutCubic } }
    radius: Style.space(6)
    color: Qt.rgba(root.ink.r, root.ink.g, root.ink.b, 0.10)
    border.width: 1
    border.color: Qt.rgba(root.ink.r, root.ink.g, root.ink.b, 0.22)
    width: tipText.implicitWidth + Style.space(16)
    height: tipText.implicitHeight + Style.space(10)
    y: root.plotY + Style.space(10)
    x: Math.max(root.plotX, Math.min(root.width - width, root.xOf(Math.max(0, root.hoverIndex)) - width / 2))
    Text {
      id: tipText
      anchors.centerIn: parent
      textFormat: Text.PlainText
      property string clock: tip.pt ? Qt.locale(Commons.I18n.formatLocale).toString(new Date(root.series.startMs + (root.hoverIndex + 0.5) * root.series.bucketMs), "HH:mm") : ""
      text: !tip.pt ? "" : (clock + "  " + (tip.pt.none ? "-" : (tip.pt.lost ? root.lostText : Commons.I18n.formatNumber(tip.pt.v, 1) + " " + root.msUnit)) + (tip.pt.restart ? "  " + root.restartText : ""))
      color: root.ink
      font.family: root.fontFamily
      font.pixelSize: Style.font.bodySmall
    }
  }
}
