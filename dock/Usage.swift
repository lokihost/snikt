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
