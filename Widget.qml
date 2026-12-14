import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Ui

pragma ComponentBehavior: Bound

// kvn bar widget.
//
// Icon states: dim shield = disconnected, full-color shield = connected,
// pulsing = connecting.
//
// Left click: open the control panel (profiles + settings).
// Right click: quick toggle VPN (last profile) / disconnect.
// Middle click: open the full TUI.
// Until kvn's first-run tour is finished the panel only offers to open the
// TUI, and no click or key sends a command to the daemon.
BarWidget {
  id: root
  moduleName: "yarikov.omakvn"

  KvnService {
    id: kvn
    onDaemonUpChanged: {
      if (!daemonUp) root.close()
      else root.refocusPanel()
    }
    onOnboardingPendingChanged: root.refocusPanel()
    onPluginOutdatedChanged: root.pluginUpdateNote = ""
  }

  // The visible panel changed under an open popup: its focus target is now
  // hidden, so move focus to the panel that replaced it.
  function refocusPanel() {
    if (!popupOpen) return
    cursorActive = kvn.onboardingPending
    cursorIndex = rowVpnToggle
    Qt.callLater(function() {
      if (root.popupOpen && popup.focusTarget)
        popup.focusTarget.forceActiveFocus()
    })
  }

  property bool popupOpen: false
  readonly property bool opened: popupOpen
  property bool popoutSwitchClosing: false
  function open() { popupOpen = true }
  function close() { popupOpen = false }
  function closeForPopoutSwitch() {
    popoutSwitchClosing = true
    close()
    Qt.callLater(function() { root.popoutSwitchClosing = false })
  }
  function toggle() { popupOpen = !popupOpen }
  function switchPanel(direction) {
    if (bar && typeof bar.switchPanelFrom === "function")
      return bar.switchPanelFrom(root, direction)
    return false
  }

  readonly property color foreground: bar ? bar.foreground : Color.foreground
  readonly property color dim: Qt.darker(foreground, 1.55)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family
  readonly property int rowHorizontalPadding: Style.space(10)
  readonly property int rowContentSpacing: Style.space(8)

  // All keyboard-selectable panel rows in order: the plugin update button
  // while kvn needs a newer omakvn, hero toggle, profiles, settings, then the
  // footer button.
  readonly property int profileCount: kvn.profiles.length
  readonly property int rowPluginUpdate: kvn.pluginOutdated ? 0 : -1
  readonly property int rowVpnToggle: kvn.pluginOutdated ? 1 : 0
  readonly property int rowProfileStart: rowVpnToggle + 1
  readonly property int rowRouting: rowProfileStart + profileCount
  readonly property int rowKillSwitch: rowRouting + 1
  readonly property int rowAutoConnect: rowKillSwitch + 1
  readonly property int rowTui: rowAutoConnect + 1
  readonly property int rowCount: rowTui + 1
  property int cursorIndex: 0
  property bool cursorActive: false
  property bool gPending: false

  function activeProfile() {
    for (var i = 0; i < kvn.profiles.length; i++)
      if (kvn.profiles[i].id === kvn.activeProfileId) return kvn.profiles[i]
    return null
  }

  function pendingProfile() {
    for (var i = 0; i < kvn.profiles.length; i++)
      if (kvn.profiles[i].id === kvn.pendingProfileId) return kvn.profiles[i]
    return null
  }

  function lastProfile() {
    for (var i = 0; i < kvn.profiles.length; i++)
      if (kvn.profiles[i].id === kvn.lastProfileId) return kvn.profiles[i]
    return null
  }

  function heroProfile() {
    return pendingProfile() || activeProfile() || lastProfile()
      || (kvn.profiles.length > 0 ? kvn.profiles[0] : null)
  }

  function startDaemon() {
    if (!daemonStarter.running) daemonStarter.running = true
  }

  Process {
    id: daemonStarter
    command: ["sh", "-c",
      "systemctl --user start kvn.service || systemctl --user start kvn-tui.service"]
    onExited: kvn.reconnectSocket()
  }

  // The panel's update button; omarchy rescans plugins after an update, which
  // reloads this widget, so only a failure or a run that found nothing newer
  // needs to be shown here.
  readonly property var pluginUpdateCommand:
    ["omarchy", "plugin", "update", "yarikov.omakvn", "--yes"]
  property string pluginUpdateNote: ""
  // Process.exited and the end of each output stream arrive in no fixed
  // order; the result is read once all three have.
  property int pluginUpdateEventsLeft: 0
  property int pluginUpdateExitCode: 0

  function updatePlugin() {
    if (pluginUpdater.running) return
    pluginUpdateNote = ""
    pluginUpdateEventsLeft = 3
    pluginUpdater.running = true
  }

  function pluginUpdateEventArrived() {
    pluginUpdateEventsLeft -= 1
    if (pluginUpdateEventsLeft > 0) return
    if (pluginUpdateExitCode !== 0) {
      var lines = String(pluginUpdateStderr.text || "").trim().split("\n")
      var reason = lines[lines.length - 1]
      pluginUpdateNote = "Update failed: " + (reason !== ""
        ? reason : "omarchy plugin update exited with " + pluginUpdateExitCode)
    } else if (String(pluginUpdateStdout.text || "").indexOf("is up to date") !== -1) {
      pluginUpdateNote = "No newer omakvn is published yet."
    }
  }

  Process {
    id: pluginUpdater
    command: root.pluginUpdateCommand
    stdout: StdioCollector {
      id: pluginUpdateStdout
      waitForEnd: true
      onStreamFinished: root.pluginUpdateEventArrived()
    }
    stderr: StdioCollector {
      id: pluginUpdateStderr
      waitForEnd: true
      onStreamFinished: root.pluginUpdateEventArrived()
    }
    onExited: function(exitCode) {
      root.pluginUpdateExitCode = exitCode
      root.pluginUpdateEventArrived()
    }
  }

  readonly property string installUrl: "https://github.com/yarikov/kvn#installation-arch-linux"
  readonly property string installCommand:
    "yay -S kvn-bin && systemctl --user enable --now kvn-tui.service"

  function openInstallPage() {
    Quickshell.execDetached(["xdg-open", root.installUrl])
    root.close()
  }

  function activateOffline() {
    if (kvn.daemonOutdated || kvn.awaitingSnapshot) openTui()
    else if (kvn.missing) openInstallPage()
    else startDaemon()
  }

  function openTui() {
    var command = 'desktop_entry="$HOME/.local/share/applications/kvn.desktop"; ' +
      'if [ -f "$desktop_entry" ] && gio launch "$desktop_entry"; then exit 0; fi; ' +
      "exec omarchy-launch-or-focus '^yarikov[.]kvn$' " +
      "'omarchy-launch-tui --app-id=yarikov.kvn kvn'"
    if (root.bar) root.bar.run(command)
    else Quickshell.execDetached(["bash", "-c", command])
    root.close()
  }

  function toggleVpn() {
    if (kvn.missing || kvn.daemonOutdated || kvn.awaitingSnapshot) {
      root.open()
      return
    }
    if (!kvn.daemonUp) {
      startDaemon()
      return
    }
    if (kvn.onboardingPending) {
      root.open()
      return
    }
    if (kvn.connected) {
      kvn.disconnectVpn()
    } else {
      var profile = lastProfile() || (kvn.profiles.length > 0 ? kvn.profiles[0] : null)
      if (profile) kvn.connectProfile(profile.id)
      else root.toggle()
    }
  }

  function modeLabel(mode) {
    for (var i = 0; i < kvn.routingModes.length; i++)
      if (kvn.routingModes[i].id === mode) return kvn.routingModes[i].name
    return mode
  }

  function cycleMode(forward) {
    var modes = kvn.routingModes.map(function(m) { return m.id })
    var idx = modes.indexOf(kvn.routingMode)
    if (idx === -1) idx = 0
    var next = modes[(idx + (forward ? 1 : modes.length - 1)) % modes.length]
    if (next !== kvn.routingMode) kvn.setRoutingMode(next)
  }

  function formatBytes(bytes) {
    var n = Number(bytes)
    if (!isFinite(n) || n < 0) n = 0
    if (n < 1024) return Math.round(n) + " B"
    if (n < 1024 * 1024) return (n / 1024).toFixed(1) + " KB"
    if (n < 1024 * 1024 * 1024) return (n / (1024 * 1024)).toFixed(1) + " MB"
    return (n / (1024 * 1024 * 1024)).toFixed(2) + " GB"
  }

  function formatRate(bytesPerSec) {
    return formatBytes(bytesPerSec) + "/s"
  }

  onPopupOpenChanged: {
    gPending = false
    if (popupOpen) {
      kvn.checkInstalled()
      cursorActive = !kvn.daemonUp || kvn.onboardingPending
      cursorIndex = rowVpnToggle
      Qt.callLater(function() {
        if (root.popupOpen) popup.focusTarget.forceActiveFocus()
      })
    }
  }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: kvn.daemonUp && kvn.connected ? "󰦝" : "󰦜"
    fontFamily: root.fontFamily
    tooltipText: {
      if (kvn.missing) return "kvn — not installed (click for setup)"
      if (kvn.daemonOutdated) return "kvn — update the daemon"
      if (kvn.awaitingSnapshot) return "kvn — waiting for daemon response"
      if (!kvn.daemonUp) return "kvn — daemon not running (click to start)"
      if (kvn.onboardingPending) return "kvn — finish onboarding (click to open)"
      var update = kvn.pluginOutdated ? " · omakvn update required" : ""
      if (kvn.connected) {
        var p = root.activeProfile()
        return "kvn — connected to " + (p ? p.name : "profile") + update
      }
      if (kvn.busy) return "kvn — connecting…" + update
      return "kvn — disconnected" + update
    }
    foreground: root.foreground
    activeColor: root.foreground
    useActiveColor: false
    active: kvn.connected
    dimmed: !kvn.connected && !kvn.busy
    onPressed: function(b) {
      if (b === Qt.LeftButton) {
        root.toggle()
      } else if (b === Qt.MiddleButton) {
        if (kvn.missing) root.open()
        else root.openTui()
      } else {
        root.toggleVpn()
      }
    }

    // Connecting: gentle opacity pulse.
    opacity: 1
    SequentialAnimation on opacity {
      running: kvn.busy
      loops: Animation.Infinite
      NumberAnimation { to: 0.35; duration: 550; easing.type: Easing.InOutQuad }
      NumberAnimation { to: 1; duration: 550; easing.type: Easing.InOutQuad }
      onRunningChanged: if (!running) button.opacity = 1
    }
  }

  KeyboardPanel {
    id: popup
    anchorItem: button
    bar: root.bar
    owner: root
    open: root.popupOpen
    focusTarget: !kvn.daemonUp ? daemonKeyCatcher
      : kvn.onboardingPending ? onboardingKeyCatcher : keyCatcher
    contentWidth: fittedContentWidth(Style.space(380))
    contentHeight: fittedContentHeight(mainColumn.implicitHeight)

    ColumnLayout {
      id: mainColumn
      anchors.fill: parent
      spacing: Style.space(12)

      // --- daemon offline ---
      ColumnLayout {
        Layout.fillWidth: true
        spacing: Style.space(10)
        visible: !kvn.daemonUp

        Text {
          Layout.fillWidth: true
          textFormat: Text.PlainText
          text: kvn.daemonOutdated
            ? "Update kvn and restart its daemon to control the VPN from the bar."
            : kvn.awaitingSnapshot
            ? "Waiting for the kvn daemon to respond."
            : kvn.missing
            ? "kvn is not installed. Install it to control the VPN from the bar:"
            : "The kvn daemon is not running. Start it to control the VPN from the bar."
          color: root.dim
          wrapMode: Text.Wrap
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
        }

        TextEdit {
          Layout.fillWidth: true
          visible: kvn.missing
          readOnly: true
          selectByMouse: true
          textFormat: TextEdit.PlainText
          text: root.installCommand
          color: root.foreground
          selectionColor: Style.selectionFillFor(root.foreground, Color.accent)
          selectedTextColor: root.foreground
          wrapMode: TextEdit.Wrap
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
        }

        Button {
          Layout.fillWidth: true
          text: kvn.daemonOutdated || kvn.awaitingSnapshot ? "Open kvn"
            : kvn.missing ? "Installation guide" : "Start daemon"
          foreground: root.foreground
          accent: Color.accent
          fontFamily: root.fontFamily
          fontSize: Style.font.heading
          bordered: true
          hasCursor: root.cursorActive
          onClicked: root.activateOffline()

          Item {
            id: daemonKeyCatcher
            width: 0
            height: 0
            focus: true
            Keys.priority: Keys.BeforeItem
            Keys.onPressed: function(event) {
              if (event.key === Qt.Key_Escape) {
                root.close()
                event.accepted = true
              } else if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) {
                var direction = (event.modifiers & Qt.ShiftModifier)
                  || event.key === Qt.Key_Backtab ? -1 : 1
                root.switchPanel(direction)
                event.accepted = true
              } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter
                         || event.key === Qt.Key_Space) {
                root.activateOffline()
                event.accepted = true
              }
            }
          }
        }
      }

      // --- first-run tour not finished: kvn owns every setting until then ---
      ColumnLayout {
        Layout.fillWidth: true
        spacing: Style.space(10)
        visible: kvn.daemonUp && kvn.onboardingPending

        Text {
          Layout.fillWidth: true
          textFormat: Text.PlainText
          text: "Finish onboarding in kvn to control the VPN from the bar."
          color: root.dim
          wrapMode: Text.Wrap
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
        }

        Button {
          Layout.fillWidth: true
          text: "Open TUI"
          foreground: root.foreground
          accent: Color.accent
          fontFamily: root.fontFamily
          fontSize: Style.font.heading
          bordered: true
          hasCursor: root.cursorActive
          onClicked: root.openTui()

          Item {
            id: onboardingKeyCatcher
            width: 0
            height: 0
            focus: true
            Keys.priority: Keys.BeforeItem
            Keys.onPressed: function(event) {
              if (event.key === Qt.Key_Escape) {
                root.close()
                event.accepted = true
              } else if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) {
                var direction = (event.modifiers & Qt.ShiftModifier)
                  || event.key === Qt.Key_Backtab ? -1 : 1
                root.switchPanel(direction)
                event.accepted = true
              } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter
                         || event.key === Qt.Key_Space || event.text === "t") {
                root.openTui()
                event.accepted = true
              }
            }
          }
        }
      }

      // --- main panel ---
      ColumnLayout {
        Layout.fillWidth: true
        Layout.fillHeight: true
        spacing: Style.space(12)
        visible: kvn.daemonUp && !kvn.onboardingPending

        // This kvn needs a newer plugin: offer omarchy's own update.
        ColumnLayout {
          Layout.fillWidth: true
          spacing: Style.space(6)
          visible: kvn.pluginOutdated

          Text {
            Layout.fillWidth: true
            textFormat: Text.PlainText
            text: kvn.requiredPluginVersion !== ""
              ? "This kvn needs omakvn " + kvn.requiredPluginVersion + " or newer."
              : "This kvn needs a newer omakvn."
            color: root.dim
            wrapMode: Text.Wrap
            font.family: root.fontFamily
            font.pixelSize: Style.font.body
          }

          Button {
            Layout.fillWidth: true
            text: pluginUpdater.running ? "Updating…" : "Update plugin"
            foreground: root.foreground
            accent: Color.accent
            fontFamily: root.fontFamily
            fontSize: Style.font.body
            bordered: true
            hasCursor: root.cursorActive && root.cursorIndex === root.rowPluginUpdate
            onHovered: function(isHovered) {
              if (isHovered) {
                root.cursorActive = true
                root.cursorIndex = root.rowPluginUpdate
              }
            }
            onClicked: root.updatePlugin()
          }

          Text {
            Layout.fillWidth: true
            visible: root.pluginUpdateNote !== ""
            textFormat: Text.PlainText
            text: root.pluginUpdateNote
            color: root.foreground
            wrapMode: Text.Wrap
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
          }
        }

        // Hero: VPN icon, current/last profile and connection toggle. Mirrors
        // the Omarchy network panel's Wi-Fi header.
        Item {
          Layout.fillWidth: true
          implicitHeight: Math.max(heroIcon.implicitHeight, heroLabels.implicitHeight, vpnSwitch.implicitHeight)

          Text {
            id: heroIcon
            textFormat: Text.PlainText
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            text: kvn.daemonUp && kvn.connected ? "󰦝" : "󰦜"
            color: kvn.connected ? root.foreground : root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.display
          }

          ToggleSwitch {
            id: vpnSwitch
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            checked: kvn.connected
            busy: kvn.busy
            enabled: kvn.connected || root.profileCount > 0
            opacity: enabled ? 1 : 0.4
            hasCursor: root.cursorActive && root.cursorIndex === root.rowVpnToggle
            foreground: root.foreground
            accent: Color.accent
            onHovered: function(isHovered) {
              if (isHovered) {
                root.cursorActive = true
                root.cursorIndex = root.rowVpnToggle
              }
            }
            onToggled: root.toggleVpn()

            PanelToolTip {
              visible: vpnSwitch.containsMouse
              text: kvn.connected ? "Disconnect VPN" : "Connect VPN"
              fontFamily: root.fontFamily
            }
          }

          Column {
            id: heroLabels
            anchors.left: heroIcon.right
            anchors.leftMargin: Style.space(14)
            anchors.right: vpnSwitch.left
            anchors.rightMargin: Style.space(12)
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(2)

            Text {
              width: parent.width
              textFormat: Text.PlainText
              text: {
                var profile = root.heroProfile()
                return profile ? profile.name : "No profiles"
              }
              color: root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.title
              font.bold: true
              elide: Text.ElideRight
            }

            Text {
              width: parent.width
              textFormat: Text.PlainText
              text: kvn.busy ? "CONNECTING…" : (kvn.connected ? "CONNECTED" : "DISCONNECTED")
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              font.bold: true
              font.letterSpacing: 1.2
              elide: Text.ElideRight
            }
          }
        }

        // Connection details grid — same shape as the Omarchy network panel.
        RowLayout {
          Layout.fillWidth: true
          spacing: Style.space(20)

          GridLayout {
            Layout.fillWidth: true
            Layout.preferredWidth: 1
            columns: 2
            rowSpacing: Style.spacing.labelGap

            InfoLabel { text: "Receiving" }
            DetailValue { text: root.formatRate(kvn.connected ? kvn.traffic.down : 0) }
            InfoLabel { text: "Downloaded" }
            DetailValue { text: root.formatBytes(kvn.connected ? kvn.traffic.downTotal : 0) }
          }

          GridLayout {
            Layout.fillWidth: true
            Layout.preferredWidth: 1
            columns: 2
            rowSpacing: Style.spacing.labelGap

            InfoLabel { text: "Sending" }
            DetailValue { text: root.formatRate(kvn.connected ? kvn.traffic.up : 0) }
            InfoLabel { text: "Uploaded" }
            DetailValue { text: root.formatBytes(kvn.connected ? kvn.traffic.upTotal : 0) }
          }
        }

        PanelSeparator {
          Layout.fillWidth: true
          foreground: root.foreground
        }

        PanelSectionHeader {
          Layout.fillWidth: true
          text: "PROFILES"
          foreground: root.foreground
          fontFamily: root.fontFamily
        }

        // profile list
        ListView {
          id: profileList
          Layout.fillWidth: true
          Layout.preferredHeight: Math.min(contentHeight, Style.space(190))
          Layout.maximumHeight: Style.space(190)
          implicitHeight: Math.min(contentHeight, Style.space(190))
          visible: root.profileCount > 0
          clip: true
          boundsBehavior: Flickable.StopAtBounds
          interactive: contentHeight > height
          spacing: Style.space(4)
          model: kvn.profiles

          ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

          delegate: CursorSurface {
            id: profileRow
            required property int index
            required property var modelData
            readonly property bool isRequested: modelData.id === kvn.pendingProfileId
            readonly property bool isPending: kvn.busy && isRequested
            readonly property bool isActive: kvn.pendingProfileId !== ""
              ? isRequested : modelData.id === kvn.activeProfileId
            readonly property int logicalIndex: root.rowProfileStart + index
            readonly property bool isCursor: root.cursorActive && root.cursorIndex === logicalIndex
            width: profileList.width
            implicitHeight: profileContent.implicitHeight + Style.spacing.rowPaddingX
            height: implicitHeight
            hasCursor: isCursor
            current: isActive
            foreground: root.foreground
            accent: Color.accent
            fill: Style.hoverFillFor(root.foreground, Color.accent)
            currentFill: Style.selectedFillFor(root.foreground, Color.accent)

            MouseArea {
              id: rowHover
              anchors.fill: parent
              hoverEnabled: true
              cursorShape: Qt.PointingHandCursor
              onContainsMouseChanged: if (containsMouse) {
                root.cursorActive = true
                root.cursorIndex = profileRow.logicalIndex
              }
              onClicked: {
                if (!profileRow.isActive) kvn.connectProfile(profileRow.modelData.id)
              }
            }

            RowLayout {
              id: profileContent
              anchors.fill: parent
              anchors.leftMargin: root.rowHorizontalPadding
              anchors.rightMargin: root.rowHorizontalPadding
              spacing: root.rowContentSpacing

              ColumnLayout {
                Layout.fillWidth: true
                spacing: Style.space(1)

                Text {
                  Layout.fillWidth: true
                  textFormat: Text.PlainText
                  text: profileRow.modelData.name
                  color: root.foreground
                  elide: Text.ElideMiddle
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.body
                }

                Text {
                  Layout.fillWidth: true
                  textFormat: Text.PlainText
                  visible: profileRow.isActive
                  text: profileRow.isPending ? "Connecting…"
                    : profileRow.isRequested ? "Disconnected" : "Connected"
                  color: root.foreground
                  elide: Text.ElideRight
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                }
              }

              Text {
                textFormat: Text.PlainText
                text: profileRow.modelData.protocol
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                visible: text !== ""
              }

              Text {
                textFormat: Text.PlainText
                text: profileRow.modelData.testing ? "…"
                  : profileRow.modelData.latencyMs === undefined ? ""
                  : profileRow.modelData.latencyMs === null ? "unreachable"
                  : profileRow.modelData.latencyMs + " ms"
                color: profileRow.modelData.latencyMs === null && !profileRow.modelData.testing ? Color.urgent : root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
              }
            }
          }

          Text {
            anchors.centerIn: parent
            textFormat: Text.PlainText
            width: parent.width - Style.space(16)
            visible: root.profileCount === 0
            text: "No profiles. Add them with `kvn` (p to paste a link)."
            color: root.dim
            wrapMode: Text.Wrap
            horizontalAlignment: Text.AlignHCenter
            font.family: root.fontFamily
            font.pixelSize: Style.font.body
          }
        }

        PanelSeparator {
          Layout.fillWidth: true
          foreground: root.foreground
        }

        PanelSectionHeader {
          Layout.fillWidth: true
          text: "SETTINGS"
          foreground: root.foreground
          fontFamily: root.fontFamily
        }

        ColumnLayout {
          Layout.fillWidth: true
          spacing: Style.space(4)

          PanelRow {
            Layout.fillWidth: true
            glyph: ""
            label: "Routing"
            valueText: root.modeLabel(kvn.routingMode)
            rowIndex: root.rowRouting
            onActivated: root.cycleMode(true)
            onStep: function(forward) { root.cycleMode(forward) }
          }

          PanelRow {
            Layout.fillWidth: true
            glyph: ""
            label: "Kill switch"
            showToggle: true
            toggleChecked: kvn.killSwitch
            toggleBusy: ksPending
            rowIndex: root.rowKillSwitch
            onActivated: {
              ksRequested = !kvn.killSwitch
              kvn.setKillSwitch(ksRequested)
              ksTimeout.restart()
            }
          }

          PanelRow {
            Layout.fillWidth: true
            glyph: ""
            label: "Auto-connect"
            showToggle: true
            toggleChecked: kvn.autoConnect
            rowIndex: root.rowAutoConnect
            onActivated: kvn.setAutoConnect(!kvn.autoConnect)
          }
        }

        PanelSeparator {
          Layout.fillWidth: true
          foreground: root.foreground
        }

        // Footer: open the full TUI
        Button {
          Layout.fillWidth: true
          text: "Open TUI"
          foreground: root.foreground
          accent: Color.accent
          fontFamily: root.fontFamily
          fontSize: Style.font.body
          bordered: true
          hasCursor: root.cursorActive && root.cursorIndex === root.rowTui
          onHovered: function(isHovered) {
            if (isHovered) {
              root.cursorActive = true
              root.cursorIndex = root.rowTui
            }
          }
          onClicked: root.openTui()

          // Hidden focus catcher for keyboard navigation. Keeping it inside
          // the button prevents it from adding another ColumnLayout gap.
          Item {
            id: keyCatcher
            width: 0
            height: 0
            focus: true
            Keys.priority: Keys.BeforeItem
            Keys.onPressed: function(event) {
            if (event.key === Qt.Key_Escape) {
              root.close()
              event.accepted = true
              return
            }
            if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) {
              var direction = (event.modifiers & Qt.ShiftModifier) || event.key === Qt.Key_Backtab ? -1 : 1
              root.switchPanel(direction)
              event.accepted = true
              return
            }
            if (!kvn.daemonUp) {
              if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                root.activateOffline()
                event.accepted = true
              }
              return
            }
            var isLowerG = event.key === Qt.Key_G
              && !(event.modifiers & Qt.ShiftModifier)
            if (!isLowerG && root.gPending) {
              root.gPending = false
            }
            if (event.key === Qt.Key_K && (event.modifiers & Qt.ShiftModifier)) {
              root.activateRow(root.rowKillSwitch)
              event.accepted = true
            } else if (event.key === Qt.Key_J || event.key === Qt.Key_Down) {
              root.moveCursor(1)
              event.accepted = true
            } else if (event.key === Qt.Key_K || event.key === Qt.Key_Up) {
              root.moveCursor(-1)
              event.accepted = true
            } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space) {
              root.activateRow(root.cursorIndex)
              event.accepted = true
            } else if (event.key === Qt.Key_L || event.key === Qt.Key_Right) {
              root.stepRow(root.cursorIndex, true)
              event.accepted = true
            } else if (event.key === Qt.Key_H || event.key === Qt.Key_Left) {
              root.stepRow(root.cursorIndex, false)
              event.accepted = true
            } else if (event.text === "G") {
              root.cursorActive = true
              root.cursorIndex = root.rowCount - 1
              root.syncCursorView()
              event.accepted = true
            } else if (isLowerG) {
              if (root.gPending) {
                root.gPending = false
                root.cursorActive = true
                root.cursorIndex = 0
                root.syncCursorView()
              } else {
                root.gPending = true
              }
              event.accepted = true
            } else if (event.text === "s") {
              if (kvn.connected) kvn.disconnectVpn()
              event.accepted = true
            } else if (event.text === "r") {
              if (kvn.connected) kvn.reconnect()
              event.accepted = true
            } else if (event.key === Qt.Key_A && (event.modifiers & Qt.ShiftModifier)) {
              root.activateRow(root.rowAutoConnect)
              event.accepted = true
            } else if (event.text === "t") {
              root.openTui()
              event.accepted = true
            }
            }
          }
        }
      }
    }
  }

  // Kill-switch toggle feedback: `busy` until the daemon confirms the new
  // state (or the request times out — a failed toggle never flips).
  property bool ksRequested: false
  property bool ksPending: kvn.killSwitch !== ksRequested && ksTimeout.running
  Timer {
    id: ksTimeout
    interval: 6000
    onTriggered: root.ksRequested = kvn.killSwitch
  }

  function moveCursor(delta) {
    if (rowCount === 0) return
    if (!cursorActive) {
      cursorActive = true
      cursorIndex = delta < 0 ? rowCount - 1 : 0
    } else {
      cursorIndex = Math.max(0, Math.min(rowCount - 1, cursorIndex + delta))
    }
    syncCursorView()
  }

  function syncCursorView() {
    if (cursorIndex >= rowProfileStart && cursorIndex < rowRouting)
      profileList.positionViewAtIndex(cursorIndex - rowProfileStart, ListView.Contain)
  }

  function activateRow(index) {
    if (index === rowPluginUpdate) {
      updatePlugin()
    } else if (index === rowVpnToggle) {
      if (!kvn.busy && (kvn.connected || profileCount > 0)) toggleVpn()
    } else if (index >= rowProfileStart && index < rowRouting) {
      var profileIndex = index - rowProfileStart
      if (kvn.profiles[profileIndex] && kvn.profiles[profileIndex].id !== kvn.activeProfileId)
        kvn.connectProfile(kvn.profiles[profileIndex].id)
    } else if (index === rowRouting) {
      cycleMode(true)
    } else if (index === rowKillSwitch) {
      ksRequested = !kvn.killSwitch
      kvn.setKillSwitch(ksRequested)
      ksTimeout.restart()
    } else if (index === rowAutoConnect) {
      kvn.setAutoConnect(!kvn.autoConnect)
    } else if (index === rowTui) {
      openTui()
    }
  }

  function stepRow(index, forward) {
    if (index === rowRouting) cycleMode(forward)
  }

  // Dim label / right-aligned value pair, styled like the Omarchy network
  // panel's connection-details grid.
  component InfoLabel: Text {
    textFormat: Text.PlainText
    color: root.foreground
    opacity: 0.6
    font.family: root.fontFamily
    font.pixelSize: Style.font.bodySmall
  }

  component DetailValue: Text {
    textFormat: Text.PlainText
    color: root.foreground
    font.family: root.fontFamily
    font.pixelSize: Style.font.bodySmall
    Layout.fillWidth: true
    horizontalAlignment: Text.AlignRight
  }

  // Selectable settings row: cycler or toggle.
  component PanelRow: CursorSurface {
    id: row
    signal activated()
    signal step(bool forward)
    property string glyph: ""
    property string label: ""
    property string valueText: ""
    property bool rowEnabled: true
    property bool showToggle: false
    property bool toggleChecked: false
    property bool toggleBusy: false
    property int rowIndex: -1
    readonly property bool isCursor: root.cursorActive && root.cursorIndex === rowIndex

    Layout.fillWidth: true
    implicitHeight: panelRowContent.implicitHeight + Style.spacing.rowPaddingX
    Layout.preferredHeight: implicitHeight
    hasCursor: isCursor
    foreground: root.foreground
    accent: Color.accent
    fill: Style.hoverFillFor(root.foreground, Color.accent)
    opacity: rowEnabled ? 1 : 0.4

    MouseArea {
      id: rowArea
      anchors.fill: parent
      hoverEnabled: true
      enabled: row.rowEnabled
      cursorShape: Qt.PointingHandCursor
      onContainsMouseChanged: if (containsMouse) {
        root.cursorActive = true
        root.cursorIndex = row.rowIndex
      }
      onClicked: row.activated()
    }

    RowLayout {
      id: panelRowContent
      anchors.fill: parent
      anchors.leftMargin: root.rowHorizontalPadding
      anchors.rightMargin: root.rowHorizontalPadding
      spacing: root.rowContentSpacing

      Text {
        id: rowGlyph
        textFormat: Text.PlainText
        text: row.glyph
        visible: row.glyph !== ""
        color: root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
      }

      Text {
        id: rowLabel
        Layout.fillWidth: true
        textFormat: Text.PlainText
        text: row.label
        color: root.foreground
        elide: Text.ElideMiddle
        font.family: root.fontFamily
        font.pixelSize: Style.font.body
      }

      // The cycled value gives way to the label: it takes what the glyph and
      // the full label leave, and a long value loses its end, not the arrows.
      TextMetrics {
        id: cyclerArrows
        font: rowValue.font
        text: "‹  ›"
      }

      TextMetrics {
        id: cyclerValue
        font: rowValue.font
        text: row.valueText
        elide: Text.ElideRight
        elideWidth: Math.max(0, rowValue.Layout.maximumWidth - cyclerArrows.advanceWidth)
      }

      Text {
        id: rowValue
        Layout.maximumWidth: Math.max(0, panelRowContent.width
          - (rowGlyph.visible ? rowGlyph.implicitWidth + panelRowContent.spacing : 0)
          - rowLabel.implicitWidth - panelRowContent.spacing)
        textFormat: Text.PlainText
        visible: !row.showToggle && row.valueText !== ""
        text: "‹ " + cyclerValue.elidedText + " ›"
        color: root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.body
      }

      ToggleSwitch {
        visible: row.showToggle
        checked: row.toggleChecked
        busy: row.toggleBusy
        interactive: false
        foreground: root.foreground
        accent: Color.accent
        onToggled: row.activated()
      }
    }
  }
}
