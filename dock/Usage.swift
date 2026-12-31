// 내장 AI 사용량 파서·수집기·상태.
import Foundation

// MARK: 공통 파싱 보조

func parseISO8601Ms(_ raw: String) -> Double? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    let normalized = trimmed.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
    let formatter = ISO8601DateFormatter()
    guard let date = formatter.date(from: normalized) else { return nil }
    return date.timeIntervalSince1970 * 1000
}

private func roundedLeftPct(used: Double) -> Double {
    max(0, min(100, ((100 - used) * 10).rounded() / 10))
}

// MARK: Claude 파서

private enum FlexibleTimestamp: Decodable {
    case string(String)
    case number(Double)

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let s = try? c.decode(String.self) { self = .string(s); return }
        if let n = try? c.decode(Double.self) { self = .number(n); return }
        throw DecodingError.typeMismatch(
            FlexibleTimestamp.self,
            .init(codingPath: decoder.codingPath, debugDescription: "ISO8601 문자열 또는 epoch 초가 필요합니다.")
        )
    }

    var epochMs: Double? {
        switch self {
        case .string(let s): return parseISO8601Ms(s)
        case .number(let n): return n.isFinite ? n * 1000 : nil
        }
    }
}

func parseClaudeUsageResponse(_ data: Data) -> (session: Provider.Window?, weekly: Provider.Window?)? {
    struct RawWindow: Decodable {
        let utilization: Double?
        let resetsAt: FlexibleTimestamp?
        enum CodingKeys: String, CodingKey {
            case utilization
            case resetsAt = "resets_at"
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            utilization = try? c.decodeIfPresent(Double.self, forKey: .utilization)
            resetsAt = try? c.decodeIfPresent(FlexibleTimestamp.self, forKey: .resetsAt)
        }
    }
    struct Payload: Decodable {
        let fiveHour: RawWindow?
        let sevenDay: RawWindow?
        enum CodingKeys: String, CodingKey {
            case fiveHour = "five_hour"
            case sevenDay = "seven_day"
        }
    }
    guard let payload = try? JSONDecoder().decode(Payload.self, from: data) else { return nil }
    func convert(_ raw: RawWindow?) -> Provider.Window? {
        guard let raw, let u = raw.utilization, u.isFinite else { return nil }
        return Provider.Window(leftPct: max(0, ((100 - u) * 10).rounded() / 10), resetsAt: raw.resetsAt?.epochMs)
    }
    let session = convert(payload.fiveHour)
    let weekly = convert(payload.sevenDay)
    guard session != nil || weekly != nil else { return nil }
    return (session, weekly)
}

// MARK: Codex 파서

struct CodexSnapshot: Equatable, Sendable {
    let at: Double  // epoch 밀리초
    let windowMinutes: Double
    let window: Provider.Window
}

func parseCodexRateLimitLine(_ line: String) -> [CodexSnapshot] {
    guard line.contains("\"token_count\"") else { return [] }
    struct Limit: Decodable {
        let windowMinutes: Double?
        let usedPercent: Double?
        let resetsAt: Double?
        enum CodingKeys: String, CodingKey {
            case windowMinutes = "window_minutes"
            case usedPercent = "used_percent"
            case resetsAt = "resets_at"
        }
    }
    struct RateLimits: Decodable {
        let primary: Limit?
        let secondary: Limit?
    }
    struct Payload: Decodable {
        let type: String?
        let rateLimits: RateLimits?
        enum CodingKeys: String, CodingKey {
            case type
            case rateLimits = "rate_limits"
        }
    }
    struct Line: Decodable {
        let type: String?
        let timestamp: String?
        let payload: Payload?
    }
    guard let decoded = try? JSONDecoder().decode(Line.self, from: Data(line.utf8)),
          decoded.type == "event_msg",
          decoded.payload?.type == "token_count",
          let ts = decoded.timestamp,
          let at = parseISO8601Ms(ts),
          let limits = decoded.payload?.rateLimits else { return [] }
    var out: [CodexSnapshot] = []
    for raw in [limits.primary, limits.secondary] {
        guard let raw,
              let wm = raw.windowMinutes, wm.isFinite,
              let used = raw.usedPercent, used.isFinite else { continue }
        let resetsMs = raw.resetsAt.flatMap { $0.isFinite ? $0 * 1000 : nil }
        out.append(CodexSnapshot(
            at: at,
            windowMinutes: wm,
            window: Provider.Window(leftPct: roundedLeftPct(used: used), resetsAt: resetsMs)
        ))
    }
    return out
}

