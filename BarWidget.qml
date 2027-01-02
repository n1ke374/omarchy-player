import QtQuick
import QtQuick.Effects
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import Quickshell.Services.Mpris
import Quickshell.Services.Pipewire
import qs.Ui
import qs.Commons
import qs.Commons as Commons

// Mini player in the bar: cover, title, play/pause and a progress line. A
// click on it drops the full card out from under the widget. The widget
// carries its own player state (the same selection rules as Service.qml), so
// it works on any bar host — the built-in bar and replacement bars alike.
BarWidget {
  id: root
  moduleName: "n1ke374.deskplayer"

  // ------------------------------------------------------------------ player
  readonly property var players: Mpris.players ? Mpris.players.values : []
  property string stickyKey: ""

  function playerKey(player) {
    return player ? String(player.dbusName || player.desktopEntry || player.identity || "") : ""
  }

  function playerHasTrack(player) {
    return !!(player && (player.trackTitle || player.trackArtist))
  }

  readonly property var activePlayer: {
    var list = []
    for (var i = 0; i < players.length; i++) {
      if (playerHasTrack(players[i])) list.push(players[i])
    }
    if (list.length === 0) return null
    for (var a = 0; a < list.length; a++) {
      if (list[a].isPlaying) return list[a]
    }
    for (var b = 0; b < list.length; b++) {
      if (playerKey(list[b]) === stickyKey) return list[b]
    }
    return list[0]
  }

  onActivePlayerChanged: {
    var p = activePlayer
    if (p && p.isPlaying) {
      var key = playerKey(p)
      if (key && stickyKey !== key) stickyKey = key
    }
    syncPosition(p && p.positionSupported ? p.position : 0)
  }

  readonly property string title: activePlayer ? String(activePlayer.trackTitle || "") : ""
  readonly property string artist: activePlayer ? String(activePlayer.trackArtist || "") : ""
  readonly property string album: activePlayer ? String(activePlayer.trackAlbum || "") : ""
  readonly property string artUrl: activePlayer ? String(activePlayer.trackArtUrl || "") : ""
  readonly property bool hasTrack: activePlayer !== null
  readonly property bool playing: activePlayer ? !!activePlayer.isPlaying : false

  // MPRIS players are not required to push Position changes (Chromium, and
  // Yandex Music inside it, does not), so the position is clocked locally
  // from the last value the player reported and re-synced whenever it does
  // report one (track change, seek, state change). Without this the progress
  // bar and the time label froze until some player event happened to update
  // the cached position.
  property real positionSec: 0
  property real lengthSec: activePlayer && activePlayer.length > 0 ? activePlayer.length : 0
  property double clockAt: 0

  readonly property bool canToggle: activePlayer ? !!(activePlayer.canTogglePlaying || activePlayer.canPlay || activePlayer.canPause) : false
  readonly property bool canNext: activePlayer ? !!activePlayer.canGoNext : false
  readonly property bool canPrevious: activePlayer ? !!activePlayer.canGoPrevious : false
  readonly property bool canSeek: activePlayer ? !!activePlayer.canSeek : false

  property real progress: 0

  function refreshProgress() {
    if (!activePlayer || !(lengthSec > 0)) {
      progress = 0
      return
    }
    progress = Math.max(0, Math.min(1, positionSec / lengthSec))
  }

  function syncPosition(pos) {
    var v = Number(pos)
    if (!isFinite(v) || v < 0) v = 0
    if (lengthSec > 0) v = Math.min(v, lengthSec)
    positionSec = v
    clockAt = Date.now()
    refreshProgress()
  }

  function tickClock() {
    if (!root.playing || !(lengthSec > 0)) return
    var now = Date.now()
    var dt = Math.max(0, Math.min(2, (now - clockAt) / 1000))
    clockAt = now
    positionSec = Math.min(lengthSec, positionSec + dt)
    refreshProgress()
  }

  onPlayingChanged: {
    clockAt = Date.now()
    refreshProgress()
  }

  Timer {
    id: positionTimer
    interval: 200
    repeat: true
    running: root.playing
    onTriggered: root.tickClock()
  }

  Connections {
    target: root.activePlayer
    ignoreUnknownSignals: true
    function onTrackTitleChanged() {
      root.syncPosition(root.activePlayer && root.activePlayer.positionSupported ? root.activePlayer.position : 0)
    }
    function onPositionChanged() {
      if (root.activePlayer && root.activePlayer.positionSupported)
        root.syncPosition(root.activePlayer.position)
    }
  }

  // Peak level of the audio sink, for the equaliser in the popup card.
  readonly property var sinkNode: Pipewire.defaultAudioSink
  property real rawLevel: 0
  property real level: 0

  PwObjectTracker { objects: root.sinkNode ? [root.sinkNode] : [] }

  PwNodePeakMonitor {
    node: root.sinkNode
    enabled: root.playing
    onPeakChanged: root.rawLevel = peak
  }

  Timer {
    interval: 33
    repeat: true
    running: root.playing || root.level > 0.01
    onTriggered: {
      var target = root.playing ? Math.min(1, root.rawLevel / 0.7) : 0
      var rise = target > root.level ? 0.5 : 0.12
      root.level = root.level + (target - root.level) * rise
      if (!root.playing && root.level < 0.012) root.level = 0
    }
  }

  // ----------------------------------------------------------------- actions
  function toggle() {
    var p = activePlayer
    if (!p) return
    if (p.isPlaying && p.canPause) p.pause()
    else if (!p.isPlaying && p.canPlay) p.play()
    else if (p.canTogglePlaying) p.togglePlaying()
  }
  function nextTrack() { if (activePlayer && activePlayer.canGoNext) activePlayer.next() }
  function prevTrack() { if (activePlayer && activePlayer.canGoPrevious) activePlayer.previous() }
  function seekTo(ratio) {
    var p = activePlayer
    if (!p || !p.canSeek || !(lengthSec > 0)) return
    var r = Math.max(0, Math.min(1, Number(ratio)))
    p.seek(r * lengthSec - positionSec)
    syncPosition(r * lengthSec)
  }

  // ------------------------------------------------------------------- popup
  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  property bool popupOpen: false
  property bool settingsOpen: false
  function close() { popupOpen = false; settingsOpen = false }
  function closeForPopoutSwitch() { close() }

  // ---------------------------------------------------------------- settings
  // Stored in this plugin's bar layout entry (shell.json) and edited by the
  // panel under the popup card; Service.qml reads the same keys for the
  // desktop widget.
  // The injected `settings` object is not refreshed synchronously after an
  // inline write (the bar reloads its config a beat later), so the chips and
  // the slider kept showing the old value while the change had already been
  // saved. Keep a local overlay with what we just wrote and drop it once the
  // host catches up (or after an outside change, e.g. a CLI `bar set`).
  property var localCfg: ({})

  function cfgValue(key, fallback) {
    if (localCfg && localCfg[key] !== undefined) return localCfg[key]
    var v = setting(key, fallback)
    return v === undefined || v === null ? fallback : v
  }

  // Deferred: writing localCfg synchronously inside onSettingsChanged ran while
  // desktopOpacity was still being evaluated off the same settings change and
  // tripped a binding-loop warning.
  onSettingsChanged: Qt.callLater(root.syncLocalCfg)

  function syncLocalCfg() {
    var caughtUp = true
    for (var k in localCfg) {
      if (String(localCfg[k]) !== String(settings ? settings[k] : "")) caughtUp = false
    }
    if (caughtUp) localCfg = ({})
  }

  readonly property string desktopMonitor: String(cfgValue("desktopMonitor", ""))
  readonly property real desktopOpacity: {
    var v = Number(cfgValue("desktopOpacity", 1))
    if (!isFinite(v)) v = 1
    return Math.max(0.2, Math.min(1, v))
  }

  function saveSetting(key, value) {
    var next = {}
    for (var k in settings) if (k !== "id") next[k] = settings[k]
    for (var k2 in localCfg) next[k2] = localCfg[k2]
    next[key] = value
    localCfg = next
    if (bar && bar.shell && typeof bar.shell.updateEntryInline === "function") {
      var ok = bar.shell.updateEntryInline("n1ke374.deskplayer", next)
      if (ok !== false && ok !== null && ok !== undefined) return
    }
    if (bar && typeof bar.run === "function") {
      bar.run("omarchy bar set n1ke374.deskplayer " + key + " " + JSON.stringify(value) + " --json")
    }
  }

  function setDesktopOpacity(v) {
    var n = Math.max(0.2, Math.min(1, Math.round(Number(v) * 100) / 100))
    if (Math.abs(n - desktopOpacity) < 0.005) return
    saveSetting("desktopOpacity", n)
  }

  readonly property var monitorOptions: {
    var out = [{ key: "", label: strings.t("settings.allMonitors") }]
    var screens = Quickshell.screens || []
    for (var i = 0; i < screens.length; i++) {
      var name = String(screens[i].name || "")
      if (name) out.push({ key: name, label: name })
    }
    return out
  }

  // Deliberately not bar.requestPopout(root): the built-in bar draws its
  // accent "panel open" underline for the widget that owns activePopout. The
  // popup here is its own layer window with its own focus grab, so the bar
  // does not need to know about it.
  onPopupOpenChanged: {
    if (popupOpen) updatePopupPos()
    else settingsOpen = false
  }


  implicitWidth: content.width + Style.space(16)
  implicitHeight: barSize

  // Whole-widget click target: opens / closes the card. The play button below
  // is declared later, so its own MouseArea sits on top and takes its clicks.
  MouseArea {
    id: widgetMouse
    anchors.fill: parent
    hoverEnabled: true
    cursorShape: Qt.PointingHandCursor
    onClicked: root.popupOpen = !root.popupOpen
    onWheel: function(wheel) {
      if (wheel.angleDelta.y > 0) root.prevTrack()
      else if (wheel.angleDelta.y < 0) root.nextTrack()
    }
    onEntered: if (root.bar && typeof root.bar.showTooltip === "function")
      root.bar.showTooltip(root, root.hasTrack ? (root.title + (root.artist ? " — " + root.artist : "")) : strings.t("idle.title"))
    onExited: if (root.bar && typeof root.bar.hideTooltip === "function") root.bar.hideTooltip(root)
  }

  Item {
    id: content
    anchors.centerIn: parent
    width: row.implicitWidth
    height: row.implicitHeight

    Row {
      id: row
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(6)

      // Cover thumbnail, or a music glyph when there is no art.
      Item {
        width: Style.space(20)
        height: Style.space(20)
        anchors.verticalCenter: parent.verticalCenter

        Rectangle {
          anchors.fill: parent
          radius: Style.space(5)
          color: Util.alpha(root.bar.barForeground, 0.12)
        }

        Image {
          id: miniArt
          anchors.fill: parent
          anchors.margins: 1
          visible: root.artUrl !== "" && status === Image.Ready
          source: root.artUrl
          sourceSize.width: 40
          sourceSize.height: 40
          fillMode: Image.PreserveAspectCrop
          asynchronous: true
          cache: false
          layer.enabled: true
          layer.effect: MultiEffect {
            maskEnabled: true
            maskSource: miniMask
            maskThresholdMin: 0.5
            maskSpreadAtMin: 0.5
          }
        }

        Text {
          anchors.centerIn: parent
          visible: !miniArt.visible
          text: root.hasTrack ? "󰎇" : "󰝚"
          textFormat: Text.PlainText
          font.family: root.bar.fontFamily
          font.pixelSize: Style.font.iconSmall
          color: Util.alpha(root.bar.barForeground, 0.8)
        }
      }

      Rectangle {
        id: miniMask
        width: Style.space(20)
        height: Style.space(20)
        radius: Style.space(5)
        visible: false
        layer.enabled: true
      }

      Text {
        id: label
        anchors.verticalCenter: parent.verticalCenter
        textFormat: Text.PlainText
        text: root.hasTrack ? root.title : strings.t("idle.title")
        elide: Text.ElideRight
        width: Math.min(Style.space(150), implicitWidth)
        font.family: root.bar.fontFamily
        font.pixelSize: Style.font.body
        color: root.hasTrack ? root.bar.barForeground : Qt.darker(root.bar.barForeground, 1.45)
      }

      // Play / pause without opening the card.
      Item {
        visible: root.hasTrack
        width: Style.space(20)
        height: Style.space(20)
        anchors.verticalCenter: parent.verticalCenter

        Rectangle {
          anchors.fill: parent
          radius: height / 2
          color: Util.alpha(root.bar.barForeground, playMouse.containsMouse ? 0.16 : 0.0)
          Behavior on color { ColorAnimation { duration: Style.duration(120) } }
        }

        Text {
          anchors.centerIn: parent
          text: root.playing ? "󰏤" : "󰐊"
          textFormat: Text.PlainText
          font.family: root.bar.fontFamily
          font.pixelSize: Style.font.iconSmall
          color: root.bar.barForeground
        }

        MouseArea {
          id: playMouse
          anchors.fill: parent
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          onClicked: root.toggle()
        }
      }
    }
  }

  // Thin progress line along the bottom of the widget.
  Rectangle {
    visible: root.hasTrack
    anchors.horizontalCenter: parent.horizontalCenter
    anchors.bottom: parent.bottom
    anchors.bottomMargin: Style.space(1)
    width: content.width
    height: Math.max(1, Style.space(2))
    radius: height / 2
    color: Util.alpha(root.bar.barForeground, 0.18)

    Rectangle {
      width: parent.width * Math.max(0, Math.min(1, root.progress))
      height: parent.height
      radius: height / 2
      color: root.bar.barForeground
    }
  }

  // ------------------------------------------------------------------- card
  // A layer-shell window of our own rather than PopupCard: on the Liminal bar
  // the frame adopts PopupCard into its own panel (which drew a square frame
  // behind our rounded card), while a plain anchored popup never mapped there.
  // This window is placed under the widget in screen coordinates and works on
  // any bar host.
  readonly property int popupGap: Style.space(6)
  readonly property int settingsPanelHeight: Style.space(86)
  property int popupX: 0
  property int popupY: 0

  function updatePopupPos() {
    var win = root.QsWindow.window
    if (!win || !win.screen) return
    // Layer margins are relative to the window's own screen, so the position
    // stays local: adding screen.x/y pushed the popup off the right edge of a
    // secondary monitor.
    var sw = Number(win.screen.width) || 0
    var w = holder.width
    var p = win.contentItem.mapFromItem(root, 0, 0)
    var x = p.x + root.width / 2 - w / 2
    if (sw > 0) {
      // When the card is wider than the widget, hugging the screen edge looks
      // off: align its left edge (or right, near the right edge) to the widget.
      if (x < Style.gapsOut) x = p.x
      if (x + w > sw - Style.gapsOut) x = p.x + root.width - w
      x = Math.max(Style.gapsOut, Math.min(x, sw - w - Style.gapsOut))
    }
    popupX = Math.round(x)
    popupY = Math.round(p.y + root.height + popupGap)
  }

  PanelWindow {
    id: popupWin
    visible: root.popupOpen || holder.reveal > 0.001
    color: "transparent"

    screen: root.QsWindow.window ? root.QsWindow.window.screen : null
    WlrLayershell.namespace: "n1ke374-deskplayer-popup"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
    exclusionMode: ExclusionMode.Ignore

    anchors { top: true; left: true }
    margins { top: root.popupY; left: root.popupX }
    // Fixed size for the card plus the settings panel. Resizing the layer
    // surface while the panel animated (height changing every frame) made the
    // open/close of the settings look stepped and jumpy; now only the
    // contents animate and the window never moves.
    implicitWidth: cardBox.width
    implicitHeight: cardBox.height + Style.space(8) + root.settingsPanelHeight

    // Only the visible parts take the pointer: the card, plus the panel area
    // while the settings are out.
    mask: Region {
      item: inputArea
      x: 0
      y: 0
      width: inputArea.width
      height: inputArea.height
    }

    Item {
      id: inputArea
      width: cardBox.width
      height: cardBox.height + ((root.settingsOpen || settingsCard.show > 0.01) ? Style.space(8) + root.settingsPanelHeight : 0)
      opacity: 0
    }

    HyprlandFocusGrab {
      active: root.popupOpen
      windows: root.QsWindow.window ? [popupWin, root.QsWindow.window] : [popupWin]
      onCleared: root.close()
    }

    // Slides out from under the bar widget: fades in while dropping a few
    // pixels, and leaves faster than it arrives.
    Item {
      id: holder
      width: cardBox.width
      height: cardBox.height + Style.space(8) + root.settingsPanelHeight
      onWidthChanged: if (root.popupOpen) root.updatePopupPos()

      property real reveal: root.popupOpen ? 1 : 0
      opacity: reveal
      scale: 0.97 + 0.03 * reveal
      transformOrigin: Item.Top
      y: (1 - reveal) * -Style.space(6)

      // One animated driver (reveal); opacity/scale/y are plain bindings to it.
      // Giving each of them its own Behavior restarted four animations every
      // frame against the moving reveal value, which made the close stutter.
      Behavior on reveal {
        NumberAnimation { duration: Style.duration(root.popupOpen ? 180 : 120); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut }
      }

      Item {
        id: cardBox
        width: card.implicitWidth
        height: card.implicitHeight

        DeskCard {
          id: card
          anchors.fill: parent

          title: root.title
          artist: root.artist
          album: root.album
          artUrl: root.artUrl
          hasTrack: root.hasTrack
          playing: root.playing
          progress: root.progress
          position: root.positionSec
          length: root.lengthSec
          level: root.level
          shown: true

          canToggle: root.canToggle
          canNext: root.canNext
          canPrevious: root.canPrevious
          canSeek: root.canSeek

          showSettingsButton: true
          onSettingsRequested: root.settingsOpen = !root.settingsOpen
          onPlayPauseRequested: root.toggle()
          onNextRequested: root.nextTrack()
          onPreviousRequested: root.prevTrack()
          onSeekRequested: function(ratio) { root.seekTo(ratio) }
        }
      }

      // Settings panel: drops out under the card while the gear is on. Its
      // own reveal drives opacity and the short slide; the window stays put.
      Rectangle {
        id: settingsCard
        x: 0
        y: cardBox.height + Style.space(8) - (1 - show) * Style.space(8)
        width: cardBox.width
        height: root.settingsPanelHeight
        radius: Style.space(16)
        color: Util.alpha(Commons.Color.background, 0.92)
        border.width: Math.max(1, Style.space(1))
        border.color: Util.alpha(Commons.Color.foreground, 0.12)

        property real show: root.settingsOpen ? 1 : 0
        visible: show > 0.005
        opacity: show
        Behavior on show {
          NumberAnimation { duration: Style.duration(root.settingsOpen ? 180 : 120); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut }
        }

        Column {
          id: settingsCol
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.top: parent.top
          anchors.leftMargin: Style.space(16)
          anchors.rightMargin: Style.space(16)
          anchors.topMargin: Style.space(14)
          spacing: Style.space(10)

          Row {
            width: parent.width
            spacing: Style.space(8)

            Text {
              width: Style.space(96)
              anchors.verticalCenter: parent.verticalCenter
              text: strings.t("settings.monitor")
              textFormat: Text.PlainText
              elide: Text.ElideRight
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
              color: Util.alpha(Commons.Color.foreground, 0.55)
            }

            Repeater {
              model: root.monitorOptions

              delegate: Rectangle {
                required property var modelData
                readonly property bool selected: (root.desktopMonitor || "") === modelData.key
                width: chipLabel.implicitWidth + Style.space(20)
                height: Style.space(24)
                radius: height / 2
                color: Util.alpha(Commons.Color.accent, selected ? 0.24 : (chipMouse.containsMouse ? 0.12 : 0.05))
                border.width: Math.max(1, Style.space(1))
                border.color: Util.alpha(Commons.Color.accent, selected ? 0.85 : 0.0)

                Behavior on color { ColorAnimation { duration: Style.duration(120) } }

                Text {
                  id: chipLabel
                  anchors.centerIn: parent
                  text: modelData.label
                  textFormat: Text.PlainText
                  font.family: Style.font.family
                  font.pixelSize: Style.font.bodySmall
                  color: selected ? Commons.Color.accent : Util.alpha(Commons.Color.foreground, 0.78)
                }

                MouseArea {
                  id: chipMouse
                  anchors.fill: parent
                  hoverEnabled: true
                  cursorShape: Qt.PointingHandCursor
                  onClicked: root.saveSetting("desktopMonitor", modelData.key)
                }
              }
            }
          }

          Row {
            width: parent.width
            spacing: Style.space(8)

            Text {
              width: Style.space(96)
              anchors.verticalCenter: parent.verticalCenter
              text: strings.t("settings.opacity")
              textFormat: Text.PlainText
              elide: Text.ElideRight
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
              color: Util.alpha(Commons.Color.foreground, 0.55)
            }

            Item {
              id: opacityTrack
              width: parent.width - Style.space(96) - Style.space(8) - Style.space(40)
              height: Style.space(24)
              anchors.verticalCenter: parent.verticalCenter

              readonly property real ratio: (root.desktopOpacity - 0.2) / 0.8

              Rectangle {
                anchors.verticalCenter: parent.verticalCenter
                width: parent.width
                height: Style.space(4)
                radius: height / 2
                color: Util.alpha(Commons.Color.foreground, 0.14)
              }

              Rectangle {
                anchors.verticalCenter: parent.verticalCenter
                width: Math.max(0, Math.min(1, opacityTrack.ratio)) * parent.width
                height: Style.space(4)
                radius: height / 2
                color: Util.alpha(Commons.Color.accent, 0.9)
              }

              Rectangle {
                anchors.verticalCenter: parent.verticalCenter
                x: Math.max(0, Math.min(1, opacityTrack.ratio)) * (parent.width - width)
                width: opacityMouse.pressed || opacityMouse.containsMouse ? Style.space(14) : Style.space(11)
                height: width
                radius: width / 2
                color: Commons.Color.accent
                Behavior on width { NumberAnimation { duration: Style.duration(120) } }
              }

              MouseArea {
                id: opacityMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                preventStealing: true
                function apply(mx) {
                  var r = Math.max(0, Math.min(1, mx / width))
                  root.setDesktopOpacity(0.2 + r * 0.8)
                }
                onPressed: function(mouse) { apply(mouse.x) }
                onPositionChanged: function(mouse) { if (pressed) apply(mouse.x) }
              }
            }

            Text {
              width: Style.space(40)
              anchors.verticalCenter: parent.verticalCenter
              horizontalAlignment: Text.AlignRight
              text: Math.round(root.desktopOpacity * 100) + "%"
              textFormat: Text.PlainText
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
              color: Util.alpha(Commons.Color.foreground, 0.72)
            }
          }
        }
      }
    }
  }
}
