import Foundation
import JavaScriptCore

/// What `extension.json` declares. Only `name` and `version` are required.
struct ExtensionManifest: Decodable, Equatable {
    enum DataScope: String, Decodable, Equatable {
        case none, line, full
    }

    let name: String
    let version: String
    let author: String?
    let description: String?
    let dataScope: DataScope

    private enum CodingKeys: String, CodingKey {
        case name, version, author, description, dataScope
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        version = try c.decode(String.self, forKey: .version)
        author = try c.decodeIfPresent(String.self, forKey: .author)
        description = try c.decodeIfPresent(String.self, forKey: .description)
        dataScope = try c.decodeIfPresent(DataScope.self, forKey: .dataScope) ?? .full
    }
}

/// One runnable command as seen by the host. `commands` holds it under its
/// name and under each alias.
struct CommandInfo: Equatable {
    let name: String
    let aliases: [String]
    let extensionName: String
    /// The JS-declared result type: "replaceLine", "insert", "replaceAll".
    let type: String
    let helpText: String
}

enum ExtensionRunResult: Equatable {
    case notACommand
    case unknownCommand(String)
    case replaceLine(String)
    case insertAfterLine(String)
    case replaceAll(String)
    case failure(String)
}

/// Loads user extensions from `<directory>/<folder>/{extension.json,index.js}`
/// and runs `::name(args)` command lines.
///
/// Sandbox: every run (and every load-time scan) gets a brand-new JSContext
/// in its own context group, holding only the prelude and that one
/// extension's script. Nothing from the host is exposed except a log
/// function the prelude wraps as `console`: no network, no file system, no
/// timers. Each evaluation is capped by `JSContextGroupSetExecutionTimeLimit`.
///
/// Not thread-safe; use from one thread (the main thread in the app).
final class ExtensionHost {
    let directory: URL
    /// Wall-clock cap for each script evaluation, in seconds.
    var timeLimit: Double = 1.0
    /// Receives `console.*` output as "[extension] level: message".
    var log: (String) -> Void = { _ in }

    private(set) var commands: [String: CommandInfo] = [:]

    private struct Loaded {
        let manifest: ExtensionManifest
        let script: String
        let scriptURL: URL
    }
    private var loaded: [String: Loaded] = [:]   // keyed by manifest name

    init(directory: URL) {
        self.directory = directory
    }

    // MARK: - Loading

    /// Rescans the directory. Returns human-readable problems: folders
    /// skipped for a missing/invalid extension.json or index.js, scripts that
    /// threw at load, and command names already taken by another extension.
    @discardableResult
    func reload() -> [String] {
        commands = [:]
        loaded = [:]
        var problems: [String] = []
        let fm = FileManager.default

        guard let entries = try? fm.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        ) else {
            return fm.fileExists(atPath: directory.path) ? ["Couldn't read \(directory.path)"] : []
        }