func selectCodexWindows(_ snapshots: [CodexSnapshot], now: Date) -> (session: Provider.Window?, weekly: Provider.Window?) {
    let nowMs = now.timeIntervalSince1970 * 1000
    let maxFutureMs = nowMs + 5 * 60 * 1000
    func pick(weekly: Bool) -> Provider.Window? {
        let best = snapshots
            .filter { ($0.windowMinutes >= 1440) == weekly && $0.at <= maxFutureMs }
            .max(by: { $0.at < $1.at })
        guard let best else { return nil }
        if let resetsAt = best.window.resetsAt, resetsAt <= nowMs { return nil }
        return best.window
    }
    return (pick(weekly: false), pick(weekly: true))
}

// MARK: Gemini (agy) 파서

func parseAgyUsageOutput(_ output: String) -> (session: Provider.Window?, weekly: Provider.Window?)? {
    var session: Provider.Window?
    var weekly: Provider.Window?
    for rawLine in output.split(whereSeparator: \.isNewline) {
        let cols = rawLine.split(separator: "\t", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard cols.count >= 3, cols[0] == "Gemini Models" else { continue }
        let pctCol = cols[2]
        guard pctCol.hasSuffix("%") else { continue }
        let numText = String(pctCol.dropLast())
        guard !numText.isEmpty,
              numText.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }),
              let pct = Double(numText), pct.isFinite, pct >= 0, pct <= 100 else { continue }
        let resetCol = cols.count >= 4 ? cols[3] : ""
        let resetsAt: Double?
        if resetCol.isEmpty {
            resetsAt = nil
        } else {
            guard let ms = parseISO8601Ms(resetCol) else { continue }
            resetsAt = ms
        }
        let window = Provider.Window(leftPct: pct, resetsAt: resetsAt)
        switch cols[1] {
        case "Five Hour Limit Remaining": session = window
        case "Weekly Limit Remaining": weekly = window
        default: break
        }
    }
    guard session != nil || weekly != nil else { return nil }
    return (session, weekly)
}

// MARK: Grok 파서

func parseGrokUsageOutput(_ data: Data) -> (weekly: Provider.Window?, billing: Provider.Billing?)? {
    struct Payload: Decodable {
        let status: String?
        let period: String?
        let usedPercent: Double?
        let resetsAt: String?
    }
    guard let payload = try? JSONDecoder().decode(Payload.self, from: data),
          payload.status == "ok",
          let used = payload.usedPercent, used.isFinite, used >= 0, used <= 100,
          let resetsStr = payload.resetsAt,
          let resetsMs = parseISO8601Ms(resetsStr) else { return nil }
    if payload.period == "weekly" {
        return (Provider.Window(leftPct: roundedLeftPct(used: used), resetsAt: resetsMs), nil)
    }
    return (nil, Provider.Billing(totalPercentUsed: used, cycleEnd: resetsMs))
}

// MARK: 수집 환경·상태

struct UsageEnv: Sendable {
    var home: String
    var environment: [String: String]
    var now: Date
    var run: @Sendable (_ argv: [String], _ cwd: URL, _ environment: [String: String], _ timeout: TimeInterval) -> Data?
    var keychain: @Sendable (_ args: [String]) -> (status: Int32, output: Data)?
    var http: @Sendable (URLRequest) -> (status: Int, data: Data, retryAfter: String?)?
    var isExecutable: @Sendable (String) -> Bool
    var realHome: Bool
    var readFile: @Sendable (String) -> Data? = { try? Data(contentsOf: URL(fileURLWithPath: $0)) }

    static func live() -> UsageEnv {
        let env = ProcessInfo.processInfo.environment
        let nsHome = URL(fileURLWithPath: NSHomeDirectory()).standardizedFileURL.path
        let pwHome: String? = getpwuid(getuid())
            .flatMap { $0.pointee.pw_dir }
            .map { URL(fileURLWithPath: String(cString: $0)).standardizedFileURL.path }
        let envHome = env["HOME"].map { URL(fileURLWithPath: $0).standardizedFileURL.path }
        let isRealHome = (pwHome != nil && pwHome == nsHome && envHome == nsHome)

        return UsageEnv(
            home: nsHome,
            environment: env,
            now: Date(),
            run: { argv, cwd, childEnv, timeout in
                guard let result = try? runProcess(argv, cwd: cwd, environment: childEnv, timeout: timeout),
                      result.exited, result.status == 0 else { return nil }
                return result.output
            },
            keychain: { args in
                runKeychainSecurity(args)
            },
            http: { request in
                performUsageHTTP(request)
            },
            isExecutable: { path in
                var isDir: ObjCBool = false
                return FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
                    && !isDir.boolValue
                    && FileManager.default.isExecutableFile(atPath: path)
            },
            realHome: isRealHome
        )
    }
}

