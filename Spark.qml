import QtQuick
import qs.Commons
import qs.Commons as Commons

// Small latency line for a list row (60 x 24). Same data shape as LatencyChart points; lost
// samples break the line and leave one red dot.
Canvas {
  id: root
  property var points: []
  property real vmax: 30
  property color ink: Commons.Color.foreground
  property color signal: Commons.Color.urgent
  implicitWidth: Style.space(40)
  implicitHeight: Style.space(24)
  onPointsChanged: requestPaint()
  onVmaxChanged: requestPaint()
  onInkChanged: requestPaint()
  onPaint: {
    var ctx = getContext("2d")
    ctx.clearRect(0, 0, width, height)
    var p = points || []
    if (p.length < 2) return
    var step = (width - 4) / (p.length - 1)
    function y(v) { return height - 3 - Math.min(1, v / Math.max(1, vmax)) * (height - 6) }
    ctx.strokeStyle = "rgba(" + Math.round(ink.r * 255) + "," + Math.round(ink.g * 255) + "," + Math.round(ink.b * 255) + ",1)"
    ctx.lineWidth = 1.25
    ctx.beginPath()
    var pen = false
    for (var i = 0; i < p.length; i++) {
      if (p[i].lost || p[i].none) { pen = false; continue }
      var x = 2 + i * step
      if (!pen) { ctx.moveTo(x, y(p[i].v)); pen = true } else ctx.lineTo(x, y(p[i].v))
    }
    ctx.stroke()
    ctx.fillStyle = "rgba(" + Math.round(signal.r * 255) + "," + Math.round(signal.g * 255) + "," + Math.round(signal.b * 255) + ",1)"
    for (var j = 0; j < p.length; j++) {
      if (!p[j].lost || p[j].none) continue
      ctx.beginPath(); ctx.arc(2 + j * step, height / 2, 1.5, 0, 6.2832); ctx.fill()
    }
  }
}
