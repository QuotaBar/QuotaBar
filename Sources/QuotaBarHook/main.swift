import Darwin
import Foundation

// QuotaBar's Claude Code hook.
//
// Claude Code runs this for every hook event QuotaBar registered, with the
// event as JSON on stdin. It sends a few short fields of it — never the
// tool's full input or output — as one line to QuotaBar's private socket,
// and exits. It prints nothing, so Claude Code carries on exactly as it
// would without it, and when QuotaBar is not running the send fails at once
// and the hook still exits cleanly.
//
// Where the socket is, and the token that proves the line came from here,
// are in `route.json` beside this executable: the owner's own file, mode
// 0600, written by QuotaBar.

func finish() -> Never { exit(0) }

guard CommandLine.arguments.contains("--claude-code") else { finish() }

// MARK: The route

let directory = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
let routePath = directory.appendingPathComponent("route.json").path
var info = stat()
guard stat(routePath, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o077 == 0, info.st_size < 4096,
      let routeData = FileManager.default.contents(atPath: routePath),
      let route = try? JSONSerialization.jsonObject(with: routeData) as? [String: Any],
      let socketPath = route["socket"] as? String,
      let token = route["token"] as? String
else { finish() }

// MARK: The event

let input = FileHandle.standardInput.readData(ofLength: 8 << 20)
guard let event = try? JSONSerialization.jsonObject(with: input) as? [String: Any],
      let name = event["hook_event_name"] as? String,
      let session = event["session_id"] as? String
else { finish() }

func short(_ value: Any?, _ limit: Int) -> String? {
    guard let text = value as? String else { return nil }
    let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    guard !trimmed.isEmpty else { return nil }
    return trimmed.count > limit ? String(trimmed.prefix(limit)) : trimmed
}

/// The one line that says what a tool call is about.
func toolDetail(_ input: Any?) -> String? {
    guard let input = input as? [String: Any] else { return nil }
    for key in ["command", "file_path", "notebook_path", "path", "pattern", "url", "query", "description", "skill", "prompt"] {
        if let line = short(input[key], 160) {
            // Paths are shown from the project down, not from /Users.
            if key.hasSuffix("path"), let cwd = event["cwd"] as? String, line.hasPrefix(cwd + "/") {
                return String(line.dropFirst(cwd.count + 1))
            }
            return line
        }
    }
    return nil
}

var line: [String: Any] = ["v": 1, "token": token, "event": name, "session_id": session]
line["transcript_path"] = event["transcript_path"] as? String
line["cwd"] = event["cwd"] as? String
line["tool_name"] = event["tool_name"] as? String
line["tool_detail"] = toolDetail(event["tool_input"])
line["prompt"] = short(event["prompt"], 300)
line["agent_id"] = event["agent_id"] as? String
line["agent_type"] = event["agent_type"] as? String
line["message"] = short(event["message"] ?? event["error"], 200)
line["notification_type"] = event["notification_type"] as? String

guard var payload = try? JSONSerialization.data(withJSONObject: line) else { finish() }
payload.append(0x0A)

// MARK: The send

let fd = socket(AF_UNIX, SOCK_STREAM, 0)
guard fd >= 0 else { finish() }
var timeout = timeval(tv_sec: 0, tv_usec: 500_000)
setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
var nosigpipe: Int32 = 1
setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &nosigpipe, socklen_t(MemoryLayout<Int32>.size))
var address = sockaddr_un()
address.sun_family = sa_family_t(AF_UNIX)
let pathBytes = Array(socketPath.utf8)
guard pathBytes.count < MemoryLayout.size(ofValue: address.sun_path) else { finish() }
withUnsafeMutableBytes(of: &address.sun_path) { buffer in
    buffer.copyBytes(from: pathBytes)
    buffer[pathBytes.count] = 0
}
let connected = withUnsafePointer(to: &address) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
    }
}
if connected == 0 {
    payload.withUnsafeBytes { buffer in
        var sent = 0
        while sent < buffer.count {
            let n = write(fd, buffer.baseAddress! + sent, buffer.count - sent)
            if n <= 0 { break }
            sent += n
        }
    }
}
close(fd)
finish()
