// insbench: the insertion conformance harness (add-dictation design.md D16).
// It runs the real HaloPlatform engine from the developer's shell and prints
// codes and timings only: never text, characters, key codes, app names or paths.

import Foundation

let usage = """
    usage: insbench <command> [options]

    commands:
      fixture --report <dir> [--focus <field>]
          a window with native and web text fields that records their text
          and a key log into <dir>
      insert (--pid <n> --field <id> [--report <dir>] | --frontmost [--expect-pid <n>]) --trials <n>
             [--large-clipboard] [--hold <s>]
          runs the real text inserter and checks the result; --report defaults to
          build/dictation/fx; exits 3 when the frontmost app is a terminal or not the expected pid
      layouts
          the Cmd+V key code for every installed keyboard layout
      keys (--synthetic --report <dir> | --tap-timing | --seconds <n> [--key <k>] [--chord] |
            --post-fn <ms> [--report <dir>])
          exercises the key listener and the session hotkeys; --synthetic needs the
          fixture of <dir> frontmost with web-textarea focused
      capture --runs <n> [--uid <device>] [--pause] [--pid <n>]
          prepared capture start latency and pause continuity
      capture --hub --runs <n> [--uid <device> | --builtin | --nondefault] [--pause]
          the same on a dictation client of the capture hub, with finish-through times
          and a check that the system default input did not change
      capture --paired --runs <n> [--uid <device> | --builtin | --nondefault]
          the legacy capture and a hub dictation client, alternating run by run, and
          a device-mode verdict from the paired check's gate
      capture --verdict-real-app <hub.log> <legacy.log>
          the real-app verdict of the paired check from each path's `log show` output
          (keyToAudioMs and endToInsertMs); exits 1 when it fails
      capture --is-running-input [--pid <n>]
          whether the process (default: this one) is running audio input

    """

func printUsage() {
    FileHandle.standardError.write(Data(usage.utf8))
}

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "fixture":
    runFixture(Array(arguments.dropFirst()))
case "insert":
    runInsert(Array(arguments.dropFirst()))
case "keys":
    runKeys(Array(arguments.dropFirst()))
case "layouts":
    runLayouts()
case "capture":
    runCapture(Array(arguments.dropFirst()))
default:
    printUsage()
    exit(2)
}