        let folders = entries
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }

        for folder in folders {
            let label = folder.lastPathComponent
            let manifestURL = folder.appendingPathComponent("extension.json")
            let scriptURL = folder.appendingPathComponent("index.js")

            guard let data = try? Data(contentsOf: manifestURL) else {
                problems.append("\(label): missing extension.json, skipped")
                continue
            }
            let manifest: ExtensionManifest
            do {
                manifest = try JSONDecoder().decode(ExtensionManifest.self, from: data)
            } catch {
                problems.append("\(label): invalid extension.json, skipped")
                continue
            }
            guard let script = try? String(contentsOf: scriptURL, encoding: .utf8) else {
                problems.append("\(label): missing index.js, skipped")
                continue
            }
            if loaded[manifest.name] != nil {
                problems.append("\(label): another extension is already named \"\(manifest.name)\", skipped")
                continue
            }

            let entry = Loaded(manifest: manifest, script: script, scriptURL: scriptURL)
            let scan: [CommandInfo]
            switch scanCommands(entry) {
            case .failure(let message):
                problems.append("\(label): \(message)")
                continue
            case .success(let list):
                scan = list
            }
            if scan.isEmpty {
                problems.append("\(label): defines no commands")
            }

            loaded[manifest.name] = entry
            for info in scan {
                for key in [info.name] + info.aliases {
                    if let existing = commands[key] {
                        if existing.extensionName != info.extensionName || existing.name != info.name {
                            problems.append("\(label): \"::\(key)\" is already provided by \(existing.extensionName), ignored")
                        }
                        continue
                    }
                    commands[key] = info
                }
            }
        }
        return problems
    }

    private enum ScanResult { case success([CommandInfo]), failure(String) }

    private func scanCommands(_ entry: Loaded) -> ScanResult {
        let sandbox = Sandbox(timeLimit: timeLimit, extensionName: entry.manifest.name, log: log)
        if let error = sandbox.evaluate(entry.script, url: entry.scriptURL) {
            return .failure("error at load: \(error)")
        }
        guard let list = sandbox.context.objectForKeyedSubscript("__jotCommandList")?
                .call(withArguments: [])?.toArray() else {
            return .failure("couldn't read its commands")
        }
        var infos: [CommandInfo] = []
        for case let item as [String: Any] in list {
            guard let name = item["name"] as? String, Self.isValidName(name) else { continue }
            let aliases = ((item["aliases"] as? [Any]) ?? []).compactMap { $0 as? String }.filter(Self.isValidName)
            infos.append(CommandInfo(
                name: name, aliases: aliases, extensionName: entry.manifest.name,
                type: (item["type"] as? String) ?? "replaceLine",
                helpText: (item["helpText"] as? String) ?? ""))
        }
        return .success(infos)
    }

    // MARK: - Running

    /// Runs `line` if it is a command invocation. `fullText` is the whole
    /// note; what the extension actually sees is cut down to its manifest's
    /// dataScope here, on the host side. `lineRange` is accepted for the
    /// caller's bookkeeping and unused in v1.
    func run(line: String, fullText: String, lineRange: Range<Int>?) -> ExtensionRunResult {
        guard let invocation = Self.parseInvocation(line) else { return .notACommand }
        guard let info = commands[invocation.name], let entry = loaded[info.extensionName] else {
            return .unknownCommand(invocation.name)
        }

        let scopedLine: String
        let scopedText: String
        switch entry.manifest.dataScope {
        case .none: scopedLine = ""; scopedText = ""
        case .line: scopedLine = line; scopedText = ""
        case .full: scopedLine = line; scopedText = fullText
        }

        let sandbox = Sandbox(timeLimit: timeLimit, extensionName: entry.manifest.name, log: log)
        if let error = sandbox.evaluate(entry.script, url: entry.scriptURL) {
            return .failure(error)
        }
        let payload: [String: Any] = [
            "parameters": invocation.args,
            "fullText": scopedText,
            "line": scopedLine,
            "preferences": [String: Any](),
        ]
        let result = sandbox.call("__jotInvoke", [info.name, payload])
        switch result {
        case .failure(let message):
            return .failure(message)
        case .success(let value):
            guard let dict = value.toDictionary(),
                  let kind = dict["kind"] as? String,
                  let text = dict["text"] as? String else {
                return .failure("Command returned an unexpected value")
            }
            switch kind {
            case "replaceLine": return .replaceLine(text)
            case "insertAfterLine": return .insertAfterLine(text)
            case "replaceAll": return .replaceAll(text)
            default: return .failure(text)
            }
        }
    }

    // MARK: - Grammar

    static func isValidName(_ s: String) -> Bool {
        !s.isEmpty && s.unicodeScalars.allSatisfy {
            ($0 >= "A" && $0 <= "Z") || ($0 >= "a" && $0 <= "z") || ($0 >= "0" && $0 <= "9") || $0 == "_"
        }
    }

    /// `::name` or `::name(args)` on a trimmed line. Args split on commas
    /// outside double quotes, each trimmed, surrounding quotes removed and
    /// `\"` unescaped. `::name()` has no args.
    static func parseInvocation(_ raw: String) -> (name: String, args: [String])? {
        let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard line.hasPrefix("::") else { return nil }
        let rest = line.dropFirst(2)
        let name: Substring
        var args: [String] = []
        if let open = rest.firstIndex(of: "(") {
            guard rest.hasSuffix(")") else { return nil }
            name = rest[..<open]
            let inner = rest[rest.index(after: open)..<rest.index(before: rest.endIndex)]
            args = splitArgs(String(inner))
        } else {
            name = rest
        }
        guard isValidName(String(name)) else { return nil }
        return (String(name), args)
    }

    private static func splitArgs(_ inner: String) -> [String] {
        if inner.trimmingCharacters(in: .whitespaces).isEmpty { return [] }
        var pieces: [String] = []
        var current = ""
        var inQuotes = false
        var escaped = false
        for ch in inner {
            if escaped {
                current.append(ch); escaped = false; continue
            }
            if ch == "\\" { current.append(ch); escaped = true; continue }
            if ch == "\"" { inQuotes.toggle(); current.append(ch); continue }
            if ch == "," && !inQuotes { pieces.append(current); current = ""; continue }
            current.append(ch)
        }
        pieces.append(current)
        return pieces.map { piece in
            var s = piece.trimmingCharacters(in: .whitespaces)
            if s.count >= 2, s.hasPrefix("\""), s.hasSuffix("\"") {
                s = String(s.dropFirst().dropLast())
            }
            return s.replacingOccurrences(of: "\\\"", with: "\"")
        }
    }
}

