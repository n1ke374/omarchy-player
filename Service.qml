import QtQuick
import Quickshell
import Quickshell.Wayland
import Quickshell.Services.Mpris
import Quickshell.Services.Pipewire
import qs.Commons

// A player that lives on the wallpaper: one layer-shell surface at the bottom
// layer, so it sits under every window and only shows on an empty desktop.
Item {
  id: root

  property var shell: null

  readonly property var players: Mpris.players ? Mpris.players.values : []

  // The player shown when nothing is playing: the last one that did, so a
  // paused track stays on the desktop instead of the widget flickering away.
  property string stickyKey: ""

  function playerKey(player) {
    return player ? String(player.dbusName || player.desktopEntry || player.identity || "") : ""
  }

  // A player with no title and no artist is a browser holding an idle tab.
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
    var player = activePlayer
    if (player && player.isPlaying) {
      var key = playerKey(player)
      if (key && stickyKey !== key) stickyKey = key
    }
    syncPosition(player && player.positionSupported ? player.position : 0)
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

  // -------------------------------------------------------------------- peaks
  // The sink's own level, not the player's: browsers play through one stream
  // for every tab, so the output is the only place that knows what is heard.
  readonly property var sinkNode: Pipewire.defaultAudioSink
  property real rawLevel: 0
  property real level: 0

  PwObjectTracker { objects: root.sinkNode ? [root.sinkNode] : [] }

  PwNodePeakMonitor {
    id: peakMonitor
    node: root.sinkNode
    enabled: root.playing
    onPeakChanged: root.rawLevel = peak
  }

  Timer {
    id: levelTimer
    interval: 33
    repeat: true
    // Keep easing for a moment after the pause, so the glow does not snap off.
    running: root.playing || root.level > 0.01
    onTriggered: {
      var target = root.playing ? Math.min(1, root.rawLevel / 0.7) : 0
      var rise = target > root.level ? 0.5 : 0.12
      root.level = root.level + (target - root.level) * rise
      if (!root.playing && root.level < 0.012) root.level = 0
    }
  }

  // ------------------------------------------------------------------ window
  // Desktop-widget options live in this plugin's bar layout entry (written by
  // the settings panel in the bar popup): desktopMonitor — "" for every
  // screen or a screen name, desktopOpacity — 0.2..1.
  function findEntry() {
    var cfg = shell && shell.barConfig ? shell.barConfig : null
    if (!cfg || !cfg.layout) return ({})
    var sections = ["left", "center", "right", "centerBegin", "centerEnd", "tray"]
    for (var s = 0; s < sections.length; s++) {
      var arr = cfg.layout[sections[s]]
      if (!Array.isArray(arr)) continue
      for (var i = 0; i < arr.length; i++) {
        if (arr[i] && String(arr[i].id) === "n1ke374.deskplayer") return arr[i]
      }
    }
    return ({})
  }

  readonly property string desktopMonitor: {
    var e = root.findEntry()
    return e && e.desktopMonitor !== undefined && e.desktopMonitor !== null ? String(e.desktopMonitor) : ""
  }

  readonly property real desktopOpacity: {
    var e = root.findEntry()
    var v = e && e.desktopOpacity !== undefined && e.desktopOpacity !== null ? Number(e.desktopOpacity) : 1
    if (!isFinite(v)) v = 1
    return Math.max(0.2, Math.min(1, v))
  }

  function monitorAllowed(screen) {
    if (root.desktopMonitor === "" || root.desktopMonitor === "all") return true
    return String(screen && screen.name ? screen.name : "") === root.desktopMonitor
  }

  // The card stays on the desktop whether or not something is playing; with
  // no track it shows the idle state instead of disappearing.
  readonly property bool shouldShow: true
  property bool present: true

  Variants {
    model: Quickshell.screens

    PanelWindow {
      id: win
      required property var modelData
      screen: modelData

      // One card per allowed monitor: every screen gets its own corner widget.
      visible: root.present && root.monitorAllowed(win.modelData)
      color: "transparent"

      WlrLayershell.namespace: "n1ke374-deskplayer"
      WlrLayershell.layer: WlrLayer.Bottom
      WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
      exclusionMode: ExclusionMode.Ignore

      anchors { bottom: true; right: true }
      margins { bottom: Style.space(24); right: Style.space(24) }

      implicitWidth: card.implicitWidth
      implicitHeight: card.implicitHeight

      // The window is exactly the card, so it takes the pointer everywhere.
      mask: Region { item: card.surface }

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
        shown: root.shouldShow
        opacity: root.desktopOpacity

        canToggle: root.canToggle
        canNext: root.canNext
        canPrevious: root.canPrevious
        canSeek: root.canSeek

        onPlayPauseRequested: ipc.playPause()
        onNextRequested: ipc.next()
        onPreviousRequested: ipc.previous()
        onSeekRequested: function(ratio) { ipc.seek(ratio) }
      }
    }
  }

  // Called by the bar mini-player (it reaches this service through the shell).
  function toggle() { return ipc.playPause() }
  function nextTrack() { return ipc.next() }
  function prevTrack() { return ipc.previous() }
  function seekTo(ratio) { return ipc.seek(ratio) }

  // ---------------------------------------------------------------------- ipc
  ShellIpc {
    id: ipc
    target: "deskplayer"

    function status(): string {
      return JSON.stringify({
        hasTrack: root.hasTrack,
        playing: root.playing,
        shown: root.shouldShow,
        present: root.present,
        title: root.title,
        artist: root.artist,
        album: root.album,
        hasArt: root.artUrl !== "",
        level: Math.round(root.level * 1000) / 1000,
        rawLevel: Math.round(root.rawLevel * 1000) / 1000,
        progress: Math.round(root.progress * 1000) / 1000,
        position: Math.round(root.positionSec * 10) / 10,
        length: Math.round(root.lengthSec * 10) / 10,
        canGoNext: root.canNext,
        canGoPrevious: root.canPrevious,
        canToggle: root.canToggle,
        canSeek: root.canSeek
      })
    }

    function playPause(): string {
      var player = root.activePlayer
      if (!player) return "no-player"
      if (player.isPlaying && player.canPause) {
        player.pause()
        return "ok"
      }
      if (!player.isPlaying && player.canPlay) {
        player.play()
        return "ok"
      }
      if (player.canTogglePlaying) {
        player.togglePlaying()
        return "ok"
      }
      return "unhandled"
    }

    function next(): string {
      var player = root.activePlayer
      if (!player || !player.canGoNext) return "unhandled"
      player.next()
      return "ok"
    }

    function previous(): string {
      var player = root.activePlayer
      if (!player || !player.canGoPrevious) return "unhandled"
      player.previous()
      return "ok"
    }

    function seek(ratio: string): string {
      var player = root.activePlayer
      if (!player || !player.canSeek || !(root.lengthSec > 0)) return "unhandled"
      var r = Math.max(0, Math.min(1, Number(ratio)))
      var target = r * root.lengthSec
      player.seek(target - root.positionSec)
      root.syncPosition(target)
      return "ok"
    }

    function ping(): string {
      return "ok"
    }

    function debug(): string {
      var out = []
      var list = root.players
      for (var i = 0; i < list.length; i++) {
        var p = list[i]
        out.push({
          dbus: p.dbusName,
          ident: p.identity,
          title: p.trackTitle,
          artist: p.trackArtist,
          state: p.playbackState,
          playing: p.isPlaying,
          position: p.position,
          length: p.length,
          art: String(p.trackArtUrl).slice(0, 40)
        })
      }
      return JSON.stringify({ count: list.length, players: out, active: root.playerKey(root.activePlayer) }, null, 1)
    }
  }
}
