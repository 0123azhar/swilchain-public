// A shopping list that you talk to. The model answers, calls two functions of this app, and every step of it is on the screen.
// It runs on the device with Apple Intelligence (iOS 26 or later). Without it, a scripted model plays along, so that the app always runs.
import SwiftUI
import SwilChainAgents
import SwilChainCore
import SwilChainFoundationModels
import SwilChainMemory
import SwilChainStore

@main struct AssistantApp: App {
    @State private var shopping = Shopping()
    var body: some Scene { WindowGroup { ShoppingView(shopping: shopping) } }
}

struct Items: ToolArguments {
    var items: [String]
    static let argumentInfo: [String: ArgumentInfo] = ["items": "One entry for each thing, such as milk"]
}

/// The list and the conversation. The agent's tools are functions of this class, so what they change is on the screen at once.
@MainActor @Observable final class Shopping {
    struct Line: Identifiable {
        enum Kind { case you, step, answer, failure }
        let id = UUID(), kind: Kind
        var text: String
    }
    private(set) var list = ["Bread"]
    private(set) var lines: [Line] = []
    private(set) var busy = false
    private(set) var modelName = ""
    @ObservationIgnored private var agent: ToolAgent?

    private func add(_ items: [String]) -> String {
        for item in items where !list.contains(where: { $0.lowercased() == item.lowercased() }) { list.append(item.capitalized) }
        return "OK: the list is now " + list.joined(separator: ", ")
    }
    private func remove(_ items: [String]) -> String {
        let gone = Set(items.map { $0.lowercased() })
        list.removeAll { gone.contains($0.lowercased()) }
        return "OK: the list is now " + (list.isEmpty ? "empty" : list.joined(separator: ", "))
    }

    private func makeAgent() async throws -> ToolAgent {
        var model: any LLM = ScriptedModel()
        modelName = "Scripted model"
        if #available(iOS 26, *), OnDevice.ready { model = FoundationModelsLLM(); modelName = "On this iPhone" }
        let file = URL.applicationSupportDirectory.appending(path: "assistant.db").path()
        try FileManager.default.createDirectory(at: .applicationSupportDirectory, withIntermediateDirectories: true)
        let database = SQLiteDatabase(path: { file }) { c in
            guard c.exec("CREATE TABLE IF NOT EXISTS kv(key TEXT PRIMARY KEY, value TEXT)") else { throw SwilError.runtime(c.errorMessage) }
        }
        return try await ToolAgent(name: "shopping", llm: model) {
            Instructions("You keep a shopping list. Change it only with the tools. Then say in one short sentence what you did.")
            TypedTool(name: "add_items", description: "Puts things on the shopping list") { (a: Items) in await self.add(a.items) }
            TypedTool(name: "remove_items", description: "Takes things off the shopping list") { (a: Items) in await self.remove(a.items) }
            History(KVConversationMemory(store: database, prefix: "chat."))
            RetryPolicy()
        }
    }

    func send(_ text: String) async {
        guard !busy, !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        busy = true
        defer { busy = false }
        lines.append(Line(kind: .you, text: text))
        do {
            if agent == nil { agent = try await makeAgent() }
            for try await event in agent!.stream(AgentInput(text: text, thread: "list")) {
                switch event {
                case .toolCall(let call): lines.append(Line(kind: .step, text: "\(call.name)  \(call.arguments["items"].strings.joined(separator: ", "))"))
                case .done(let output): lines.append(Line(kind: .answer, text: output.text))
                default: break                              // .textDelta brings the answer word by word, .toolResult what a tool said
                }
            }
        } catch { lines.append(Line(kind: .failure, text: "\(error)")) }
    }
}

struct ShoppingView: View {
    let shopping: Shopping
    @State private var text = ""

    var body: some View {
        NavigationStack {
            List {
                Section("List") {
                    ForEach(shopping.list, id: \.self) { Label($0, systemImage: "circle") }
                    if shopping.list.isEmpty { Text("Nothing to buy").foregroundStyle(.secondary) }
                }
                Section("Conversation") {
                    if shopping.lines.isEmpty { Text("Try: Add milk and eggs, and take the bread off.").foregroundStyle(.secondary) }
                    ForEach(shopping.lines) { line in
                        switch line.kind {
                        case .you: Text(line.text).bold()
                        case .step: Label(line.text, systemImage: "wrench.and.screwdriver").font(.footnote.monospaced()).foregroundStyle(.indigo)
                        case .answer: Text(line.text)
                        case .failure: Label(line.text, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                        }
                    }
                    if shopping.busy { ProgressView() }
                }
            }
            .animation(.default, value: shopping.list)
            .navigationTitle("Shopping")
            .toolbar { Text(shopping.modelName).font(.caption).foregroundStyle(.secondary) }
            .safeAreaInset(edge: .bottom) {
                HStack {
                    TextField("What do you need?", text: $text).textFieldStyle(.roundedBorder).onSubmit(send)
                    Button("Send", systemImage: "arrow.up.circle.fill", action: send).labelStyle(.iconOnly).font(.title).disabled(shopping.busy)
                }.padding().background(.bar)
            }
            .task { if let first = ProcessInfo.processInfo.environment["ASK"] { await shopping.send(first) } }      // for a picture or a test
        }
    }

    private func send() {
        let said = text
        text = ""
        Task { await shopping.send(said) }
    }
}
