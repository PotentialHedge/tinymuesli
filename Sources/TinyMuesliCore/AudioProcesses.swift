import AppKit
import CoreAudio
import Darwin
import Foundation

/// A process Core Audio knows about, and whether it's currently capturing / playing.
public struct AudioProcess: Sendable, Hashable {
    public let pid: pid_t
    /// The app's bundle ID. For a WebKit process, that of the app whose web view it runs for (see `owner`).
    public let bundleID: String
    public let name: String
    public let isRunningInput: Bool
    public let isRunningOutput: Bool
}

/// Which processes are using the microphone. This is the meeting-detection signal:
/// no calendar access, no screen recording, just Core Audio's per-process state (macOS 14.2+).
public enum AudioProcesses {
    public static func all() throws -> [AudioProcess] {
        let objects = try AudioObjectID.system.readArray(kAudioHardwarePropertyProcessObjectList, initial: AudioObjectID.unknown)
        return objects.compactMap { object in
            guard let pid = try? object.read(kAudioProcessPropertyPID, initial: pid_t(0)) else { return nil }
            let input = (try? object.read(kAudioProcessPropertyIsRunningInput, initial: UInt32(0))) ?? 0
            let output = (try? object.read(kAudioProcessPropertyIsRunningOutput, initial: UInt32(0))) ?? 0
            let bundleID = (try? object.readString(kAudioProcessPropertyBundleID)) ?? ""
            return AudioProcess(
                pid: pid,
                bundleID: owner(of: bundleID, pid: pid, responsible: responsibleApp),
                name: processName(pid),
                isRunningInput: input != 0,
                isRunningOutput: output != 0
            )
        }
    }

    public static func usingMicrophone(excludingPID excluded: pid_t = getpid()) throws -> [AudioProcess] {
        try all().filter { $0.isRunningInput && $0.pid != excluded }
    }

    /// WebKit captures audio in a process of its own, `com.apple.WebKit.GPU`, for Safari and for every other app
    /// with a web view (Mail, Pi Roam, …). Only the app it works for says whether that's a browser call.
    /// Stays as reported when that app can't be found, which counts as Safari.
    static func owner(of bundleID: String, pid: pid_t, responsible: (pid_t) -> String?) -> String {
        guard bundleID.hasPrefix("com.apple.WebKit.") else { return bundleID }
        return responsible(pid) ?? bundleID
    }

    /// The bundle ID of the app macOS holds responsible for `pid` (the one it asks for permissions as).
    /// No public API answers this, so the function is looked up at run time and may be missing.
    private static func responsibleApp(_ pid: pid_t) -> String? {
        guard let responsiblePID, case let app = responsiblePID(pid), app > 0, app != pid else { return nil }
        return NSRunningApplication(processIdentifier: app)?.bundleIdentifier
    }

    private static let responsiblePID: (@convention(c) (pid_t) -> pid_t)? = {
        let everyImage = UnsafeMutableRawPointer(bitPattern: -2)  // RTLD_DEFAULT
        guard let symbol = dlsym(everyImage, "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(symbol, to: (@convention(c) (pid_t) -> pid_t).self)
    }()

    private static func processName(_ pid: pid_t) -> String {
        var buffer = [CChar](repeating: 0, count: 1024)
        let length = proc_name(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return "" }
        return String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}