struct UsageState: Equatable, Sendable {
    struct Good: Sendable, Equatable {
        var provider: Provider
        var at: Date
    }
    struct CachedToken: Sendable, Equatable {
        var token: String
        var expiresAtMs: Double?
        var mdat: String? = nil
    }
    var nextAt: [String: Date] = [:]
    var rateLimited: Set<String> = []
    var good: [String: Good] = [:]
    var notes: [String: String] = [:]
    var keychainBlocked = false
    var claudeKeychainToken: CachedToken?
    var claudeExpiredKeychainMdat: String?

    mutating func prepareManualRefresh() {
        keychainBlocked = false
        claudeExpiredKeychainMdat = nil
        nextAt = nextAt.filter { rateLimited.contains($0.key) }
    }

    mutating func dropProvider(_ id: String) {
        good.removeValue(forKey: id)
        notes.removeValue(forKey: id)
        nextAt.removeValue(forKey: id)
        rateLimited.remove(id)
    }
}

// MARK: live 실행기 (키체인·HTTP·바이너리 탐색)

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.lock(); value = true; lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
}

private final class ResultBox<T>: @unchecked Sendable {
    var value: T
    init(_ value: T) { self.value = value }
}

private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// /usr/bin/security 는 Pipe 로만 읽는다(비밀 값이 임시 파일로 디스크에 닿지 않게).
private func runKeychainSecurity(_ args: [String], timeout: TimeInterval = 25) -> (status: Int32, output: Data)? {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
    process.arguments = args
    process.standardInput = FileHandle.nullDevice
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { return nil }

    let timedOut = LockedFlag()
    let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
    timer.schedule(deadline: .now() + timeout)
    timer.setEventHandler {
        timedOut.set()
        process.terminate()
    }
    timer.resume()

    let output = (try? pipe.fileHandleForReading.readToEnd()) ?? Data()
    try? pipe.fileHandleForReading.close()
    process.waitUntilExit()
    timer.cancel()

    if timedOut.isSet { return nil }
    return (process.terminationStatus, output)
}

private func performUsageHTTP(_ request: URLRequest) -> (status: Int, data: Data, retryAfter: String?)? {
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 5
    config.timeoutIntervalForResource = 5
    let delegate = NoRedirectDelegate()
    let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    defer { session.finishTasksAndInvalidate() }

    var req = request
    req.timeoutInterval = 5
    let sem = DispatchSemaphore(value: 0)
    let box = ResultBox<(status: Int, data: Data, retryAfter: String?)?>(nil)
    let task = session.dataTask(with: req) { data, response, error in
        defer { sem.signal() }
        guard error == nil, let http = response as? HTTPURLResponse else { return }
        box.value = (http.statusCode, data ?? Data(), http.value(forHTTPHeaderField: "Retry-After"))
    }
    task.resume()
    if sem.wait(timeout: .now() + 6) == .timedOut {
        task.cancel()
        return nil
    }
    return box.value
}

func candidateBinDirs(for name: String, env: UsageEnv) -> [String] {
    var dirs = [
        (env.home as NSString).appendingPathComponent(".local/bin"),
        "/opt/homebrew/bin",
        "/usr/local/bin",
    ]
    if name == "grok" {
        dirs.append((env.home as NSString).appendingPathComponent(".grok/bin"))
    }
    return dirs
}

func findBinary(_ name: String, env: UsageEnv) -> String? {
    let pathDirs = (env.environment["PATH"] ?? "").split(separator: ":").map(String.init).filter { !$0.isEmpty }
    var seen = Set<String>()
    for dir in candidateBinDirs(for: name, env: env) + pathDirs {
        guard seen.insert(dir).inserted else { continue }
        let candidate = (dir as NSString).appendingPathComponent(name)
        if env.isExecutable(candidate) { return candidate }
    }
    return nil
}

private func cliEnvironment(for name: String, env: UsageEnv) -> [String: String] {
    var merged = env.environment
    var parts = (merged["PATH"] ?? "").split(separator: ":").map(String.init).filter { !$0.isEmpty }
    for dir in candidateBinDirs(for: name, env: env) where !parts.contains(dir) {
        parts.append(dir)
    }
    merged["PATH"] = parts.joined(separator: ":")
    return merged
}

