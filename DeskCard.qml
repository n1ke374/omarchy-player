import QtQuick
import QtQuick.Effects
import qs.Commons
import qs.Commons as Commons

// The card itself: pure presentation, no player. Everything it knows arrives
// as a property, so it can be rendered on its own with made-up data.
Item {
  id: root

  // -------------------------------------------------------------------- data
  property string title: ""
  property string artist: ""
  property string album: ""
  property string artUrl: ""
  property bool hasTrack: false
  property bool playing: false
  property real progress: 0
  // Seconds, for the time label.
  property real position: 0
  property real length: 0
  // 0..1, already smoothed by the service: how loud the output is right now.
  property real level: 0
  property bool shown: true

  property bool canToggle: true
  property bool canNext: true
  property bool canPrevious: true
  property bool canSeek: true
  // The bar popup shows a gear that opens its settings panel.
  property bool showSettingsButton: false

  signal playPauseRequested()
  signal nextRequested()
  signal previousRequested()
  signal seekRequested(real ratio)
  signal settingsRequested()

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  // ----------------------------------------------------------------- metrics
  readonly property color fg: Commons.Color.foreground
  readonly property color bg: Commons.Color.background
  readonly property color themeAccent: Commons.Color.accent
  // Every accent in the card (top line, equaliser, progress, glass gradient)
  // follows the album art; a grey cover or an unreadable URL keeps the theme's.
  readonly property color accent: artProbe.sampled.a > 0 ? artProbe.sampled : root.themeAccent

  readonly property int cardW: Style.space(420)
  readonly property int cardH: Style.space(152)
  readonly property int pad: Style.space(16)
  readonly property int artSize: Style.space(100)
  // The system rounding is 0 in this theme, which left the glass square; the
  // card carries its own rounding unless the theme asks for a rounder one.
  readonly property int radius: Math.max(Style.space(16), Style.cornerRadius)
  readonly property int artRadius: Math.max(Style.space(5), Math.round(root.radius * 0.45))
  readonly property int eqH: Style.space(12)
  readonly property int progressY: root.cardH - Style.space(11)

  readonly property real amp: Math.max(0, Math.min(1, level))

  // Drag-to-seek preview: while the user holds the bar, draw the finger
  // position instead of the player's own progress.
  property bool dragging: false
  property real dragRatio: 0
  readonly property real displayRatio: dragging ? dragRatio : Math.max(0, Math.min(1, progress))

  implicitWidth: root.cardW
  implicitHeight: root.cardH

  // The card's own rectangle, for the window's input mask.
  property alias surface: surfaceRect

  function pad2(n) { return n < 10 ? "0" + n : String(n) }

  function fmt(sec) {
    if (!isFinite(sec) || sec < 0) sec = 0
    var s = Math.floor(sec)
    var m = Math.floor(s / 60)
    var h = Math.floor(m / 60)
    if (h > 0) return h + ":" + pad2(m % 60) + ":" + pad2(s % 60)
    return m + ":" + pad2(s % 60)
  }


  // ------------------------------------------------------------- cover accent
  // The cover is sampled down to 24x24; saturated pixels are averaged, then
  // saturation and value are normalised so every cover yields an accent of
  // the same weight.
  function coverColor(data) {
    var wr = 0, wg = 0, wb = 0, ws = 0
    for (var i = 0; i < data.length; i += 4) {
      if (data[i + 3] < 128) continue
      var r = data[i] / 255, g = data[i + 1] / 255, b = data[i + 2] / 255
      var mx = Math.max(r, g, b), mn = Math.min(r, g, b)
      var v = mx
      var s = mx > 0 ? (mx - mn) / mx : 0
      var w = 0.1 + s * s * (0.25 + 0.75 * v)
      wr += r * w; wg += g * w; wb += b * w; ws += w
    }
    if (ws <= 0) return null
    var R = wr / ws, G = wg / ws, B = wb / ws
    var hi = Math.max(R, G, B), lo = Math.min(R, G, B), d = hi - lo
    if (hi <= 0 || d / hi < 0.12) return null
    var h = 0
    if (d > 0.000001) {
      if (hi === R) h = ((G - B) / d) % 6
      else if (hi === G) h = (B - R) / d + 2
      else h = (R - G) / d + 4
      h /= 6
      if (h < 0) h += 1
    }
    var sat = Math.min(0.9, Math.max(0.55, (d / hi) * 1.25 + 0.15))
    var val = 0.9
    var k = Math.floor(h * 6), f = h * 6 - k
    var p = val * (1 - sat), q = val * (1 - f * sat), t = val * (1 - (1 - f) * sat)
    var rr, gg, bb
    switch (k % 6) {
      case 0: rr = val; gg = t; bb = p; break
      case 1: rr = q; gg = val; bb = p; break
      case 2: rr = p; gg = val; bb = t; break
      case 3: rr = p; gg = q; bb = val; break
      case 4: rr = t; gg = p; bb = val; break
      default: rr = val; gg = p; bb = q
    }
    return Qt.rgba(rr, gg, bb, 1)
  }

  Canvas {
    id: artProbe
    width: 24
    height: 24
    visible: false
    property string source: ""
    property color sampled: "transparent"

    function probe(url) {
      source = url
      sampled = "transparent"
      if (url === "") return
      if (isImageLoaded(url)) requestPaint()
      else loadImage(url)
    }
    onImageLoaded: requestPaint()
    onPaint: {
      var ctx = getContext("2d")
      ctx.clearRect(0, 0, width, height)
      if (source === "" || !isImageLoaded(source)) return
      var picked = null
      try {
        ctx.drawImage(source, 0, 0, width, height)
        picked = root.coverColor(ctx.getImageData(0, 0, width, height).data)
      } catch (e) {
        picked = null
      }
      sampled = picked || "transparent"
    }
  }

  // ------------------------------------------------------------------ motion
  property real clock: 0
  property bool decaying: false

  Timer {
    id: pulse
    interval: 33
    repeat: true
    running: (root.playing || root.decaying) && !Style.reduceMotion
    onTriggered: root.tick()
  }

  onPlayingChanged: {
    if (root.playing) {
      root.decaying = false
      return
    }
    // Let the bars fall instead of vanishing with the pause.
    if (!Style.reduceMotion) {
      root.decaying = true
      decayTimer.restart()
    }
  }

  Timer {
    id: decayTimer
    interval: 420
    onTriggered: root.decaying = false
  }

  // A real spectrum needs cava; a per-channel level can still drive a row of
  // bars that moves like one. Each bar leans on the level with its own two
  // slow sine waves, tilted toward the low end, and falls slower than it rises.
  function bandTarget(index, count, amplitude) {
    var x = count > 1 ? index / (count - 1) : 0
    var tilt = 0.26 + Math.pow(1 - x, 1.25) * 0.74
    var a = Math.sin(root.clock * (2.4 + x * 7.2) + index * 0.62)
    var b = Math.sin(root.clock * (0.8 + x * 2.6) - index * 1.13)
    var wobble = 0.5 + 0.5 * a * b
    var value = amplitude * tilt * (0.28 + 0.95 * wobble) * 1.45
    return value > 1 ? 1 : (value < 0 ? 0 : value)
  }

  function tick() {
    root.clock += 0.033
    var amplitude = root.playing ? Math.max(root.amp, 0.05) : 0
    for (var i = 0; i < eqBars.count; i++) {
      var bar = eqBars.itemAt(i)
      if (!bar) continue
      var target = root.playing ? root.bandTarget(i, eqBars.count, amplitude) : 0
      bar.value = target > bar.value
        ? bar.value + (target - bar.value) * 0.62
        : bar.value * 0.82
    }
  }

  // ------------------------------------------------------------------- stage
  Item {
    id: stage
    y: root.shown ? 0 : Style.space(8)
    width: root.cardW
    height: root.cardH

    opacity: root.shown ? 1 : 0
    scale: root.shown ? 1 : 0.97
    transformOrigin: Item.BottomRight

    Behavior on opacity {
      NumberAnimation { duration: Style.duration(root.shown ? 180 : 120); easing.type: Easing.OutCubic }
    }
    Behavior on y {
      NumberAnimation { duration: Style.duration(root.shown ? 180 : 120); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut }
    }
    Behavior on scale {
      NumberAnimation { duration: Style.duration(root.shown ? 180 : 120); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut }
    }

    // Hover has to survive the pointer crossing the buttons, which have hover
    // areas of their own, so it comes from a handler rather than a MouseArea.
    HoverHandler { id: cardHover }

    MouseArea {
      id: cardClick
      anchors.fill: parent
      cursorShape: root.hasTrack ? Qt.PointingHandCursor : Qt.ArrowCursor
      onClicked: if (root.hasTrack) root.playPauseRequested()
    }

    // ------------------------------------------------------------------- glass
    // Clipped to the card: MultiEffect pads the layer by blurMax for the
    // blur, and that padding let the glass bleed outside the card.
    Item {
      id: glassClip
      anchors.fill: parent
      clip: true

    Rectangle {
      id: deco
      anchors.fill: parent
      layer.enabled: true
      layer.effect: MultiEffect {
        autoPaddingEnabled: false
        blurEnabled: true
        blur: 0.9
        blurMax: 64
        saturation: 0.95
        maskEnabled: true
        maskSource: cardMask
        maskThresholdMin: 0.5
        maskSpreadAtMin: 0.5
      }

      Rectangle {
        anchors.fill: parent
        color: Util.alpha(root.bg, 0.82)
      }

      Image {
        anchors.fill: parent
        source: root.artShown
        fillMode: Image.PreserveAspectCrop
        asynchronous: true
        sourceSize.width: root.cardW
        opacity: 0.45
      }

      Rectangle {
        anchors.fill: parent
        color: Util.alpha(root.bg, 0.30)
      }

      Rectangle {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: root.cardH * 0.64
        radius: root.radius
        gradient: Gradient {
          GradientStop { position: 0.0; color: Util.alpha(root.accent, 0.0) }
          GradientStop { position: 1.0; color: Util.alpha(root.accent, 0.14 + root.amp * 0.16) }
        }
      }

      // A slow band of light crossing the glass while a track runs.
      Rectangle {
        id: sheen
        y: 0
        height: root.cardH
        width: root.cardW * 0.55
        opacity: root.playing ? 0.55 : 0
        gradient: Gradient {
          orientation: Gradient.Horizontal
          GradientStop { position: 0.0; color: Util.alpha(root.fg, 0.0) }
          GradientStop { position: 0.5; color: Util.alpha(root.fg, 0.05) }
          GradientStop { position: 1.0; color: Util.alpha(root.fg, 0.0) }
        }

        SequentialAnimation on x {
          running: root.playing && !Style.reduceMotion
          loops: Animation.Infinite
          NumberAnimation {
            from: -root.cardW * 0.7
            to: root.cardW * 1.1
            duration: 5200
            easing.type: Easing.InOutSine
          }
        }
      }
    }
    }

    Rectangle {
      id: cardMask
      width: root.cardW
      height: root.cardH
      radius: root.radius
      visible: false
      layer.enabled: true
    }

    // ------------------------------------------------------------------ border
    Rectangle {
      id: surfaceRect
      anchors.fill: parent
      radius: root.radius
      color: "transparent"
      border.width: Style.normalBorderWidth
      border.color: Util.alpha(root.fg, 0.10 + root.amp * 0.16)
    }

    // The accent runs along the top edge, as bright as the music is loud.
    Rectangle {
      x: root.radius
      y: 0
      width: root.cardW - root.radius * 2
      height: Math.max(1, Style.space(1))
      opacity: root.playing ? 0.30 + root.amp * 0.55 : 0.12
      gradient: Gradient {
        orientation: Gradient.Horizontal
        GradientStop { position: 0.0; color: Util.alpha(root.accent, 0.0) }
        GradientStop { position: 0.5; color: root.accent }
        GradientStop { position: 1.0; color: Util.alpha(root.accent, 0.0) }
      }
    }

    // Gear: opens the settings panel (popup card only).
    Item {
      id: gearButton
      visible: root.showSettingsButton
      x: root.cardW - root.pad - width + Style.space(2)
      y: Style.space(10)
      width: Style.space(26)
      height: width

      Rectangle {
        anchors.fill: parent
        radius: height / 2
        color: Util.alpha(root.fg, gearMouse.containsMouse ? 0.14 : 0.05)
        Behavior on color { ColorAnimation { duration: Style.duration(120) } }
      }

      Text {
        anchors.centerIn: parent
        text: "\u{F0493}"
        textFormat: Text.PlainText
        font.family: Style.font.family
        font.pixelSize: Math.round(Style.font.iconLarge * 0.85)
        color: Util.alpha(root.fg, 0.85)
      }

      MouseArea {
        id: gearMouse
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: root.settingsRequested()
      }
    }

    // ------------------------------------------------------------------- cover
    Item {
      id: artSlot
      x: root.pad
      y: root.pad
      width: root.artSize
      height: root.artSize

      Rectangle {
        anchors.fill: parent
        radius: root.artRadius
        color: Util.alpha(root.fg, 0.05)
      }

      Text {
        anchors.centerIn: parent
        visible: root.artShown === ""
        text: "󰎇"
        textFormat: Text.PlainText
        font.family: Style.font.family
        font.pixelSize: Style.font.displayLarge
        color: Util.alpha(root.fg, root.hasTrack ? 0.30 : 0.18)
      }

      Item {
        id: artScene
        anchors.fill: parent
        layer.enabled: true
        layer.effect: MultiEffect {
          maskEnabled: true
          maskSource: artMask
          maskThresholdMin: 0.5
          maskSpreadAtMin: 0.5
        }

        Image {
          id: artCur
          anchors.fill: parent
          fillMode: Image.PreserveAspectCrop
          asynchronous: true
          sourceSize.width: 256
          sourceSize.height: 256
        }

        Image {
          id: artPrev
          anchors.fill: parent
          fillMode: Image.PreserveAspectCrop
          asynchronous: true
          sourceSize.width: 256
          sourceSize.height: 256
          opacity: 0
        }
      }

      Rectangle {
        anchors.fill: parent
        radius: root.artRadius
        color: "transparent"
        border.width: Style.normalBorderWidth
        border.color: Util.alpha(root.fg, 0.14)
      }
    }

    Rectangle {
      id: artMask
      width: root.artSize
      height: root.artSize
      radius: root.artRadius
      visible: false
      layer.enabled: true
    }

    // -------------------------------------------------------------------- text
    Column {
      id: textColumn
      x: root.pad + root.artSize + Style.space(16)
      y: root.pad + Style.space(4)
      width: root.cardW - x - root.pad
      spacing: Style.space(3)

      Text {
        width: parent.width
        visible: root.hasTrack
        text: root.title
        textFormat: Text.PlainText
        elide: Text.ElideRight
        maximumLineCount: 1
        font.family: Style.font.family
        font.pixelSize: Style.font.title
        font.bold: true
        color: root.fg
      }

      Text {
        width: parent.width
        visible: root.hasTrack
        text: root.artist
        textFormat: Text.PlainText
        elide: Text.ElideRight
        maximumLineCount: 1
        font.family: Style.font.family
        font.pixelSize: Style.font.body
        color: Util.alpha(root.fg, 0.66)
      }

      Text {
        width: parent.width
        visible: root.hasTrack && root.album !== ""
        text: root.album
        textFormat: Text.PlainText
        elide: Text.ElideRight
        maximumLineCount: 1
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
        color: Util.alpha(root.fg, 0.40)
      }

      // Empty state: no player or no track metadata yet.
      Text {
        width: parent.width
        visible: !root.hasTrack
        text: strings.t("idle.title")
        textFormat: Text.PlainText
        elide: Text.ElideRight
        maximumLineCount: 1
        font.family: Style.font.family
        font.pixelSize: Style.font.title
        font.bold: true
        color: Util.alpha(root.fg, 0.62)
      }

      Text {
        width: parent.width
        visible: !root.hasTrack
        text: strings.t("idle.hint")
        textFormat: Text.PlainText
        elide: Text.ElideRight
        maximumLineCount: 1
        font.family: Style.font.family
        font.pixelSize: Style.font.caption
        color: Util.alpha(root.fg, 0.38)
      }
    }

    // ---------------------------------------------------------------- controls
    Row {
      id: controls
      x: textColumn.x
      y: Style.space(84)
      spacing: Style.space(6)

      GlyphButton {
        glyph: "󰒮"
        active: root.canPrevious
        onActivated: root.previousRequested()
      }

      GlyphButton {
        glyph: root.playing ? "󰏤" : "󰐊"
        active: root.canToggle
        primary: true
        onActivated: root.playPauseRequested()
      }

      GlyphButton {
        glyph: "󰒭"
        active: root.canNext
        onActivated: root.nextRequested()
      }
    }

    Text {
      x: textColumn.x
      y: controls.y
      width: textColumn.width
      height: controls.height
      horizontalAlignment: Text.AlignRight
      verticalAlignment: Text.AlignVCenter
      visible: root.hasTrack && root.length > 0
      text: root.fmt(root.dragging ? root.dragRatio * root.length : root.position) + " / " + root.fmt(root.length)
      textFormat: Text.PlainText
      font.family: Style.font.family
      font.pixelSize: Style.font.caption
      color: Util.alpha(root.fg, 0.52)
    }

    // -------------------------------------------------------------- equaliser
    Row {
      id: eqRow
      x: root.pad
      y: root.progressY - Style.space(7) - root.eqH
      width: root.cardW - root.pad * 2
      height: root.eqH
      spacing: Math.max(2, Math.round(root.eqH * 0.25))

      Repeater {
        id: eqBars
        model: 44

        delegate: Rectangle {
          property real value: 0
          width: Math.max(1, (eqRow.width - eqRow.spacing * (eqBars.count - 1)) / eqBars.count)
          height: Math.max(1, root.eqH * value)
          y: root.eqH - height
          radius: width / 2
          color: Util.alpha(root.accent, 0.28 + value * 0.58)
          opacity: root.playing ? 1 : 0.45
        }
      }
    }

    // --------------------------------------------------------------- progress
    // A 18px-tall hit area around a 2px line: easy to grab, easy to miss.
    Item {
      id: progressTrack
      x: root.pad
      y: root.progressY - Style.space(8)
      width: root.cardW - root.pad * 2
      height: Style.space(18)

      readonly property bool hot: progressMouse.containsMouse || root.dragging

      Rectangle {
        id: trackLine
        anchors.verticalCenter: parent.verticalCenter
        width: parent.width
        height: Math.max(2, Style.space(2)) + (progressTrack.hot ? 2 : 0)
        radius: height / 2
        color: Util.alpha(root.fg, 0.14)

        Behavior on height { NumberAnimation { duration: Style.duration(120) } }
      }

      Rectangle {
        id: fillLine
        anchors.verticalCenter: parent.verticalCenter
        width: root.displayRatio * trackLine.width
        height: trackLine.height
        radius: height / 2
        color: Util.alpha(root.accent, root.playing || root.dragging ? 0.95 : 0.55)

        Behavior on width {
          enabled: !root.dragging
          NumberAnimation { duration: Style.duration(900); easing.type: Easing.Linear }
        }
      }

      Rectangle {
        id: knob
        anchors.verticalCenter: parent.verticalCenter
        x: fillLine.width - width / 2
        width: progressTrack.hot ? Style.space(11) : Style.space(7)
        height: width
        radius: width / 2
        color: root.accent
        visible: root.length > 0 && (root.playing || progressTrack.hot)

        Behavior on width { NumberAnimation { duration: Style.duration(120) } }
      }

      MouseArea {
        id: progressMouse
        anchors.fill: parent
        hoverEnabled: true
        enabled: root.canSeek && root.length > 0
        cursorShape: Qt.PointingHandCursor
        preventStealing: true

        function ratioAt(mx) {
          return Math.max(0, Math.min(1, mx / width))
        }

        onPressed: function(mouse) {
          root.dragging = true
          root.dragRatio = ratioAt(mouse.x)
        }
        onPositionChanged: function(mouse) {
          if (root.dragging) root.dragRatio = ratioAt(mouse.x)
        }
        onReleased: function(mouse) {
          if (!root.dragging) return
          var ratio = ratioAt(mouse.x)
          root.dragging = false
          root.dragRatio = ratio
          root.seekRequested(ratio)
        }
        onCanceled: root.dragging = false
      }
    }
  }

  // -------------------------------------------------------------- art crossfade
  property string artShown: ""

  function swapArt(url) {
    if (url === root.artShown) return
    if (root.artShown !== "") {
      artPrev.source = root.artShown
      artPrev.opacity = 1
      fadePrev.restart()
    }
    root.artShown = url
    artCur.source = url
  }

  onArtUrlChanged: { root.swapArt(root.artUrl); artProbe.probe(root.artUrl) }
  Component.onCompleted: { root.swapArt(root.artUrl); artProbe.probe(root.artUrl) }

  NumberAnimation {
    id: fadePrev
    target: artPrev
    property: "opacity"
    from: 1
    to: 0
    duration: Style.duration(420)
    easing.type: Easing.OutCubic
  }

  // ------------------------------------------------------------------ buttons
  component GlyphButton: Item {
    id: button
    property string glyph: ""
    property bool active: true
    property bool primary: false
    signal activated()

    width: primary ? Style.space(32) : Style.space(28)
    height: width
    opacity: button.active ? 1 : 0.28

    Rectangle {
      anchors.fill: parent
      radius: height / 2
      color: Util.alpha(root.fg, buttonMouse.containsMouse && button.active
        ? (button.primary ? 0.20 : 0.14)
        : (button.primary ? 0.10 : 0.05))
      border.width: button.primary ? Style.normalBorderWidth : 0
      border.color: Util.alpha(root.fg, 0.12)

      Behavior on color { ColorAnimation { duration: Style.duration(120) } }
    }

    Text {
      anchors.centerIn: parent
      text: button.glyph
      textFormat: Text.PlainText
      font.family: Style.font.family
      font.pixelSize: Math.round(Style.font.iconLarge * (button.primary ? 1.2 : 0.95))
      color: Util.alpha(root.fg, 0.95)
    }

    MouseArea {
      id: buttonMouse
      anchors.fill: parent
      hoverEnabled: true
      enabled: button.active
      cursorShape: Qt.PointingHandCursor
      onClicked: button.activated()
    }
  }
}
