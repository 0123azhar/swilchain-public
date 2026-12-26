// Which model answers: Apple's, on the device, or a small script where there is none.
import FoundationModels
import SwilChainCore

@available(iOS 26, *) enum OnDevice {
    static var ready: Bool { SystemLanguageModel.default.availability == .available }
}

/// Plays a model for one kind of sentence: "add … take … off". It calls the tools like a real one, so the rest of the app does not know the difference.
struct ScriptedModel: LLM {
    let id = "example:script"

    func complete(_ request: CompletionRequest) async throws -> Completion {
        try await Task.sleep(for: .milliseconds(600))
        guard let last = request.messages.last else { throw SwilError.value("there is nothing to answer") }
        if last.role == .tool { return reply("Done. \(last.said.replacingOccurrences(of: "OK: the", with: "The")).") }
        let words = last.said.lowercased().split { !$0.isLetter }.map(String.init), filler: Set = ["and", "the", "a", "an", "some", "please", "off", "me", "to", "list", "from"]
        var add: [String] = [], remove: [String] = [], removing = false
        for word in words {
            if ["remove", "take", "delete", "without"].contains(word) { removing = true }
            else if ["add", "need", "buy", "get", "put"].contains(word) { removing = false }
            else if !filler.contains(word), word.count > 2 { if removing { remove.append(word) } else { add.append(word) } }
        }
        let calls = [("add_items", add), ("remove_items", remove)].filter { !$0.1.isEmpty }
        guard !calls.isEmpty else { return reply("Tell me what to add or to take off.") }
        return reply("", calls.enumerated().map { n, c in ToolCall(id: "call-\(request.messages.count)-\(n)", name: c.0, arguments: ["items": .array(c.1.map(JSON.string))]) })
    }

    private func reply(_ text: String, _ calls: [ToolCall] = []) -> Completion {
        Completion(message: Message(role: .assistant, content: text.isEmpty ? [] : [.text(text)], toolCalls: calls), stopReason: calls.isEmpty ? .endTurn : .toolUse, usage: Usage(), model: id)
    }
}

private extension Message {
    var said: String { content.compactMap { if case .text(let t) = $0 { t } else { nil } }.joined() }
}