private func withTempCwd<T>(_ body: (URL) -> T) -> T {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("snikt-usage-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    return body(dir)
}

// MARK: 공통 실패·캐시 처리

private let goodCacheMaxAge: TimeInterval = 15 * 60

private func hasActiveGoodCache(id: String, now: Date, state: UsageState) -> Bool {
    guard let good = state.good[id] else { return false }
    return now.timeIntervalSince(good.at) <= goodCacheMaxAge
}

func fallbackProvider(id: String, label: String, tokens: Provider.Tokens? = nil, now: Date, state: UsageState) -> Provider {
    let note = state.notes[id]
    if let good = state.good[id], now.timeIntervalSince(good.at) <= goodCacheMaxAge {
        let nowMs = now.timeIntervalSince1970 * 1000
        func liveWindow(_ w: Provider.Window?) -> Provider.Window? {
            guard let w else { return nil }
            if let r = w.resetsAt, r <= nowMs { return nil }
            return w
        }
        let billing: Provider.Billing? = {
            guard let b = good.provider.billing else { return nil }
            if let end = b.cycleEnd, end > 0, end <= nowMs { return nil }
            return b
        }()
        return Provider(
            provider: id, label: label, available: true,
            session: liveWindow(good.provider.session),
            weekly: liveWindow(good.provider.weekly),
            tokens: tokens ?? good.provider.tokens, billing: billing, note: note
        )
    }
    return Provider(provider: id, label: label, available: true, session: nil, weekly: nil, tokens: tokens, billing: nil, note: note)
}

struct UsageCommandOutcome: Equatable, Sendable {
    var providers: [Provider]
    var broken: Int
    var updatedAt: Date?
    var error: String?
    var state: UsageState
}

func applyUsageCommandResult(
    _ result: Result<(providers: [Provider], broken: Int), any Error>,
    previous: [Provider],
    previousBroken: Int = 0,
    previousUpdatedAt: Date? = nil,
    hidden: [String] = [],
    now: Date,
    state: UsageState
) -> UsageCommandOutcome {
    var nextState = state
    let hiddenSet = Set(hidden)
    for id in hiddenSet {
        nextState.dropProvider(id)
    }

    switch result {
    case .success(let usage):
        var merged: [Provider] = []
        var presentIDs: Set<String> = []
        for p in usage.providers {
            presentIDs.insert(p.provider)
            if hiddenSet.contains(p.provider) {
                var item = p
                if !item.meters.isEmpty { item.note = nil }
                merged.append(item)
                continue
            }
            if !p.meters.isEmpty {
                var clean = p
                clean.note = nil
                merged.append(recordSuccess(clean, now: now, state: &nextState))
            } else {
                if let text = p.note, !text.isEmpty {
                    nextState.notes[p.provider] = text
                } else {
                    nextState.notes.removeValue(forKey: p.provider)
                }
                if hasActiveGoodCache(id: p.provider, now: now, state: nextState) {
                    let restored = fallbackProvider(id: p.provider, label: p.label, tokens: p.tokens, now: now, state: nextState)
                    merged.append(!restored.meters.isEmpty ? restored : p)
                } else {
                    merged.append(p)
                }
            }
        }
        for (idx, old) in previous.enumerated() where !presentIDs.contains(old.provider) && !hiddenSet.contains(old.provider) {
            guard hasActiveGoodCache(id: old.provider, now: now, state: nextState) else { continue }
            nextState.notes.removeValue(forKey: old.provider)
            let restored = fallbackProvider(id: old.provider, label: old.label, tokens: old.tokens, now: now, state: nextState)
            guard !restored.meters.isEmpty else { continue }
            presentIDs.insert(old.provider)
            let insertIndex: Int = {
                for prevIdx in stride(from: idx - 1, through: 0, by: -1) {
                    let predID = previous[prevIdx].provider
                    if let found = merged.firstIndex(where: { $0.provider == predID }) {
                        return found + 1
                    }
                }
                return 0
            }()
            merged.insert(restored, at: insertIndex)
        }
        for id in nextState.good.keys.sorted() where !presentIDs.contains(id) && !hiddenSet.contains(id) {
            guard let good = nextState.good[id], now.timeIntervalSince(good.at) <= goodCacheMaxAge else { continue }
            nextState.notes.removeValue(forKey: id)
            let restored = fallbackProvider(id: id, label: good.provider.label, tokens: good.provider.tokens, now: now, state: nextState)
            if !restored.meters.isEmpty {
                presentIDs.insert(id)
                merged.append(restored)
            }
        }
        return UsageCommandOutcome(
            providers: merged,
            broken: usage.broken,
            updatedAt: now,
            error: nil,
            state: nextState
        )

    case .failure(let error):
        nextState.notes.removeAll()
        var retained: [Provider] = []
        var seen: Set<String> = []
        for old in previous where !hiddenSet.contains(old.provider) && seen.insert(old.provider).inserted {
            guard hasActiveGoodCache(id: old.provider, now: now, state: nextState) else { continue }
            let restored = fallbackProvider(id: old.provider, label: old.label, tokens: old.tokens, now: now, state: nextState)
            if !restored.meters.isEmpty {
                retained.append(restored)
            }
        }
        for id in nextState.good.keys.sorted() where !hiddenSet.contains(id) && seen.insert(id).inserted {
            guard let good = nextState.good[id], now.timeIntervalSince(good.at) <= goodCacheMaxAge else { continue }
            let restored = fallbackProvider(id: id, label: good.provider.label, tokens: good.provider.tokens, now: now, state: nextState)
            if !restored.meters.isEmpty {
                retained.append(restored)
            }
        }
        return UsageCommandOutcome(
            providers: retained,
            broken: retained.isEmpty ? 0 : previousBroken,
            updatedAt: previousUpdatedAt,
            error: error.localizedDescription,
            state: nextState
        )
    }
}

func applyClaudeDirectUsageToggle(
    enabled: Bool,
    usageCommand: [String],
    providers: [Provider],
    state: UsageState
) -> (providers: [Provider], state: UsageState) {
    guard !enabled else { return (providers, state) }
    var nextState = state
    nextState.claudeKeychainToken = nil
    var nextProviders = providers
    if usageCommand.isEmpty {
        nextState.dropProvider(ClaudeDirectUsageUI.providerID)
        nextProviders.removeAll { $0.provider == ClaudeDirectUsageUI.providerID }
    }
    return (nextProviders, nextState)
}

private func recordFailure(id: String, label: String, note: String, backoff: TimeInterval?,
                           rateLimited: Bool = false, now: Date, state: inout UsageState) -> Provider {
    state.notes[id] = note
    if let backoff {
        state.nextAt[id] = now.addingTimeInterval(backoff)
        if rateLimited {
            state.rateLimited.insert(id)
        } else {
            state.rateLimited.remove(id)
        }
    }
    return fallbackProvider(id: id, label: label, now: now, state: state)
}

private func recordSuccess(_ provider: Provider, now: Date, state: inout UsageState) -> Provider {
    state.good[provider.provider] = UsageState.Good(provider: provider, at: now)
    state.notes.removeValue(forKey: provider.provider)
    state.nextAt.removeValue(forKey: provider.provider)
    state.rateLimited.remove(provider.provider)
    return provider
}

private func parseRetryAfterSeconds(_ header: String?, now: Date) -> TimeInterval? {
    guard let raw = header?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
    if let sec = Double(raw), sec.isFinite { return max(0, sec) }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    for format in ["EEE, dd MMM yyyy HH:mm:ss zzz", "EEEE, dd-MMM-yy HH:mm:ss zzz", "EEE MMM d HH:mm:ss yyyy"] {
        formatter.dateFormat = format
        if let date = formatter.date(from: raw) {
            return max(0, date.timeIntervalSince(now))
        }
    }
    return nil
}

// MARK: 공급자별 수집

private struct ClaudeOAuthCred {
    let token: String
    let expiresAtMs: Double?
}

private func parseClaudeCredJSON(_ data: Data) -> ClaudeOAuthCred? {
    struct OAuth: Decodable {
        let accessToken: String?
        let expiresAt: Double?
    }
    struct Root: Decodable {
        let claudeAiOauth: OAuth?
    }
    guard let root = try? JSONDecoder().decode(Root.self, from: data),
          let oauth = root.claudeAiOauth,
          let token = oauth.accessToken, !token.isEmpty else { return nil }
    let expires = oauth.expiresAt.flatMap { $0.isFinite ? $0 : nil }
    return ClaudeOAuthCred(token: token, expiresAtMs: expires)
}

private func parseKeychainMdat(_ data: Data) -> String? {
    let text = String(decoding: data, as: UTF8.self)
    for rawLine in text.split(whereSeparator: \.isNewline) {
        let line = rawLine.trimmingCharacters(in: .whitespaces)
        if line.hasPrefix("\"mdat\"<timedate>=") {
            return line
        }
    }
    return nil
}

private func collectClaude(_ env: UsageEnv, state: inout UsageState) -> Provider? {
    let id = "claude"
    let label = "Claude"
    let nowMs = env.now.timeIntervalSince1970 * 1000
    let configDir = env.environment["CLAUDE_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : $0 }
        ?? (env.home as NSString).appendingPathComponent(".claude")
    let credPath = (configDir as NSString).appendingPathComponent(".credentials.json")

    let fileCred = env.readFile(credPath).flatMap(parseClaudeCredJSON)
    let liveFileCred: ClaudeOAuthCred? = {
        guard let c = fileCred else { return nil }
        if let exp = c.expiresAtMs, exp <= nowMs { return nil }
        return c
    }()

    var currentMdat: String?
    if liveFileCred == nil {
        let lookup = env.keychain(["find-generic-password", "-s", "Claude Code-credentials"])
        if let lookup, lookup.status == 0 {
            currentMdat = parseKeychainMdat(lookup.output)
        } else {
            if lookup?.status == 44 {
                state.claudeKeychainToken = nil
                state.claudeExpiredKeychainMdat = nil
            }
            if fileCred != nil {
                // 파일에 만료된 토큰만 있고 키체인 항목은 없음
                if let next = state.nextAt[id], env.now < next {
                    return fallbackProvider(id: id, label: label, now: env.now, state: state)
                }
                return recordFailure(
                    id: id, label: label,
                    note: "로그인 토큰 만료 — Claude Code 를 한 번 실행하면 갱신됩니다",
                    backoff: 240, now: env.now, state: &state
                )
            }
            return nil
        }
    }

    if let expiredMdat = state.claudeExpiredKeychainMdat,
       let currentMdat, expiredMdat != currentMdat {
        state.claudeExpiredKeychainMdat = nil
        if !state.rateLimited.contains(id) {
            state.nextAt.removeValue(forKey: id)
        }
    }

    if let next = state.nextAt[id], env.now < next {
        return fallbackProvider(id: id, label: label, now: env.now, state: state)
    }

    func readKeychainToken(state: inout UsageState) -> (token: String?, failure: Provider?) {
        if state.keychainBlocked {
            state.notes[id] = "키체인 접근이 허용되지 않았습니다 — 오른쪽 클릭 ‘사용량 지금 갱신’ 으로 다시 시도"
            return (nil, fallbackProvider(id: id, label: label, now: env.now, state: state))
        }
        guard let secret = env.keychain(["find-generic-password", "-s", "Claude Code-credentials", "-w"]),
              secret.status == 0 else {
            state.keychainBlocked = true
            return (nil, recordFailure(
                id: id, label: label,
                note: "키체인 접근이 허용되지 않았습니다 — 오른쪽 클릭 ‘사용량 지금 갱신’ 으로 다시 시도",
                backoff: nil, now: env.now, state: &state
            ))
        }
        let trimmedData = Data(String(decoding: secret.output, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        guard let cred = parseClaudeCredJSON(trimmedData) else {
            return (nil, recordFailure(id: id, label: label, note: "응답 형식이 바뀌었습니다", backoff: 240, now: env.now, state: &state))
        }
        if let exp = cred.expiresAtMs, exp <= nowMs {
            state.claudeExpiredKeychainMdat = currentMdat
            return (nil, recordFailure(
                id: id, label: label,
                note: "로그인 토큰 만료 — Claude Code 를 한 번 실행하면 갱신됩니다",
                backoff: currentMdat != nil ? 240 : 1800, now: env.now, state: &state
            ))
        }
        state.claudeExpiredKeychainMdat = nil
        state.claudeKeychainToken = UsageState.CachedToken(
            token: cred.token, expiresAtMs: cred.expiresAtMs, mdat: currentMdat
        )
        return (cred.token, nil)
    }

    var usedCachedKeychainToken = false
    let token: String
    if let liveFileCred {
        token = liveFileCred.token
    } else if let cached = state.claudeKeychainToken,
              cached.expiresAtMs.map({ $0 > nowMs }) ?? true,
              cached.mdat == currentMdat {
        token = cached.token
        usedCachedKeychainToken = true
    } else {
        state.claudeKeychainToken = nil
        if let expiredMdat = state.claudeExpiredKeychainMdat,
           let currentMdat, expiredMdat == currentMdat {
            state.notes[id] = "로그인 토큰 만료 — Claude Code 를 한 번 실행하면 갱신됩니다"
            return fallbackProvider(id: id, label: label, now: env.now, state: state)
        }
        state.claudeExpiredKeychainMdat = nil
        let read = readKeychainToken(state: &state)
        guard let freshToken = read.token else { return read.failure }
        token = freshToken
    }

    guard let url = URL(string: "https://api.anthropic.com/api/oauth/usage") else { return nil }
    func sendRequest(token: String) -> (status: Int, data: Data, retryAfter: String?)? {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        return env.http(request)
    }

    guard var response = sendRequest(token: token) else {
        return recordFailure(id: id, label: label, note: "사용량 API 연결 실패", backoff: 240, now: env.now, state: &state)
    }
    if (response.status == 401 || response.status == 403) && usedCachedKeychainToken {
        state.claudeKeychainToken = nil
        let read = readKeychainToken(state: &state)
        guard let freshToken = read.token else { return read.failure }
        guard let retryResponse = sendRequest(token: freshToken) else {
            return recordFailure(id: id, label: label, note: "사용량 API 연결 실패", backoff: 240, now: env.now, state: &state)
        }
        response = retryResponse
    }
    if response.status == 200 {
        guard let parsed = parseClaudeUsageResponse(response.data) else {
            return recordFailure(id: id, label: label, note: "응답 형식이 바뀌었습니다", backoff: 240, now: env.now, state: &state)
        }
        let provider = Provider(
            provider: id, label: label, available: true,
            session: parsed.session, weekly: parsed.weekly, tokens: nil
        )
        return recordSuccess(provider, now: env.now, state: &state)
    }
    if response.status == 429 {
        let retrySec = parseRetryAfterSeconds(response.retryAfter, now: env.now) ?? 0
        return recordFailure(
            id: id, label: label,
            note: "사용량 API 호출 제한(429)",
            backoff: max(retrySec, 300), rateLimited: true, now: env.now, state: &state
        )
    }
    if response.status == 401 || response.status == 403 {
        state.claudeKeychainToken = nil
        return recordFailure(
            id: id, label: label,
            note: "사용량 API 응답 \(response.status)",
            backoff: 1800, now: env.now, state: &state
        )
    }
    return recordFailure(
        id: id, label: label,
        note: "사용량 API 응답 \(response.status)",
        backoff: 240, now: env.now, state: &state
    )
}

private func readTailUTF8(_ url: URL, maxBytes: UInt64 = 1_048_576) -> String? {
    guard let fh = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? fh.close() }
    guard let end = try? fh.seekToEnd() else { return nil }
    let start = end > maxBytes ? end - maxBytes : 0
    if start > 0 {
        guard (try? fh.seek(toOffset: start)) != nil else { return nil }
    }
    guard let data = try? fh.readToEnd() else { return nil }
    return String(decoding: data, as: UTF8.self)
}

private func collectCodex(_ env: UsageEnv) -> Provider? {
    let codexHome = env.environment["CODEX_HOME"].flatMap { $0.isEmpty ? nil : $0 }
        ?? (env.home as NSString).appendingPathComponent(".codex")
    let authPath = (codexHome as NSString).appendingPathComponent("auth.json")
    guard FileManager.default.fileExists(atPath: authPath) else { return nil }

    let sessionsURL = URL(fileURLWithPath: (codexHome as NSString).appendingPathComponent("sessions"))
    let cutoff = env.now.addingTimeInterval(-31 * 86_400)
    var files: [(url: URL, mtime: Date)] = []
    if let enumerator = FileManager.default.enumerator(
        at: sessionsURL,
        includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey]
    ) {
        for case let url as URL in enumerator {
            guard url.pathExtension == "jsonl",
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey]),
                  values.isRegularFile == true,
                  let mtime = values.contentModificationDate,
                  mtime >= cutoff else { continue }
            files.append((url, mtime))
        }
    }
    files.sort { $0.mtime > $1.mtime }

    var snapshots: [CodexSnapshot] = []
    for file in files.prefix(20) {
        guard let text = readTailUTF8(file.url) else { continue }
        for line in text.split(whereSeparator: \.isNewline) {
            snapshots.append(contentsOf: parseCodexRateLimitLine(String(line)))
        }
    }
    let picked = selectCodexWindows(snapshots, now: env.now)
    if picked.session == nil && picked.weekly == nil {
        return Provider(
            provider: "codex", label: "Codex", available: true,
            session: nil, weekly: nil, tokens: nil,
            note: "최근 한도 기록 없음 — codex 를 한 번 쓰면 표시됩니다"
        )
    }
    return Provider(
        provider: "codex", label: "Codex", available: true,
        session: picked.session, weekly: picked.weekly, tokens: nil
    )
}