// MARK: - Sandbox

/// One throwaway JS world: its own context group, the prelude, a time limit.
private final class Sandbox {
    let context: JSContext
    private let group: JSContextGroupRef
    private let timeLimit: Double
    private var lastException: JSValue?

    init(timeLimit: Double, extensionName: String, log: @escaping (String) -> Void) {
        self.timeLimit = timeLimit
        group = JSContextGroupCreate()
        JSExecutionLimit.apply(to: group, seconds: timeLimit)
        let ref = JSGlobalContextCreateInGroup(group, nil)!
        context = JSContext(jsGlobalContextRef: ref)
        JSGlobalContextRelease(ref)   // the JSContext wrapper keeps its own reference

        context.exceptionHandler = { [weak self] _, exception in
            self?.lastException = exception
        }
        let logBlock: @convention(block) (String, String) -> Void = { level, message in
            log("[\(extensionName)] \(level): \(message)")
        }
        context.setObject(logBlock, forKeyedSubscript: "__jotLog" as NSString)
        _ = context.evaluateScript(ExtensionPrelude.source, withSourceURL: URL(string: "jot://prelude.js"))
    }

    deinit {
        JSContextGroupRelease(group)
    }

    /// Evaluates a script; returns a short error message, or nil on success.
    func evaluate(_ source: String, url: URL) -> String? {
        lastException = nil
        let start = Date()
        _ = context.evaluateScript(source, withSourceURL: url)
        return failureMessage(since: start)
    }

    enum CallResult { case success(JSValue), failure(String) }

    func call(_ function: String, _ args: [Any]) -> CallResult {
        lastException = nil
        let start = Date()
        guard let fn = context.objectForKeyedSubscript(function), fn.isObject else {
            return .failure("Host entry point missing")
        }
        let value = fn.call(withArguments: args)
        if let message = failureMessage(since: start) { return .failure(message) }
        guard let value else { return .failure("Command returned nothing") }
        return .success(value)
    }

    private func failureMessage(since start: Date) -> String? {
        guard let exception = lastException else { return nil }
        let elapsed = Date().timeIntervalSince(start)
        let text = exception.toString() ?? "Unknown error"
        if elapsed >= timeLimit * 0.9 || text.localizedCaseInsensitiveContains("terminated") {
            return "Timed out after \(Self.format(timeLimit)) s"
        }
        let message = exception.objectForKeyedSubscript("message")?.toString()
        if let message, !message.isEmpty, message != "undefined" {
            let name = exception.objectForKeyedSubscript("name")?.toString() ?? ""
            return (name.isEmpty || name == "undefined" || name == "Error") ? message : "\(name): \(message)"
        }
        return text
    }

    private static func format(_ seconds: Double) -> String {
        seconds == seconds.rounded() ? String(Int(seconds)) : String(seconds)
    }
}

// MARK: - Execution time limit

/// `JSContextGroupSetExecutionTimeLimit` is exported by JavaScriptCore but
/// declared only in a private header, so it's looked up with dlsym and called
/// through a C function pointer (correct C ABI, no link-time dependency).
/// With a nil should-terminate callback, JSC terminates the script once the
/// limit passes; the evaluation then reports a termination exception.
enum JSExecutionLimit {
    private typealias ShouldTerminate = @convention(c) (JSContextRef?, UnsafeMutableRawPointer?) -> Bool
    private typealias SetLimit = @convention(c) (JSContextGroupRef, Double, ShouldTerminate?, UnsafeMutableRawPointer?) -> Void

    private static let setLimit: SetLimit? = {
        let handle = dlopen("/System/Library/Frameworks/JavaScriptCore.framework/JavaScriptCore", RTLD_NOW | RTLD_NOLOAD)
            ?? UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
        guard let sym = dlsym(handle, "JSContextGroupSetExecutionTimeLimit") else { return nil }
        return unsafeBitCast(sym, to: SetLimit.self)
    }()

    /// True when the limit function was found; without it runs are unbounded.
    static var isAvailable: Bool { setLimit != nil }

    static func apply(to group: JSContextGroupRef, seconds: Double) {
        setLimit?(group, seconds, nil, nil)
    }
}
