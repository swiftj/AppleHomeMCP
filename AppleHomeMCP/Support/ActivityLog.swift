import Foundation

/// Writes a timestamped line to stderr. stdout carries the MCP protocol and nothing else.
func log(_ message: String) {
    let timestamp = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
    FileHandle.standardError.write(Data("[\(timestamp)] \(message)\n".utf8))
}
