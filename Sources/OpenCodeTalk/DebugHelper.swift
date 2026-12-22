import Foundation

/// The small Python program that runs a script under the debugger.
///
/// It uses only Python's standard library (`bdb`), so it works in any virtual
/// environment without installing anything. It reads commands as JSON lines on
/// its standard input and writes events as JSON lines to a named pipe. The
/// script's own printing goes to the normal output, untouched.
enum DebugHelper {
    static func install() throws -> String {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("opencode-talk-debug", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("opencode_talk_debug_helper.py")
        try source.write(to: file, atomically: true, encoding: .utf8)
        return file.path
    }

    static let source = #"""
import bdb
import json
import os
import queue
import reprlib
import sys
import threading
import traceback

HELPER = os.path.realpath(__file__)


def describe(value):
    """A short, safe description of one variable for display."""
    info = {"type": type(value).__name__}
    try:
        shape = getattr(value, "shape", None)
        if shape is not None and not callable(shape):
            info["shape"] = "x".join(str(n) for n in tuple(shape)) or "scalar"
            dtype = getattr(value, "dtype", None)
            if dtype is not None:
                info["type"] = "%s %s" % (type(value).__name__, dtype)
        elif isinstance(value, (list, tuple, dict, set, frozenset, str, bytes)):
            info["length"] = len(value)
    except Exception:
        pass
    try:
        short = reprlib.Repr()
        short.maxstring = 400
        short.maxother = 400
        short.maxlist = short.maxtuple = short.maxdict = short.maxset = 12
        text = short.repr(value)
    except Exception as error:
        text = "<could not show: %s>" % error
    info["value"] = text if len(text) <= 600 else text[:600] + "..."
    return info


class Debugger(bdb.Bdb):
    def __init__(self, events, root, script):
        super().__init__()
        self.events = events
        self.root = root
        self.script = script
        self.commands = queue.Queue()
        self.frames = []
        self.entry = True
        self.pause_requested = False
        self.lock = threading.Lock()

    # ---- talking to the app ----

    def send(self, message):
        with self.lock:
            self.events.write(json.dumps(message) + "\n")
            self.events.flush()

    def reader(self, stream):
        """Runs on its own thread so breakpoints and pause work while the script is running."""
        for line in stream:
            try:
                command = json.loads(line)
            except ValueError:
                continue
            kind = command.get("command")
            if kind == "breakpoints":
                self.apply_breakpoints(command.get("files", {}))
            elif kind == "pause":
                self.pause_requested = True
            else:
                self.commands.put(command)
        self.commands.put({"command": "stop"})

    def apply_breakpoints(self, files):
        self.clear_all_breaks()
        for path, lines in files.items():
            for line in lines:
                self.set_break(os.path.realpath(path), int(line))

    # ---- which code counts as the user's ----

    def mine(self, filename):
        if not filename or filename.startswith("<"):
            return False
        path = os.path.realpath(filename)
        if path == HELPER:
            return False
        if "site-packages" in path or "/lib/python" in path:
            return False
        return path.startswith(self.root + os.sep) or path == self.script

    def stop_here(self, frame):
        # Stepping never wanders into library code; it steps over it instead.
        if not self.mine(frame.f_code.co_filename):
            return False
        return super().stop_here(frame)

    def break_here(self, frame):
        if self.pause_requested and self.mine(frame.f_code.co_filename):
            return True
        return super().break_here(frame)

    def keep_running(self):
        # Like "continue", but tracing stays on so breakpoints added later still work.
        self._set_stopinfo(self.botframe, None, -1)

    # ---- stops ----

    def user_line(self, frame):
        if self.entry:
            self.entry = False
            if self.get_all_breaks() and not self.break_here(frame):
                self.keep_running()
                return
            self.interact(frame, "entry")
            return
        reason = "pause" if self.pause_requested else ("breakpoint" if super().break_here(frame) else "step")
        self.pause_requested = False
        self.interact(frame, reason)

    def user_return(self, frame, value):
        pass

    def stack_for(self, frame, tb=None):
        stack, _ = self.get_stack(frame, tb)
        return [(f, line) for f, line in stack if self.mine(f.f_code.co_filename)]

    def frame_locals(self, frame):
        names = [n for n in frame.f_locals if not (n.startswith("__") and n.endswith("__"))]
        shown = []
        for name in names[:300]:
            item = describe(frame.f_locals[name])
            item["name"] = name
            shown.append(item)
        return shown

    def interact(self, frame, reason, tb=None, message=None):
        self.frames = self.stack_for(frame, tb)
        if not self.frames:
            self.keep_running()
            return
        top, line = self.frames[-1]
        self.send({
            "event": "stopped",
            "reason": reason,
            "message": message,
            "file": os.path.realpath(top.f_code.co_filename),
            "line": line,
            "stack": [
                {"file": os.path.realpath(f.f_code.co_filename), "line": n, "function": f.f_code.co_name}
                for f, n in reversed(self.frames)
            ],
            "locals": self.frame_locals(top),
        })
        finished = tb is not None
        while True:
            command = self.commands.get()
            kind = command.get("command")
            if kind == "stop":
                self.set_quit()
                if finished:
                    return
                raise bdb.BdbQuit
            if kind == "locals":
                index = len(self.frames) - 1 - int(command.get("frame", 0))
                if 0 <= index < len(self.frames):
                    self.send({"event": "locals", "frame": command.get("frame", 0),
                               "locals": self.frame_locals(self.frames[index][0])})
                continue
            if kind == "evaluate":
                index = len(self.frames) - 1 - int(command.get("frame", 0))
                target = self.frames[index][0] if 0 <= index < len(self.frames) else top
                expression = command.get("expression", "")
                try:
                    try:
                        result = describe(eval(expression, target.f_globals, target.f_locals))
                    except SyntaxError:
                        exec(expression, target.f_globals, target.f_locals)
                        result = {"type": "", "value": "done"}
                    result.update({"event": "result", "expression": expression})
                    self.send(result)
                except Exception as error:
                    self.send({"event": "result", "expression": expression,
                               "error": "%s: %s" % (type(error).__name__, error)})
                continue
            if finished:
                if kind in ("continue", "next", "step", "out"):
                    return
                continue
            if kind == "continue":
                self.keep_running()
            elif kind == "next":
                self.set_next(top)
            elif kind == "step":
                self.set_step()
            elif kind == "out":
                self.set_return(top)
            else:
                continue
            self.send({"event": "running"})
            return


def main():
    events_path, root, script = sys.argv[1], os.path.realpath(sys.argv[2]), os.path.realpath(sys.argv[3])
    events = open(events_path, "w")
    commands = os.fdopen(os.dup(0), "r")
    # The script itself gets an empty standard input, so it cannot swallow debugger commands.
    null = os.open(os.devnull, os.O_RDONLY)
    os.dup2(null, 0)
    sys.stdin = open(0, "r", closefd=False)

    debugger = Debugger(events, root, script)
    first = json.loads(commands.readline() or "{}")
    if first.get("command") == "breakpoints":
        debugger.apply_breakpoints(first.get("files", {}))
    threading.Thread(target=debugger.reader, args=(commands,), daemon=True).start()

    sys.argv = [script] + sys.argv[4:]
    sys.path[0] = os.path.dirname(script)
    if root not in sys.path:
        sys.path.insert(1, root)
    with open(script, "rb") as handle:
        code = compile(handle.read(), script, "exec")
    scope = {"__name__": "__main__", "__file__": script, "__builtins__": __builtins__}

    status = 0
    try:
        debugger.run(code, scope)
    except bdb.BdbQuit:
        status = 130
    except SystemExit as leaving:
        status = leaving.code if isinstance(leaving.code, int) else (0 if leaving.code is None else 1)
    except BaseException as error:
        status = 1
        sys.settrace(None)
        traceback.print_exc()
        sys.stderr.flush()
        tb = sys.exc_info()[2]
        # Stay alive at the failing line so the variables can be inspected.
        debugger.interact(None, "exception", tb=tb,
                          message="%s: %s" % (type(error).__name__, error))
    finally:
        sys.settrace(None)
    sys.stdout.flush()
    sys.stderr.flush()
    debugger.send({"event": "exited", "code": status})
    os._exit(status)


main()
"""#
}
