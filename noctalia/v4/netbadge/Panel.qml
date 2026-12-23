import QtQuick
import QtQuick.Layouts
import qs.Commons
import qs.Widgets

Item {
  id: root

  required property var pluginApi

  readonly property var main: pluginApi.mainInstance
  readonly property var status: main.status
  readonly property var action: main.action
  readonly property bool ready: status.kind === "ready"
  readonly property var networks: ready && status.networks.kind === "listed" ? status.networks.all : []
  readonly property var devices: ready ? status.devices : []

  property real contentPreferredWidth: 480 * Style.uiScaleRatio
  property real contentPreferredHeight: column.implicitHeight + Style.margin2L
  property bool allowAttach: true

  // The row the keys act on, counted over the networks and then the devices. It stays -1 until
  // the first key press, so a mouse user sees no cursor.
  property int cursor: -1
  readonly property int rowCount: networks.length + devices.length
  onRowCountChanged: cursor = Math.min(cursor, rowCount - 1)
  onCursorChanged: {
    const item = cursor < networks.length ? networkRepeater.itemAt(cursor) : deviceRepeater.itemAt(cursor - networks.length);
    if (item === null)
      return;
    if (item.y < list.contentY)
      list.contentY = cursor === 0 ? 0 : item.y;
    else if (item.y + item.height > list.contentY + list.height)
      list.contentY = item.y + item.height - list.height;
  }

  focus: true
  Component.onCompleted: {
    forceActiveFocus();
    main.refresh();
  }
  Keys.onPressed: event => {
    switch (event.key) {
    case Qt.Key_Down:
    case Qt.Key_J:
      cursor = Math.min(cursor + 1, rowCount - 1);
      break;
    case Qt.Key_Up:
    case Qt.Key_K:
      cursor = Math.max(cursor - 1, Math.min(0, rowCount - 1));
      break;
    case Qt.Key_Space:
    case Qt.Key_Return:
    case Qt.Key_Enter:
      if (cursor >= networks.length)
        main.copyAddress(devices[cursor - networks.length]);
      else if (cursor >= 0)
        main.choose(networks[cursor]);
      break;
    default:
      return;
    }
    event.accepted = true;
  }

  component Row: Rectangle {
    id: row

    property string icon
    property color iconColor
    property string name
    property string detail
    property string trailing
    property bool dimmed: false
    property bool busy: false
    property bool current: false
    signal clicked

    Layout.fillWidth: true
    implicitHeight: entry.implicitHeight + Style.margin2S
    radius: Style.radiusXS
    color: current || mouse.containsMouse ? Color.mSurfaceVariant : "transparent"

    RowLayout {
      id: entry
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.marginS
      anchors.rightMargin: Style.marginS
      spacing: Style.marginS

      Item {
        implicitWidth: icon.implicitWidth
        implicitHeight: icon.implicitHeight

        NIcon {
          id: icon
          opacity: row.busy ? 0 : 1
          icon: row.icon
          color: row.iconColor
        }

        NBusyIndicator {
          anchors.centerIn: parent
          visible: row.busy
          running: row.busy
          size: icon.height * 0.7
        }
      }

      NText {
        Layout.maximumWidth: row.width * 0.45
        text: row.name
        opacity: row.dimmed ? 0.6 : 1
      }

      NText {
        Layout.fillWidth: true
        text: row.detail
        pointSize: Style.fontSizeS
        opacity: 0.6
      }

      NText {
        Layout.maximumWidth: row.width * 0.5
        text: row.trailing
        pointSize: Style.fontSizeS
        opacity: row.dimmed ? 0.6 : 1
      }
    }

    MouseArea {
      id: mouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: row.clicked()
    }
  }

  ColumnLayout {
    id: column
    anchors.fill: parent
    anchors.margins: Style.marginL
    spacing: Style.marginM

    RowLayout {
      Layout.fillWidth: true
      spacing: Style.marginM

      ColumnLayout {
        Layout.fillWidth: true
        spacing: 0

        NText {
          Layout.fillWidth: true
          text: root.action?.kind === "switch" ? root.action.network.name : root.ready ? root.status.name : root.main.service
          pointSize: Style.fontSizeL
          font.weight: Style.fontWeightBold
        }

        NText {
          Layout.fillWidth: true
          text: {
            if (root.action !== null)
              return { "switch": "Switching…", "up": "Connecting…", "down": "Disconnecting…" }[root.action.kind];
            switch (root.status.kind) {
            case "loading":
              return "Asking " + root.main.service + "…";
            case "failed":
              return root.status.error;
            case "ready":
              return root.status.note;
            }
            throw new Error("Unknown VPN status: " + root.status.kind);
          }
          wrapMode: Text.Wrap
          pointSize: Style.fontSizeS
          color: root.status.kind === "failed" ? Color.mError : Color.mOnSurfaceVariant
        }
      }

      NToggle {
        Layout.fillWidth: false
        visible: root.ready && root.status.connection !== "pending"
        // Without the right to list the networks, turning the VPN on or off is denied too.
        enabled: root.action === null && root.ready && root.status.networks.kind === "listed"
        checked: root.action !== null ? root.action.kind !== "down" : root.ready && root.status.connection === "on"
        onToggled: checked => root.main.setOn(checked)
      }
    }

    NText {
      Layout.fillWidth: true
      visible: root.ready && root.status.networks.kind === "denied"
      text: visible ? "Cannot list the networks: " + root.status.networks.error : ""
      wrapMode: Text.Wrap
      color: Color.mError
    }

    Flickable {
      id: list
      Layout.fillWidth: true
      Layout.preferredHeight: Math.min(rows.implicitHeight, 560 * Style.uiScaleRatio)
      visible: root.rowCount > 0
      contentHeight: rows.implicitHeight
      onContentHeightChanged: returnToBounds()
      boundsBehavior: Flickable.StopAtBounds
      clip: true

      ColumnLayout {
        id: rows
        width: list.width
        spacing: Style.marginXXS

        NText {
          visible: root.networks.length > 0
          text: "Networks"
          color: Color.mPrimary
        }

        Repeater {
          id: networkRepeater
          model: root.networks

          Row {
            required property var modelData
            required property int index
            icon: modelData.selected ? "circle-check" : "circle"
            iconColor: modelData.selected ? Color.mPrimary : Color.mOnSurfaceVariant
            name: modelData.name
            trailing: modelData.detail
            busy: root.action?.kind === "switch" && root.action.network.id === modelData.id
            current: index === root.cursor
            onClicked: root.main.choose(modelData)
          }
        }

        NText {
          Layout.topMargin: Style.marginM
          visible: root.devices.length > 0
          text: "Devices, " + root.devices.filter(device => device.online).length + " of " + root.devices.length + " online"
          color: Color.mPrimary
        }

        Repeater {
          id: deviceRepeater
          model: root.devices

          Row {
            required property var modelData
            required property int index
            icon: modelData.online ? "circle-filled" : "circle"
            iconColor: modelData.online ? Color.mPrimary : Color.mOnSurfaceVariant
            name: modelData.name
            detail: [modelData.isSelf ? "this device" : modelData.os, modelData.lastSeen === "" ? "" : Time.formatRelativeTime(new Date(modelData.lastSeen))].filter(part => part !== "").join(", ")
            trailing: modelData.ip
            dimmed: !modelData.online
            current: index + root.networks.length === root.cursor
            onClicked: root.main.copyAddress(modelData)
          }
        }
      }
    }
  }
}
