// Invoked by Claude Code or Codex, which is named in the first argument. Prints a decision only if the companion returns one.
// Every other outcome is silence and exit 0, which leaves the native prompt in charge.
import DeskbarCore
import Foundation

let input = FileHandle.standardInput.readDataToEndOfFile()
guard input.count <= 4 << 20, let event = decodeObject(input),
      let fd = connectSocket(Paths.hookSocket) else { exit(0) }

var sendTimeout = timeval(tv_sec: 1, tv_usec: 0)
setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &sendTimeout, socklen_t(MemoryLayout<timeval>.size))

let codex = CommandLine.arguments.dropFirst().first == "codex"
let name = event["hook_event_name"] as? String ?? ""
let mayWait = name == "PermissionRequest" || (!codex && name == "PreToolUse" && event["tool_name"] as? String == "AskUserQuestion")

// Pass on only what the companion uses. Prompts, transcripts and tool output stay here.
var message = event.filter {
    ["hook_event_name", "session_id", "cwd", "tool_name", "tool_use_id", "notification_type"].contains($0.key)
}
if let tool = event["tool_input"] as? JSON {
    message["tool_input"] = mayWait ? tool : tool.filter { ["command", "file_path"].contains($0.key) }
}
// The app this agent runs in, so "Open on Mac" returns to the right place.
message["host"] = ProcessInfo.processInfo.environment["__CFBundleIdentifier"]
message["provider"] = codex ? "codex" : "claude"
// Codex reports a command's result only inside its output. Pass on the number, never the output.
if codex, name == "PostToolUse", let response = event["tool_response"] as? JSON {
    let details = response["metadata"] as? JSON ?? response
    if let code = details["exit_code"] as? Int { message["exit_code"] = code }
}
let line = encodeLine(message)
var offset = 0
while offset < line.count {
    let n = line.withUnsafeBytes { write(fd, $0.baseAddress! + offset, line.count - offset) }
    if n <= 0 { exit(0) }
    offset += n
}

let deadline = monotonicNow() + (mayWait ? Engine.holdSeconds + 5 : 1)
var answer = Data()
while true {
    let left = deadline - monotonicNow()
    if left <= 0 { exit(0) }
    var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
    let ready = poll(&p, 1, Int32(left * 1000) + 1)
    if ready < 0 && errno == EINTR { continue }
    if ready <= 0 { exit(0) }
    var chunk = [UInt8](repeating: 0, count: 65536)
    let n = read(fd, &chunk, chunk.count)
    if n <= 0 { break }
    answer.append(contentsOf: chunk[0..<n])
}
// Print complete, valid answers only.
if mayWait, answer.last == 0x0A, decodeObject(answer)?["hookSpecificOutput"] != nil {
    FileHandle.standardOutput.write(answer)
}
exit(0)