private func collectGemini(_ env: UsageEnv, state: inout UsageState) -> Provider? {
    let id = "gemini"
    let label = "Gemini"
    guard let bin = findBinary("agy", env: env) else { return nil }
    let tokenPath = (env.home as NSString).appendingPathComponent(".gemini/antigravity-cli/antigravity-oauth-token")
    let loggedIn = FileManager.default.fileExists(atPath: tokenPath)
        || env.keychain(["find-generic-password", "-s", "gemini", "-a", "antigravity-unified"])?.status == 0
        || env.keychain(["find-generic-password", "-s", "gemini", "-a", "antigravity"])?.status == 0
    guard loggedIn else {
        return Provider(
            provider: id, label: label, available: true,
            session: nil, weekly: nil, tokens: nil,
            note: "agy 로그인을 찾지 못했습니다 — 터미널에서 agy 로 로그인하세요"
        )
    }

    if !env.realHome {
        return Provider(
            provider: id, label: label, available: true,
            session: nil, weekly: nil, tokens: nil,
            note: "격리 HOME 이라 조회 안 함"
        )
    }
    if let next = state.nextAt[id], env.now < next {
        return fallbackProvider(id: id, label: label, now: env.now, state: state)
    }
    let output = withTempCwd { cwd in
        env.run([bin, "-p", "/usage"], cwd, cliEnvironment(for: "agy", env: env), 20)
    }
    guard let output else {
        return recordFailure(
            id: id, label: label,
            note: "agy 한도 조회 실패 — 터미널에서 agy 로그인 상태를 확인하세요",
            backoff: 1800, now: env.now, state: &state
        )
    }
    guard let parsed = parseAgyUsageOutput(String(decoding: output, as: UTF8.self)) else {
        return recordFailure(
            id: id, label: label,
            note: "agy 출력 형식이 바뀌었습니다",
            backoff: 1800, now: env.now, state: &state
        )
    }
    let provider = Provider(
        provider: id, label: label, available: true,
        session: parsed.session, weekly: parsed.weekly, tokens: nil
    )
    return recordSuccess(provider, now: env.now, state: &state)
}

