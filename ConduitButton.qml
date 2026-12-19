import QtQuick
import qs.Commons
import qs.Commons as Commons

// Text button of the Conduit Dot design, in monochrome:
//   primary   : filled with ink (the one main action of a view)
//   (default) : outlined, secondary
//   danger    : outlined like the default; the two-step confirm carries the warning, not a colour
// Hover and press use ink overlays (6 % / 12 %), press scales to 0.97.
Rectangle {
  id: root

  property string text: ""
  property bool primary: false
  property bool danger: false
  property color foreground: Commons.Color.foreground
  property string fontFamily: Style.font.family

  signal clicked()

  readonly property bool hot: mouse.containsMouse && enabled
  readonly property bool down: mouse.pressed && enabled

  implicitHeight: Style.space(32)
  implicitWidth: label.implicitWidth + Style.space(28)
  radius: Style.cornerRadius
  opacity: enabled ? 1 : 0.45
  scale: down ? 0.97 : 1

  color: primary
    ? Qt.rgba(foreground.r, foreground.g, foreground.b, down ? 0.76 : (hot ? 0.88 : 1))
    : Qt.rgba(foreground.r, foreground.g, foreground.b, down ? 0.12 : (hot ? 0.06 : 0))
  border.width: primary ? 0 : 1
  border.color: Qt.rgba(foreground.r, foreground.g, foreground.b, (hot || down) ? 1 : 0.38)

  Behavior on color { ColorAnimation { duration: Style.duration(root.down ? 80 : 90) } }
  Behavior on border.color { ColorAnimation { duration: Style.duration(90) } }
  Behavior on scale { NumberAnimation { duration: Style.duration(root.down ? 80 : 120); easing.type: Easing.OutCubic } }

  Text {
    id: label
    anchors.centerIn: parent
    textFormat: Text.PlainText
    text: root.text
    color: root.primary ? Commons.Color.background : root.foreground
    font.family: root.fontFamily
    font.pixelSize: Style.font.body
    font.bold: root.primary
  }

  MouseArea {
    id: mouse
    anchors.fill: parent
    enabled: root.enabled
    hoverEnabled: true
    cursorShape: Qt.PointingHandCursor
    onClicked: root.clicked()
  }
}
