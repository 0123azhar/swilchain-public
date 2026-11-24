@_spi(Internal) import SwilChainAgents
@_spi(Internal) import SwilChainCore
@_spi(Internal) import SwilChainRAG
@_spi(Internal) import SwilChainStore

/// Indexes a field note in the caller's database and answers from the matching passages.
func askFieldGuide(_ question: String, databasePath: String, using model: any LLM) async throws -> String {
    let database = SQLiteDatabase(path: { databasePath }) { connection in
        guard connection.exec(SQLiteRetriever.ddl) else { throw SwilError.runtime(connection.errorMessage) }
    }
    let index = SQLiteRetriever(db: database)
    try await index.ingest(scope: "harbor", source: "field-notes", text: "The lighthouse flashes amber.",
                           kind: "note", title: "Harbor lights", revision: "1", sdk: "", ttlDays: nil)

    let settings = ToolAgent.Settings(system: "Answer from the supplied sources and cite the passage number.",
                                      scopes: ["harbor"])
    let guide = ToolAgent(name: "guide", llm: model, settings: settings, retriever: index)
    return try await guide.respond(AgentInput(text: question, thread: "field-trip")).text
}
