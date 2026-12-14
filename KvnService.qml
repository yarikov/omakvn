import QtQuick
import Quickshell
import Quickshell.Io

// Single connection to the kvn daemon: NDJSON over a Unix socket.
//
// The daemon pushes a full StateSnapshot after every state change (and about
// once per second with live traffic while connected), so the widget never
// polls. Commands are one-line JSON writes in the other direction. When the
// daemon is down the socket link is retried on a timer until it comes back.
Item {
  id: root

  // --- state mirrored from the latest snapshot -----------------------------
  property bool daemonUp: false
  // Whether `kvn` is on PATH. Optimistic until the first check finishes so
  // the "not installed" state never flashes when kvn is present.
  property bool installed: true
  // An open socket also covers a daemon whose executable is outside PATH.
  readonly property bool missing: !installed && !daemonSocket.connected
  property bool daemonOutdated: false
  readonly property bool awaitingSnapshot: daemonSocket.connected && !daemonUp && !daemonOutdated
  // Idle | Connecting | ConnectPending | Connected
  property string connection: "Idle"
  property string activeProfileId: ""
  // Profile requested by the UI but not yet confirmed by the daemon. The
  // daemon keeps reporting the previous active profile while it connects.
  property string pendingProfileId: ""
  property string lastProfileId: ""
  // [{ id, name, protocol, latencyMs (number|null), testing }]
  property var profiles: []
  // Routing modes of routing.json, in file order: [{ id, name }].
  property var routingModes: [{ id: "global", name: "Global" }]
  // Id of the selected mode; one missing from routingModes runs as global.
  property string routingMode: "global"
  property bool killSwitch: false
  property bool autoConnect: false
  // Set only by an explicit `onboarding_complete: false`: a daemon that
  // predates the field never reports it, and must not lock the widget.
  property bool onboardingPending: false
  // Set by `omakvn.state: "outdated"`: this kvn needs a newer plugin. A daemon
  // that predates the field never reports it.
  property bool pluginOutdated: false
  property string requiredPluginVersion: ""
  property var traffic: ({ up: 0, down: 0, upTotal: 0, downTotal: 0, conns: 0 })

  // With ASCII snapshots each character is one wire byte, and chunk boundaries
  // cannot split a UTF-8 character.
  readonly property int maxSocketLineLength: 16 * 1024 * 1024
  readonly property int maxSocketDepth: 64
  readonly property int maxExternalStringLength: 1024
  readonly property int maxProfiles: 4096
  readonly property int maxRoutingModes: 1024
  property string _socketBuffer: ""
  property bool _discardingLine: false
  property bool _lineHadNonAscii: false

  readonly property bool connected: connection === "Connected"
  readonly property bool busy: connection === "Connecting" || connection === "ConnectPending"

  function markDaemonDown() {
    daemonUp = false
    daemonOutdated = false
    connection = "Idle"
    activeProfileId = ""
    pendingProfileId = ""
    onboardingPending = false
    pluginOutdated = false
    requiredPluginVersion = ""
    traffic = ({ up: 0, down: 0, upTotal: 0, downTotal: 0, conns: 0 })
    resetSocketLine()
    _sawUnmarkedSnapshot = false
  }

  // --- socket plumbing ------------------------------------------------------
  property string uid: ""
  property int _socketIndex: 0
  property bool _sawUnmarkedSnapshot: false

  readonly property string runtimeDir: {
    var xdg = Quickshell.env("XDG_RUNTIME_DIR") || ""
    if (xdg !== "") return xdg
    return uid !== "" ? "/run/user/" + uid : ""
  }
  readonly property var socketPaths: runtimeDir !== ""
    ? [runtimeDir + "/kvn/daemon.sock", runtimeDir + "/kvn-tui.sock"] : []

  Component.onCompleted: reconnectSocket()

  function writeCommand(cmd) {
    daemonSocket.write(JSON.stringify(cmd) + "\n")
    daemonSocket.flush()
  }

  function send(cmd) {
    if (!daemonUp || !daemonSocket.connected) return false
    writeCommand(cmd)
    return true
  }

  function connectProfile(id) {
    if (send({ cmd: "ConnectProfile", profile_id: id }))
      pendingProfileId = String(id)
  }
  function disconnectVpn() { send({ cmd: "Disconnect" }) }
  function reconnect() { send({ cmd: "Reconnect" }) }
  function setRoutingMode(mode) { send({ cmd: "SetRoutingMode", mode: mode }) }
  function setKillSwitch(enabled) { send({ cmd: "SetKillSwitch", enabled: enabled }) }
  function setAutoConnect(enabled) { send({ cmd: "SetAutoConnect", enabled: enabled }) }

  function reconnectSocket() {
    if (daemonSocket.connected) {
      if (awaitingSnapshot) daemonSocket.connected = false
    } else if (socketPaths.length > 0) {
      scheduleSocket(0, 0)
    }
  }

  function scheduleSocket(index, delay) {
    _socketIndex = index
    reconnectDelay.interval = delay
    reconnectDelay.restart()
  }

  Timer {
    id: reconnectDelay
    onTriggered: {
      if (daemonSocket.connected) return
      // Clear Quickshell's pending connection target before changing the path.
      daemonSocket.connected = false
      daemonSocket.path = root.socketPaths[root._socketIndex]
      daemonSocket.connected = true
    }
  }

  Timer {
    id: attachTimeout
    interval: 1500
    onTriggered: {
      // The daemon may broadcast UTF-8 before it processes Attach.
      if (root._sawUnmarkedSnapshot) root.daemonOutdated = true
      else daemonSocket.connected = false
    }
  }

  function checkInstalled() {
    if (!installCheck.running) installCheck.running = true
  }

  Process {
    id: installCheck
    command: ["sh", "-c", "command -v kvn"]
    running: true
    onExited: function(exitCode) { root.installed = exitCode === 0 }
  }

  // Pick up an install made after the plugin started.
  Timer {
    interval: 10000
    repeat: true
    running: !root.installed
    onTriggered: root.checkInstalled()
  }

  // Resolving the UID only matters when XDG_RUNTIME_DIR is unset (rare);
  // `id -u` runs once at startup.
  Process {
    command: ["id", "-u"]
    running: !(Quickshell.env("XDG_RUNTIME_DIR") || "")
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        root.uid = String(text || "").trim()
        root.reconnectSocket()
      }
    }
  }

  Socket {
    id: daemonSocket
    parser: SplitParser {
      splitMarker: ""
      onRead: function(data) { root.handleSocketData(data) }
    }
    onConnectionStateChanged: {
      if (connected) {
        attachTimeout.restart()
        root.writeCommand({ cmd: "Attach", snapshot_encoding: "ascii" })
      } else {
        attachTimeout.stop()
        root.markDaemonDown()
        root.scheduleSocket(0, root.installed ? 1000 : 10000)
      }
    }
    onError: {
      // Try the legacy path after Quickshell has closed the failed socket.
      if (!connected) {
        if (root._socketIndex + 1 < root.socketPaths.length)
          root.scheduleSocket(root._socketIndex + 1, 0)
        else
          root.scheduleSocket(0, root.installed ? 1000 : 10000)
      }
    }
  }

  property string _profilesKey: ""
  property string _routingModesKey: ""

  function boundedString(value) {
    if (typeof value !== "string") return ""
    return value.length <= maxExternalStringLength
      ? value : value.slice(0, maxExternalStringLength)
  }

  function routingModesOf(rawModes) {
    var modes = []
    for (var i = 0; i < rawModes.length && modes.length < maxRoutingModes; i++) {
      var m = rawModes[i] && typeof rawModes[i] === "object"
        && !Array.isArray(rawModes[i]) ? rawModes[i] : {}
      var id = boundedString(m.id)
      if (id === "") continue
      var name = boundedString(m.name)
      modes.push({ id: id, name: name !== "" ? name : id })
    }
    return modes
  }

  function resetSocketLine() {
    _socketBuffer = ""
    _discardingLine = false
    _lineHadNonAscii = false
  }

  function handleSocketData(data) {
    var chunk = String(data)
    var offset = 0

    while (offset < chunk.length) {
      var newline = chunk.indexOf("\n", offset)
      var end = newline === -1 ? chunk.length : newline
      if (!_discardingLine) {
        var space = maxSocketLineLength - _socketBuffer.length
        var fragment = end - offset <= space ? chunk.slice(offset, end) : null
        if (fragment !== null && /[^\x00-\x7f]/.test(fragment)) {
          // Only use this record to detect a legacy daemon. Charge up to
          // three UTF-8 bytes per non-ASCII UTF-16 code unit.
          _lineHadNonAscii = true
          fragment = daemonUp ? null : fragment.replace(/[^\x00-\x7f]/g, "???")
        }
        if (fragment === null || fragment.length > space) {
          _socketBuffer = ""
          _discardingLine = true
        } else {
          _socketBuffer += fragment
        }
      }

      if (newline === -1) return

      if (!_discardingLine) {
        var line = _socketBuffer
        if (line.endsWith("\r")) line = line.slice(0, -1)
        if (line !== "") handleLine(line, _lineHadNonAscii)
      }

      resetSocketLine()
      offset = newline + 1
    }
  }

  function hasBoundedNesting(line) {
    var depth = 0
    // Skip batches of ordinary strings, separators, and primitive values.
    // Each match advances to a bracket, an escaped or unterminated string,
    // or the end of the batch.
    var tokens = /(?:"[^"\\]*"|[^"{}\[\]]+){0,32}(["{}\[\]])?/g
    var stringEnd = /["\\]/g
    while (tokens.lastIndex < line.length) {
      var c = tokens.exec(line)[1]
      if (c === '"') {
        stringEnd.lastIndex = tokens.lastIndex
        var match
        do {
          match = stringEnd.exec(line)
          if (!match) return false
          if (match[0] === "\\") stringEnd.lastIndex++
        } while (match[0] !== '"')
        tokens.lastIndex = stringEnd.lastIndex
      } else if (c === "[" || c === "{") {
        if (++depth > maxSocketDepth) return false
      } else if (c === "]" || c === "}") {
        if (--depth < 0) return false
      }
    }
    return depth === 0
  }

  function handleLine(data, hadNonAscii) {
    if (!hasBoundedNesting(data)) return
    var snap
    try {
      snap = JSON.parse(data)
    } catch (e) {
      return
    }
    if (!snap || typeof snap !== "object" || Array.isArray(snap)
        || typeof snap.connection !== "string") return
    if (snap.snapshot_encoding !== "ascii") {
      if (!daemonUp) _sawUnmarkedSnapshot = true
      return
    }
    if (hadNonAscii) return
    var rawRoster = Array.isArray(snap.profiles) ? snap.profiles : []
    var testing = Array.isArray(snap.testing_profiles) ? snap.testing_profiles : []
    if (rawRoster.length > maxProfiles || testing.length > maxProfiles) return

    // Before daemonUp, so the panel it reveals is already the right one.
    onboardingPending = snap.onboarding_complete === false
    var plugin = snap.omakvn && typeof snap.omakvn === "object"
      && !Array.isArray(snap.omakvn) ? snap.omakvn : {}
    pluginOutdated = plugin.state === "outdated"
    requiredPluginVersion = pluginOutdated ? boundedString(plugin.required_version) : ""
    connection = boundedString(snap.connection)
    activeProfileId = boundedString(snap.active_profile_id)
    // Keep the requested profile after a failed attempt so the disconnected
    // UI still reflects the user's latest selection. A successful connection
    // promotes it to activeProfileId, at which point it is safe to clear.
    if (connection === "Connected")
      pendingProfileId = ""

    var settings = snap.settings && typeof snap.settings === "object"
      && !Array.isArray(snap.settings) ? snap.settings : {}
    lastProfileId = boundedString(settings.last_connected_profile)

    // Rebuilding the profiles array on every traffic tick would reset the
    // list view; only rebuild when the roster actually changed.
    var roster = rawRoster.map(function(p) {
      p = p && typeof p === "object" && !Array.isArray(p) ? p : {}
      return {
        id: boundedString(p.id),
        name: boundedString(p.name),
        protocol: boundedString(p.protocol),
        address: boundedString(p.address)
      }
    })
    var key = ""
    for (var i = 0; i < roster.length; i++)
      key += roster[i].id + "|" + roster[i].name + "|" + roster[i].address + ";"
    var lat = snap.profile_latencies && typeof snap.profile_latencies === "object"
      && !Array.isArray(snap.profile_latencies) ? snap.profile_latencies : {}
    var testingSet = ({})
    for (var k = 0; k < testing.length; k++) {
      var testingId = boundedString(testing[k])
      if (testingId !== "") testingSet["$" + testingId] = true
    }
    for (var j = 0; j < roster.length; j++) {
      var rid = String(roster[j].id)
      var ownsLatency = Object.prototype.hasOwnProperty.call(lat, rid)
      var validLatency = lat[rid] === null
        || (typeof lat[rid] === "number" && isFinite(lat[rid]))
      key += ownsLatency && validLatency
        ? (lat[rid] === null ? "n" : lat[rid]) : "-"
      key += testingSet["$" + rid] === true ? "t" : ""
      key += ";"
    }
    if (key !== _profilesKey) {
      _profilesKey = key
      profiles = roster.map(function(p) {
        var pid = p.id
        var hasLatency = Object.prototype.hasOwnProperty.call(lat, pid)
          && (lat[pid] === null
              || (typeof lat[pid] === "number" && isFinite(lat[pid])))
        return {
          id: pid,
          name: p.name,
          protocol: p.protocol,
          latencyMs: hasLatency ? lat[pid] : undefined,
          testing: testingSet["$" + pid] === true
        }
      })
    }

    var gr = settings.geo_routing && typeof settings.geo_routing === "object"
      && !Array.isArray(settings.geo_routing) ? settings.geo_routing : {}
    var routing = snap.routing && typeof snap.routing === "object"
      && !Array.isArray(snap.routing) ? snap.routing : {}
    var modes = Array.isArray(routing.modes) ? routingModesOf(routing.modes) : []
    if (modes.length === 0) modes = [{ id: "global", name: "Global" }]
    var modesKey = modes.map(function(m) { return m.id + "|" + m.name }).join(";")
    if (modesKey !== _routingModesKey) {
      _routingModesKey = modesKey
      routingModes = modes
    }
    var selectedMode = boundedString(gr.mode)
    routingMode = modes.some(function(m) { return m.id === selectedMode })
      ? selectedMode : "global"

    killSwitch = settings.kill_switch === true
    autoConnect = settings.auto_connect === true

    var t = snap.traffic && typeof snap.traffic === "object"
      && !Array.isArray(snap.traffic) ? snap.traffic : {}
    traffic = {
      up: typeof t.up_rate_bps === "number" && isFinite(t.up_rate_bps) ? t.up_rate_bps : 0,
      down: typeof t.down_rate_bps === "number" && isFinite(t.down_rate_bps) ? t.down_rate_bps : 0,
      upTotal: typeof t.up_total === "number" && isFinite(t.up_total) ? t.up_total : 0,
      downTotal: typeof t.down_total === "number" && isFinite(t.down_total) ? t.down_total : 0,
      conns: typeof t.conn_count === "number" && isFinite(t.conn_count) ? t.conn_count : 0
    }
    attachTimeout.stop()
    daemonOutdated = false
    daemonUp = true
  }
}