func findGrokCandidates(env: UsageEnv) -> [String] {
    let home = env.home as NSString
    var raw = [
        home.appendingPathComponent(".grok/bin/grok"),
        home.appendingPathComponent(".grok/bin/agent-host"),
        home.appendingPathComponent(".local/bin/grok"),
        "/opt/homebrew/bin/grok",
        "/usr/local/bin/grok",
    ]
    let pathDirs = (env.environment["PATH"] ?? "").split(separator: ":").map(String.init).filter { !$0.isEmpty }
    for dir in pathDirs {
        raw.append((dir as NSString).appendingPathComponent("grok"))
    }
    var seen = Set<String>()
    var found: [String] = []
    for candidate in raw {
        guard seen.insert(candidate).inserted else { continue }
        if env.isExecutable(candidate) {
            found.append(candidate)
        }
    }
    return found
}

func isGrokBuildPath(_ candidate: String, home: String) -> Bool {
    let resolvedCandidate = URL(fileURLWithPath: candidate).resolvingSymlinksInPath().path
    let grokRoot = URL(fileURLWithPath: (home as NSString).appendingPathComponent(".grok"))
        .resolvingSymlinksInPath().path
    let prefix = grokRoot.hasSuffix("/") ? grokRoot : grokRoot + "/"
    return resolvedCandidate.hasPrefix(prefix)
}

