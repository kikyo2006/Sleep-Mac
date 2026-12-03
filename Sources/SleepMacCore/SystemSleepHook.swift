import Foundation
import IOKit
import IOKit.pwr_mgt

/// Runs the custom commands when macOS puts the Mac to sleep on its own (lid closed, idle sleep,
/// Apple menu ▸ Sleep), so they are not limited to a Sleep started from this app.
///
/// Only custom shell commands that do not need an administrator run here: nobody may be at the
/// Mac to answer a password dialog, and macOS waits at most 30 s for an app to allow the sleep.
/// The default commands (simulators, CLI blockers, disablesleep) are skipped because macOS is
/// already going to sleep, which is what they exist to make possible.
public enum PreSleepCommands {
    /// Time all commands together may take before the sleep is allowed to go ahead.
    public static let budget: TimeInterval = 15

    public static func eligible(_ commands: [SleepCommand]) -> [SleepCommand] {
        commands.filter { !$0.isDefault && $0.kind == .shell && !$0.requiresAdmin }
    }

    /// Runs `commands` in order, each with whatever is left of `budget`; stops when it runs out.
    /// Returns one line per command for the log.
    @discardableResult
    public static func run(_ commands: [SleepCommand],
                           budget: TimeInterval = PreSleepCommands.budget,
                           runner: (String, TimeInterval) -> ShellResult = { ShellRunner.run($0, timeout: $1) },
                           now: () -> Date = Date.init) -> [String] {
        let deadline = now().addingTimeInterval(budget)
        var lines: [String] = []
        for command in eligible(commands) {
            let left = deadline.timeIntervalSince(now())
            guard left >= 1 else {
                lines.append("\(command.name): skipped, no time left before sleep")
                continue
            }
            let result = runner(command.script, left)
            let outcome = result.timedOut ? "timed out" : "exit \(result.exitCode)"
            lines.append("\(command.name): \(outcome)")
        }
        return lines
    }
}

/// System power notifications from IOKit. Unlike `NSWorkspace.willSleepNotification`, these let
/// the app hold the sleep back (up to 30 s) until `allow` is called.
public final class SystemSleepHook {
    // iokit_common_msg macros are not visible from Swift.
    static let canSystemSleep: UInt32 = 0xE000_0270
    static let systemWillSleep: UInt32 = 0xE000_0280

    /// Called on the main queue when macOS is about to sleep. Call `allow` exactly once, soon.
    public var onWillSleep: ((_ allow: @escaping () -> Void) -> Void)?

    private var rootPort: io_connect_t = 0
    private var notifyPort: IONotificationPortRef?
    private var notifier: io_object_t = 0

    public init() {}

    deinit { stop() }

    /// Starts listening. Returns false when IOKit refused the registration.
    @discardableResult
    public func start() -> Bool {
        guard rootPort == 0 else { return true }
        let context = Unmanaged.passUnretained(self).toOpaque()
        rootPort = IORegisterForSystemPower(context, &notifyPort, { context, _, messageType, argument in
            guard let context else { return }
            let hook = Unmanaged<SystemSleepHook>.fromOpaque(context).takeUnretainedValue()
            hook.handle(messageType: messageType, argument: argument)
        }, &notifier)
        guard rootPort != 0, let notifyPort else { return false }
        CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(notifyPort).takeUnretainedValue(), .commonModes)
        return true
    }

    public func stop() {
        guard rootPort != 0 else { return }
        if let notifyPort {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(notifyPort).takeUnretainedValue(), .commonModes)
        }
        IODeregisterForSystemPower(&notifier)
        IOServiceClose(rootPort)
        if let notifyPort { IONotificationPortDestroy(notifyPort) }
        rootPort = 0
        notifyPort = nil
        notifier = 0
    }

    private func handle(messageType: UInt32, argument: UnsafeMutableRawPointer?) {
        let token = Int(bitPattern: argument)
        switch messageType {
        case Self.canSystemSleep:
            // Idle sleep asks first; never veto it.
            IOAllowPowerChange(rootPort, token)
        case Self.systemWillSleep:
            guard let onWillSleep else {
                IOAllowPowerChange(rootPort, token)
                return
            }
            var allowed = false
            onWillSleep { [weak self] in
                guard !allowed, let self, self.rootPort != 0 else { return }
                allowed = true
                IOAllowPowerChange(self.rootPort, token)
            }
        default:
            break
        }
    }
}
