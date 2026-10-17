#if os(macOS)
import Foundation

enum PresenceState: Sendable, Equatable {
    case idle
    case acting(x: Int, y: Int, caption: String)
    case highStakes(x: Int, y: Int, caption: String, hint: String)
    case asking(caption: String)      // §9: agent asked a spoken question
    case listening                     // mic open, waiting on the user
    case done

    static func from(action: String, payload: [String: Any]) -> PresenceState {
        switch action {
        case "done": return .done
        case "error": return .done
        case "ask":
            return .asking(caption: (payload["text"] as? String) ?? "…")
        case "listening":
            return .listening
        case "step":
            let caption = (payload["text"] as? String) ?? "Working…"
            let act = payload["action"] as? [String: Any]
            let x = (act?["x"] as? Int) ?? 0
            let y = (act?["y"] as? Int) ?? 0
            if (payload["high_stakes"] as? Bool) == true {
                let what = (act?["type"] as? String) ?? "act"
                return .highStakes(x: x, y: y, caption: caption, hint: "⌘⌥Esc to stop · \(what)")
            }
            return .acting(x: x, y: y, caption: caption)
        default: return .idle
        }
    }
}
#endif
