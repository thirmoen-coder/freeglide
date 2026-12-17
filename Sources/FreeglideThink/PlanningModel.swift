import Foundation
import FoundationModels
import FreeglideCore

/// Package scope lets FreeglideChecks drive the exact production decoding path offline.
package protocol PlanningModel: Sendable {
    func availability() async -> SystemLanguageModel.Availability
    func supportsNorwegian() async -> Bool
    func prewarm() async
    func usage(for input: ModelInput) async throws -> InputUsage
    /// Snapshots replace one another. Only normal return commits the last one.
    func generate(_ input: ModelInput,
                  receive: @Sendable (GeneratedContent) throws -> Void) async throws
}

extension PlanningModel {
    func readiness() async -> ModelStatus {
        switch await availability() {
        case .available: return await supportsNorwegian() ? .available : .unsupported
        case .unavailable(.appleIntelligenceNotEnabled): return .disabled
        case .unavailable(.modelNotReady): return .notReady
        case .unavailable: return .unsupported
        }
    }
}

package struct InputUsage: Sendable {
    package let screen: Int
    package let total: Int
    package let context: Int

    package init(screen: Int, total: Int, context: Int) {
        self.screen = screen
        self.total = total
        self.context = context
    }

    func validate() throws {
        guard (0...512).contains(screen), (screen...2048).contains(total),
              total + ModelInput.outputLimit <= context else { throw FreeglideError.limitExceeded }
    }
}

package struct ModelInput: Sendable {
    static let outputLimit = 64
    // Allow for turn delimiters and framework formatting beyond the three counted pieces.
    static let overhead = 64
    package let screen: String
    package let prompt: String
    package let schema: GenerationSchema

    init(verb: Verb, label: String, verified: [Verb], rows: [String]) throws {
        screen = rows.joined(separator: "\n")
        let goal = PlannerText.goal(for: verb, label: label)
        prompt = PlannerText.prompt(goal: goal, verified: verified.map(\.rawValue), screen: screen)
        let root = DynamicGenerationSchema(name: "Step", properties: [
            .init(name: "action", schema: .init(name: "Action", anyOf: [verb, .ask, .stop].map(\.rawValue))),
            .init(name: "id", schema: .init(type: Int.self, guides: [.range(0...10)]))
        ])
        schema = try GenerationSchema(root: root, dependencies: [])
    }

    package func byteUsage(context: Int) throws -> InputUsage {
        let schemaBytes = try JSONEncoder().encode(schema).count
        return InputUsage(screen: screen.utf8.count,
                          total: PlannerText.instructions.utf8.count + prompt.utf8.count + schemaBytes + Self.overhead,
                          context: context)
    }
}

/// Retain at most one unused warm session. A session with a prompt is never reused.
package actor DeviceModel: PlanningModel {
    private lazy var model = SystemLanguageModel.default
    private var warm: LanguageModelSession?

    package init() {}

    package func availability() -> SystemLanguageModel.Availability { model.availability }
    package func supportsNorwegian() -> Bool { model.supportsLocale(Locale(identifier: "nb-NO")) }

    private func session() -> LanguageModelSession {
        LanguageModelSession(model: model, tools: [], instructions: Instructions(PlannerText.instructions))
    }

    package func prewarm() {
        guard warm == nil, !Task.isCancelled else { return }
        let fresh = session()
        fresh.prewarm()
        if !Task.isCancelled { warm = fresh }
    }

    package func usage(for input: ModelInput) async throws -> InputUsage {
        // On a cold turn the on-device model can load while we count tokens.
        prewarm()
        if #available(macOS 26.4, *) {
            let screen = try await model.tokenCount(for: Prompt(input.screen))
            try Task.checkCancellation()
            let instructions = try await model.tokenCount(for: Instructions(PlannerText.instructions))
            try Task.checkCancellation()
            let schema = try await model.tokenCount(for: input.schema)
            try Task.checkCancellation()
            let prompt = try await model.tokenCount(for: Prompt(input.prompt))
            return InputUsage(screen: screen, total: instructions + schema + prompt + ModelInput.overhead,
                              context: model.contextSize)
        }
        return try input.byteUsage(context: model.contextSize)
    }

    package func generate(_ input: ModelInput,
                          receive: @Sendable (GeneratedContent) throws -> Void) async throws {
        try Task.checkCancellation()
        let turn = warm ?? session()
        warm = nil
        let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: ModelInput.outputLimit)
        let stream = turn.streamResponse(to: Prompt(input.prompt), schema: input.schema, options: options)
        for try await snapshot in stream {
            try Task.checkCancellation()
            try receive(snapshot.rawContent)
        }
    }
}
