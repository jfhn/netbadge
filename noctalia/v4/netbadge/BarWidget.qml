import QtQuick
import QtQuick.Layouts
import Quickshell
import qs.Commons
import qs.Services.UI
import qs.Widgets

// The name of the connected VPN network. The text is dimmed whenever that network is not
// usable: "Off", "Login needed", or the target's name during a switch.
Item {
  id: root

  required property var pluginApi
  property ShellScreen screen
  property string widgetId: ""
  property string section: ""
  property int sectionWidgetIndex: -1
  property int sectionWidgetsCount: 0

  readonly property var main: pluginApi.mainInstance
  readonly property var status: main ? main.status : ({ "kind": "loading" })
  readonly property var action: main ? main.action : null
  readonly property bool failed: status.kind === "failed"
  readonly property bool connected: status.kind === "ready" && status.connection === "on" && action === null
  readonly property string label: {
    if (action !== null)
      return action.kind === "switch" ? action.network.name : action.kind === "up" ? "Connecting" : "Disconnecting";
    if (status.kind === "ready")
      return status.label;
    return failed ? "!" : "";
  }

  readonly property string screenName: screen ? screen.name : ""
  readonly property bool isVertical: ["left", "right"].includes(Settings.getBarPositionForScreen(screenName))
  readonly property real capsuleHeight: Style.getCapsuleHeightForScreen(screenName)

  implicitWidth: isVertical ? capsuleHeight : Math.round(content.implicitWidth + Style.margin2M)
  implicitHeight: capsuleHeight

  Rectangle {
    anchors.fill: parent
    radius: Style.radiusM
    color: Style.capsuleColor
    border.color: Style.capsuleBorderColor
    border.width: Style.capsuleBorderWidth

    RowLayout {
      id: content
      anchors.centerIn: parent
      spacing: Style.marginS

      NIcon {
        icon: root.connected ? "network" : "network-off"
        pointSize: Style.toOdd(root.capsuleHeight * 0.48)
        applyUiScale: false
        color: root.failed ? Color.mError : root.connected ? Color.mPrimary : Color.mOnSurfaceVariant
      }

      // A side bar is too narrow for a name, so the tooltip shows it there.
      NText {
        Layout.maximumWidth: 180 * Style.uiScaleRatio
        visible: !root.isVertical && text !== ""
        text: root.label
        pointSize: Style.getBarFontSizeForScreen(root.screenName)
        applyUiScale: false
        color: root.failed ? Color.mError : Color.mOnSurface
        opacity: root.connected || root.failed ? 1 : 0.6
      }
    }
  }

  MouseArea {
    anchors.fill: parent
    hoverEnabled: true
    cursorShape: Qt.PointingHandCursor
    onEntered: if (root.main) TooltipService.show(root, root.main.service + ": " + (root.failed ? root.status.error : root.label), BarService.getTooltipDirection(root.screenName))
    onExited: TooltipService.hide(root)
    onClicked: {
      TooltipService.hide(root);
      root.pluginApi.togglePanel(root.screen, root);
    }
  }
}
