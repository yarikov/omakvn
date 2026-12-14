import QtQuick
import Quickshell
import Quickshell.Io

ShellRoot {
  id: suite

  // Run through a real SocketServer to exercise the Quickshell connection
  // lifecycle. The runner supplies an isolated XDG_RUNTIME_DIR.
  property bool restarted: false
  property bool testingSocket: false
  property int attachCount: 0
  property bool confirmedLegacy: false
  property Socket peer
  property KvnService service

  Window {
    id: scene
    visible: false
  }

  function check(condition, message) {
    if (!condition) throw new Error(message)
  }

  function compare(actual, expected) {
    check(actual === expected, "Expected " + expected + ", got " + actual)
  }

  Component {
    id: serviceComponent
    KvnService {}
  }

  Component.onCompleted: {
    try {
      for (var test of [testSplitUnicodeAndMultipleRecords,
                        testOversizedUnterminatedRecord, testNestingAndEscapedString,
                        testLongStrings, testUnmarkedSnapshot, testBoundsAndLiteralText]) {
        service = serviceComponent.createObject(scene.contentItem)
        test()
        service.destroy()
      }
      service = serviceComponent.createObject(scene.contentItem)
      testingSocket = true
      server.active = true
    } catch (error) {
      console.error(error.stack || error)
      Qt.exit(1)
    }
  }

  SocketServer {
    id: server
    path: suite.service ? suite.service.socketPaths[suite.restarted ? 0 : 1] : ""
    handler: Socket {
      id: accepted
      parser: SplitParser {
        onRead: function(data) {
          try {
            var cmd = JSON.parse(data)
            if (cmd.cmd === "Attach") {
              suite.compare(cmd.snapshot_encoding, "ascii")
              suite.check(suite.service.awaitingSnapshot, "The open socket was reported as offline during Attach")
              suite.peer = accepted
              suite.attachCount++
              // Keep the first socket open without replying. The widget
              // must close it and start another Attach on its own.
              if (suite.attachCount === 1) return

              // The second connection supports ASCII but broadcasts UTF-8
              // first. The daemon after the restart only sends UTF-8.
              accepted.write('{"connection":"Connected","status":"Привет 👋"}\n')
              accepted.flush()
              if (!suite.restarted) replyAscii.start()
            } else {
              suite.compare(cmd.cmd, "SetRoutingMode")
              suite.compare(cmd.mode, "Тест 🌍")
              if (suite.restarted) {
                suite.compare(suite.attachCount, 3)
                suite.check(suite.confirmedLegacy, "An older daemon was not detected")
                console.info("IPC parser and socket tests passed")
                Qt.exit(0)
              } else {
                suite.compare(suite.attachCount, 2)
                restartDaemon.start()
              }
            }
          } catch (error) {
            console.error(error.stack || error)
            Qt.exit(1)
          }
        }
      }
    }
  }

  Connections {
    target: suite.service
    function onDaemonUpChanged() {
      if (suite.testingSocket && suite.service.daemonUp) suite.service.setRoutingMode("Тест 🌍")
    }

    function onDaemonOutdatedChanged() {
      if (!suite.testingSocket || !suite.service.daemonOutdated) return
      if (!suite.restarted || suite.attachCount !== 3) {
        console.error("The widget reported a legacy daemon before Attach timed out")
        Qt.exit(1)
        return
      }
      suite.confirmedLegacy = !suite.service.daemonUp
        && !suite.service.send({ cmd: "Disconnect" })
      replyAscii.start()
    }
  }

  Timer {
    id: replyAscii
    interval: 100
    onTriggered: {
      suite.peer.write(suite.snapshot("Connected") + "\n")
      suite.peer.flush()
    }
  }

  Timer {
    id: restartDaemon
    interval: 0
    // Let the socket callback return before destroying the accepted socket.
    onTriggered: {
      server.active = false
      suite.restarted = true
      server.active = true
    }
  }

  Timer {
    interval: 13000
    running: true
    onTriggered: {
      console.error("Timed out waiting for Attach or a widget command")
      Qt.exit(1)
    }
  }

  function snapshot(connection) {
    return '{"snapshot_encoding":"ascii","connection":"' + connection + '"}'
  }

  function testSplitUnicodeAndMultipleRecords() {
    service.handleSocketData('{"snapshot_encoding":"ascii","connection":"Idle",'
      + '"profiles":[{"id":"one","name":"\\u04')
    service.handleSocketData('1f\\u0440\\u0438\\u0432\\u0435\\u0442 \\ud83d\\u')
    check(!service.daemonUp, "Accepted an incomplete or incompatible record")
    service.handleSocketData('dc4b"}]}\r\n' + snapshot("Connected"))
    compare(service.connection, "Idle")
    compare(service.profiles[0].name, "Привет 👋")
    service.handleSocketData("\n" + snapshot("Connecting") + "\n")
    compare(service.connection, "Connecting")
  }

  function testOversizedUnterminatedRecord() {
    service.handleSocketData(" ".repeat(service.maxSocketLineLength))
    compare(service._socketBuffer.length, service.maxSocketLineLength)
    service.handleSocketData(" ")
    compare(service._socketBuffer.length, 0)
    check(service._discardingLine, "An oversized record was not discarded")
    service.handleSocketData(snapshot("Connected") + "\n")
    check(!service.daemonUp, "Accepted an incomplete or incompatible record")
    service.handleSocketData(snapshot("Idle") + "\n")
    check(service.daemonUp, "A valid snapshot did not bring the daemon up")
    compare(service.connection, "Idle")
  }

  function testNestingAndEscapedString() {
    function nested(connection, arrays) {
      return snapshot(connection).slice(0, -1) + ',"ignored":' + "[".repeat(arrays)
        + JSON.stringify('"{[\\' + "[".repeat(100)) + "]".repeat(arrays) + "}\n"
    }

    service.handleSocketData(nested("Connected", 63))
    check(service.daemonUp, "A valid snapshot did not bring the daemon up")
    compare(service.connection, "Connected")
    service.handleSocketData(nested("Connecting", 64) + snapshot("Idle"))
    compare(service.connection, "Connected")
    service.handleSocketData("\n")
    compare(service.connection, "Idle")
  }

  function testLongStrings() {
    var status = "a".repeat(512 * 1024) + '\\"[{}]'.repeat(16 * 1024)
    var data = snapshot("Connected").slice(0, -1) + ',"status":' + JSON.stringify(status)
    service.handleSocketData(data.slice(0, -1) + "\n")
    check(!service.daemonUp, "Accepted an unterminated string")
    service.handleSocketData(data + "}\n")
    compare(service.connection, "Connected")
  }

  function testUnmarkedSnapshot() {
    service.handleSocketData('{"connection":"Connected","status":"Привет 👋"}\n')
    check(service._sawUnmarkedSnapshot, "A UTF-8 snapshot was not detected")
    check(!service.daemonOutdated, "An unmarked broadcast was treated as a legacy daemon immediately")
    check(!service.daemonUp, "Accepted an incomplete or incompatible record")
    service.handleSocketData(snapshot("Idle") + "\n")
    check(service.daemonUp, "A valid snapshot did not bring the daemon up")
    check(!service.daemonOutdated, "ASCII snapshot did not clear the outdated state")
    service.handleSocketData('{"snapshot_encoding":"ascii","connection":"Привет"}\n')
    compare(service.connection, "Idle")
  }

  function testBoundsAndLiteralText() {
    var snap = {
      snapshot_encoding: "ascii", connection: "Connected",
      profiles: [{ id: "one", name: '<img src="https://example.invalid/x">' }],
      routing: { modes: Array.from({ length: service.maxRoutingModes + 1 },
        (_, i) => ({ id: String(i), name: "x".repeat(service.maxExternalStringLength + 1) })) }
    }
    service.handleSocketData(JSON.stringify(snap) + "\n")
    compare(service.profiles[0].name, snap.profiles[0].name)
    compare(service.routingModes.length, service.maxRoutingModes)
    compare(service.routingModes[0].name.length, service.maxExternalStringLength)
    snap.connection = "Idle"
    snap.profiles = Array(service.maxProfiles + 1).fill({})
    service.handleSocketData(JSON.stringify(snap) + "\n")
    compare(service.connection, "Connected")
  }
}
