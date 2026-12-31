import Foundation

/// ChatGPT·Gemini 앱에서 나눈 일반 채팅 하나. 제목과 마지막 시각만 다루고 대화 내용은 읽지 않는다.
public struct ChatThread: Identifiable, Equatable, Sendable {
    public let id: String
    public var title: String?
    public let updated: Date

    public init(id: String, title: String?, updated: Date) {
        self.id = id
        // 여러 줄 제목은 한 줄로 잇는다. 그대로 두면 첫 줄만 보인다.
        self.title = title.map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }.flatMap { $0.isEmpty ? nil : $0 }
        self.updated = updated
    }

    /// 앱에서 그 대화를 여는 주소. 식별자가 아는 모양이 아니면 만들지 않는다.
    public static func link(_ ai: WidgetID, id: String) -> URL? {
        switch ai {
        // `codex://threads/…` 는 Codex 작업만 연다. 일반 대화는 웹 주소를 ChatGPT 앱에 넘기면 앱 안에서 열린다.
        case .gpt: UUID(uuidString: id) != nil ? URL(string: "https://chatgpt.com/c/\(id)") : nil
        case .gemini: isGemini(id) ? URL(string: "googlegemini://conversation/\(id)") : nil
        default: nil
        }
    }

    public static func isGemini(_ id: String) -> Bool {
        id.hasPrefix("c_") && (8 ... 32).contains(id.count - 2) && id.dropFirst(2).allSatisfy(\.isHexDigit)
    }

    /// 목록이 보여 줄 때: 오늘은 시각, 어제, 일주일 안은 요일, 그 앞은 날짜.
    public static func when(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        let time = date.formatted(date: .omitted, time: .shortened)
        switch days {
        case ...0: return time
        case 1: return String(localized: "어제 \(time)")
        case 2 ..< 7: return "\(calendar.weekdaySymbols[calendar.component(.weekday, from: date) - 1]) \(time)"
        default:
            // `.year(.omitted)` 은 시각까지 붙이므로 해가 같으면 연도를 아예 부르지 않는다.
            let day = Date.FormatStyle.dateTime.month().day()
            return date.formatted(calendar.isDate(date, equalTo: now, toGranularity: .year) ? day : day.year())
        }
    }
}

/// AI 페이지의 화면들.
public enum AgentTab: String, Sendable { case threads, work, web }

extension AppSettings {
    /// AI 페이지를 열면 먼저 보일 화면.
    public subscript(home ai: WidgetID) -> AgentTab {
        get { chatAgents.contains(ai) ? .web : threadAgents.contains(ai) ? .threads : .work }
        set {
            chatAgents.remove(ai)
            threadAgents.remove(ai)
            switch newValue {
            case .web: chatAgents.insert(ai)
            case .threads: threadAgents.insert(ai)
            case .work: break
            }
        }
    }
}
