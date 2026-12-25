import AppKit

/// Files from Finder's Quick Action come in like any others that are opened with the app, but start by themselves.
enum QuickAction {
    /// Whether the event that is being handled came from the extension inside this app.
    @MainActor
    static var sent: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent, let plugIns = Bundle.main.builtInPlugInsURL,
              let sender = event.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))?.int32Value, sender > 0,
              let program = path(of: sender) else { return false }
        return program.hasPrefix(plugIns.resolvingSymlinksInPath().path + "/")
    }

    private static func path(of process: pid_t) -> String? {
        var buffer = [UInt8](repeating: 0, count: 4096)
        let length = proc_pidpath(process, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return URL(fileURLWithPath: String(decoding: buffer.prefix(Int(length)), as: UTF8.self)).resolvingSymlinksInPath().path
    }
}
