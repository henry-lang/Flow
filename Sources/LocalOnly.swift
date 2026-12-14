import CWhisper
import Foundation

func denyNetworkAccess() throws {
    var message: UnsafeMutablePointer<CChar>?
    guard dictation_deny_network(&message) == 0 else {
        defer { dictation_free_sandbox_error(message) }
        let detail = message.map { String(cString: $0) } ?? "Unknown system error."
        throw NSError(domain: "LocalOnly", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "Could not disable network access. \(detail)"
        ])
    }
}
