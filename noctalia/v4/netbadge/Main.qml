import QtQuick
import Quickshell
import Quickshell.Io
import qs.Services.UI
import "tailscale.js" as Tailscale

// Reads and changes the VPN through the tailscale CLI, the only service supported so far. The bar
// and the panel see only the properties and functions here. It lives as long as the shell. The
// panel is destroyed on close, and a running switch must not die with it.
Item {
  id: root

  required property var pluginApi

  readonly property string service: "Tailscale"
  // A Status, as tailscale.js describes it.
  property var status: ({ "kind": "loading" })
  // null | { kind: "switch", network } | { kind: "up" } | { kind: "down" }
  // It is the lock: one change at a time. It outlives its command until a later read shows the
  // result, so the bar never flashes the old network.
  property var action: null

  readonly property bool reading: statusProcess.running || networksProcess.running
  // A change ended during a read, so that read may show the state from before the change.
  property bool readIsStale: false

  // Choosing a network means connecting to it, even if the VPN is off.
  function choose(network) {
    if (action !== null)
      return;
    if (!network.selected)
      start({ "kind": "switch", "network": network }, ["switch", network.id]);
    else if (status.connection === "off")
      setOn(true);
  }

  function setOn(on) {
    const kind = on ? "up" : "down";
    start({ "kind": kind }, [kind]);
  }

  function start(next, args) {
    if (action !== null)
      throw new Error("Cannot start \"" + next.kind + "\" while \"" + action.kind + "\" is running.");
    action = next;
    actionProcess.command = ["timeout", "15", "tailscale"].concat(args);
    actionProcess.running = true;
  }

  function copyAddress(device) {
    Quickshell.execDetached(["wl-copy", device.ip]);
    ToastService.showNotice("Copied " + device.ip, device.name, "copy");
  }

  function refresh() {
    if (!reading && !actionProcess.running)
      statusProcess.running = true;
  }

  function finishRead(networksRun) {
    if (readIsStale) {
      readIsStale = false;
      Qt.callLater(() => statusProcess.running = true);
      return;
    }
    // A read during a change may mix the old network with the new one. Another read follows it.
    if (actionProcess.running)
      return;
    let next;
    try {
      next = Tailscale.parse(statusProcess.run, networksRun);
    } catch (error) {
      // Output of an unexpected shape must still end the action, or no other one could start.
      next = { "kind": "failed", "error": "Cannot read the output of tailscale: " + error.message };
    }
    publish(next);
  }

  function publish(next) {
    // Most reads change nothing. Skipping those keeps the panel from rebuilding its rows.
    if (JSON.stringify(next) !== JSON.stringify(status))
      status = next;
    if (action === null)
      return;
    const done = action;
    action = null;
    const achieved = Tailscale.achieved(done, next);
    if (!achieved && actionProcess.run.exitCode !== 0) {
      const goal = done.kind === "switch" ? "switch to " + done.network.name : "turn " + service + " " + (done.kind === "up" ? "on" : "off");
      ToastService.showError("Could not " + goal, Tailscale.failure(actionProcess.run));
    }
    if (achieved && done.kind === "switch" && next.connection === "off")
      setOn(true);
  }

  Timer {
    interval: 5000
    repeat: true
    running: true
    triggeredOnStart: true
    onTriggered: root.refresh()
  }

  // `timeout` also reports a missing tailscale as an exit code; Process alone would stay silent.
  Process {
    id: statusProcess
    command: ["timeout", "10", "tailscale", "status", "--json"]
    stdout: StdioCollector {}
    stderr: StdioCollector {}
    onExited: exitCode => {
      run = { "exitCode": exitCode, "stdout": stdout.text, "stderr": stderr.text };
      if (exitCode === 0)
        networksProcess.running = true;
      else
        root.finishRead(null);
    }

    property var run: null
  }

  Process {
    id: networksProcess
    command: ["timeout", "10", "tailscale", "switch", "--list", "--json"]
    stdout: StdioCollector {}
    stderr: StdioCollector {}
    onExited: exitCode => root.finishRead({ "exitCode": exitCode, "stdout": stdout.text, "stderr": stderr.text })
  }

  Process {
    id: actionProcess
    stdout: StdioCollector {}
    stderr: StdioCollector {}
    onExited: exitCode => {
      run = { "exitCode": exitCode, "stdout": stdout.text, "stderr": stderr.text };
      if (root.reading)
        root.readIsStale = true;
      else
        statusProcess.running = true;
    }

    property var run: null
  }
}
