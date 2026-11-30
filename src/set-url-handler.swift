// set-url-handler <app path> <scheme>
// Makes the app at <app path> the default handler for <scheme>:// links, then prints which app
// macOS now opens them with. Exits 1 if macOS refused or the change did not take.
import AppKit

let args = CommandLine.arguments
guard args.count == 3 else {
    FileHandle.standardError.write("usage: set-url-handler <app path> <scheme>\n".data(using: .utf8)!)
    exit(2)
}
let appURL = URL(fileURLWithPath: args[1])
let scheme = args[2]

var done = false
var failure: Error?
NSWorkspace.shared.setDefaultApplication(at: appURL, toOpenURLsWithScheme: scheme) { error in
    failure = error
    done = true
}
let deadline = Date().addingTimeInterval(10)
while !done && Date() < deadline {
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
}

let current = URL(string: "\(scheme)://").flatMap { NSWorkspace.shared.urlForApplication(toOpen: $0) }
let now = current?.path ?? "none"
if !done {
    print("timed out; now: \(now)")
    exit(1)
}
if let failure {
    print("failed: \(failure.localizedDescription); now: \(now)")
    exit(1)
}
print("ok now: \(now)")
exit(current?.standardizedFileURL.path == appURL.standardizedFileURL.path ? 0 : 1)