private func isGrokStatusJSON(_ data: Data) -> Bool {
    guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return false }
    return obj["status"] != nil
}

private func collectGrok(_ env: UsageEnv, state: inout UsageState) -> Provider? {
    let id = "grok"
    let label = "Grok"
    let otherCLINote = "다른 grok CLI 가 설치됨 — Grok Build 필요"
    let candidates = findGrokCandidates(env: env)
    guard !candidates.isEmpty else { return nil }

    let hasGrokBuild = candidates.contains { isGrokBuildPath($0, home: env.home) }
    let authPath = (env.home as NSString).appendingPathComponent(".grok/auth.json")
    guard FileManager.default.fileExists(atPath: authPath) else {
        if hasGrokBuild { return nil }
        return Provider(
            provider: id, label: label, available: true,
            session: nil, weekly: nil, tokens: nil,
            note: otherCLINote
        )
    }

    if !env.realHome {
        return Provider(
            provider: id, label: label, available: true,
            session: nil, weekly: nil, tokens: nil,
            note: "격리 HOME 이라 조회 안 함"
        )
    }
    if let next = state.nextAt[id], env.now < next {
        return fallbackProvider(id: id, label: label, now: env.now, state: state)
    }

    let childEnv = cliEnvironment(for: "grok", env: env)
    var matchedOutput: Data?
    for bin in candidates {
        let output = withTempCwd { cwd in
            env.run([bin, "usage", "--json"], cwd, childEnv, 10)
        }
        if let output, isGrokStatusJSON(output) {
            matchedOutput = output
            break
        }
    }

    guard let matchedOutput else {
        return recordFailure(
            id: id, label: label,
            note: hasGrokBuild ? "grok 한도 조회 실패" : otherCLINote,
            backoff: 240, now: env.now, state: &state
        )
    }
    guard let parsed = parseGrokUsageOutput(matchedOutput) else {
        return recordFailure(
            id: id, label: label,
            note: "grok 한도 조회 실패",
            backoff: 240, now: env.now, state: &state
        )
    }
    let provider = Provider(
        provider: id, label: label, available: true,
        session: nil, weekly: parsed.weekly, tokens: nil, billing: parsed.billing
    )
    return recordSuccess(provider, now: env.now, state: &state)
}

/// claudeDirect(설정 `claudeDirectUsageEnabled`)가 false 면 Claude 자격 증명을 읽지도, 요청을 보내지도 않는다.
func collectBuiltinUsage(_ env: UsageEnv, state: UsageState, claudeDirect: Bool) -> (providers: [Provider], state: UsageState) {
    var next = state
    var providers: [Provider] = []
    if claudeDirect {
        if let claude = collectClaude(env, state: &next) { providers.append(claude) }
    } else {
        next.claudeKeychainToken = nil  // 끈 뒤에는 토큰을 메모리에도 남기지 않는다
        next.dropProvider(ClaudeDirectUsageUI.providerID)
    }
    if let codex = collectCodex(env) { providers.append(codex) }
    if let gemini = collectGemini(env, state: &next) { providers.append(gemini) }
    if let grok = collectGrok(env, state: &next) { providers.append(grok) }
    return (providers, next)
}
