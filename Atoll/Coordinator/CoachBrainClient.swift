import Foundation

enum CoachBrainProvider: String, CaseIterable, Sendable {
    case local
    case gemini
    case openai
    case custom
}

struct CoachBrainConfig: Sendable {
    let provider: CoachBrainProvider
    let model: String
    let apiKey: String?
    let customBaseURL: String?
    let defaultUnit: WeightUnit
    let timeoutSeconds: TimeInterval

    init(
        provider: CoachBrainProvider,
        model: String,
        apiKey: String? = nil,
        customBaseURL: String? = nil,
        defaultUnit: WeightUnit = .kg,
        timeoutSeconds: TimeInterval = 20
    ) {
        self.provider = provider
        self.model = model
        self.apiKey = apiKey
        self.customBaseURL = customBaseURL
        self.defaultUnit = defaultUnit
        self.timeoutSeconds = timeoutSeconds
    }
}

struct CoachBrainUsage: Sendable {
    var inputTokens: Int
    var cachedInputTokens: Int
    var outputTokens: Int

    init(inputTokens: Int = 0, cachedInputTokens: Int = 0, outputTokens: Int = 0) {
        self.inputTokens = inputTokens
        self.cachedInputTokens = cachedInputTokens
        self.outputTokens = outputTokens
    }

    static func + (lhs: CoachBrainUsage, rhs: CoachBrainUsage) -> CoachBrainUsage {
        CoachBrainUsage(
            inputTokens: lhs.inputTokens + rhs.inputTokens,
            cachedInputTokens: lhs.cachedInputTokens + rhs.cachedInputTokens,
            outputTokens: lhs.outputTokens + rhs.outputTokens
        )
    }
}

struct CoachBrainReply: Sendable {
    let text: String
    let executedTools: Int
    let askedClarification: Bool
    let usage: CoachBrainUsage
}

enum CoachBrainError: LocalizedError, Sendable {
    case unsupportedProvider
    case missingAPIKey(String)
    case invalidEndpoint
    case httpError(statusCode: Int, message: String)
    case malformedResponse(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedProvider:
            return "Cloud AI is not selected."
        case .missingAPIKey(let name):
            return "Add your \(name) API key in Settings."
        case .invalidEndpoint:
            return "Check the custom coach endpoint URL in Settings."
        case .httpError(let statusCode, let message):
            return message.isEmpty ? "Coach service returned HTTP \(statusCode)." : "Coach error (\(statusCode)): \(message)"
        case .malformedResponse(let detail):
            return detail
        }
    }
}

/// Zero-dependency HTTP client for Gemini and OpenAI-compatible tool-calling models.
/// Implements a strict commit-before-speak loop with deterministic per-call UUIDs
/// so retries never duplicate SQLite writes.
final class CoachBrainClient: Sendable {
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func respond(
        userMessage: String,
        context: String,
        recentTurns: [CoachTurn] = [],
        config: CoachBrainConfig,
        turnID: UUID,
        preferReasoning: Bool = false,
        isWorkoutActive: Bool? = nil,
        executeTool: @MainActor (CoachCommand, UUID) async throws -> String
    ) async throws -> CoachBrainReply {
        switch config.provider {
        case .local:
            throw CoachBrainError.unsupportedProvider
        case .gemini:
            return try await respondGemini(
                userMessage: userMessage,
                context: context,
                recentTurns: recentTurns,
                config: config,
                turnID: turnID,
                preferReasoning: preferReasoning,
                isWorkoutActive: isWorkoutActive,
                executeTool: executeTool
            )
        case .openai where Self.isOpenAIReasoningModel(config.model):
            return try await respondOpenAIResponses(
                userMessage: userMessage,
                context: context,
                recentTurns: recentTurns,
                config: config,
                turnID: turnID,
                preferReasoning: preferReasoning,
                isWorkoutActive: isWorkoutActive,
                executeTool: executeTool
            )
        case .openai, .custom:
            return try await respondOpenAICompatible(
                userMessage: userMessage,
                context: context,
                recentTurns: recentTurns,
                config: config,
                turnID: turnID,
                preferReasoning: preferReasoning,
                isWorkoutActive: isWorkoutActive,
                executeTool: executeTool
            )
        }
    }

    func extractPostWorkoutMemories(
        record: CompletedWorkoutRecord,
        conversation: [CoachTurn],
        existingNotes: [CoachingNote],
        config: CoachBrainConfig
    ) async throws -> (memories: [(CoachingNote.Category, String)], usage: CoachBrainUsage) {
        guard config.provider != .local else {
            throw CoachBrainError.unsupportedProvider
        }

        let prompt = buildMemoryExtractionPrompt(
            record: record,
            conversation: conversation,
            existingNotes: existingNotes
        )

        let rawText: String
        let usage: CoachBrainUsage

        switch config.provider {
        case .local:
            throw CoachBrainError.unsupportedProvider
        case .gemini:
            let model = config.model.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !model.isEmpty else { throw CoachBrainError.malformedResponse("Select a Gemini model.") }
            guard let apiKey = config.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !apiKey.isEmpty else {
                throw CoachBrainError.missingAPIKey("Gemini")
            }
            let url = try geminiURL(model: model)
            let body: [String: Any] = [
                "systemInstruction": [
                    "parts": [["text": Self.memoryExtractorSystemPrompt]]
                ],
                "contents": [
                    ["role": "user", "parts": [["text": prompt]]]
                ],
                "generationConfig": [
                    "temperature": 0.1,
                    "maxOutputTokens": 400,
                    "responseMimeType": "application/json"
                ]
            ]
            let json = try await postJSON(
                url: url,
                body: body,
                headers: ["x-goog-api-key": apiKey],
                timeout: config.timeoutSeconds
            )
            usage = parseGeminiUsage(json)
            rawText = extractGeminiText(from: json)

        case .openai, .custom:
            let url = try openAIChatCompletionsURL(config: config)
            var headers: [String: String] = [:]
            if let apiKey = config.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !apiKey.isEmpty {
                headers["Authorization"] = "Bearer \(apiKey)"
            } else if config.provider == .openai {
                throw CoachBrainError.missingAPIKey("OpenAI")
            }
            var body: [String: Any] = [
                "model": config.model,
                "messages": [
                    ["role": "system", "content": Self.memoryExtractorSystemPrompt],
                    ["role": "user", "content": prompt]
                ]
            ]
            Self.applyOpenAIParameters(&body, model: config.model, maxTokens: 400, temperature: 0.1, reasoningEffort: "low")
            if config.provider == .openai {
                body["response_format"] = ["type": "json_object"]
                body["store"] = false
            }
            let json = try await postJSON(
                url: url,
                body: body,
                headers: headers,
                timeout: config.timeoutSeconds
            )
            usage = parseOpenAIUsage(json)
            rawText = extractOpenAIText(from: json)
        }

        let parsed = parseExtractedMemories(from: rawText)
        return (memories: parsed, usage: usage)
    }

    // MARK: - Gemini Tool Loop

    private func respondGemini(
        userMessage: String,
        context: String,
        recentTurns: [CoachTurn],
        config: CoachBrainConfig,
        turnID: UUID,
        preferReasoning: Bool,
        isWorkoutActive: Bool?,
        executeTool: @MainActor (CoachCommand, UUID) async throws -> String
    ) async throws -> CoachBrainReply {
        let model = config.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else { throw CoachBrainError.malformedResponse("Select a Gemini model.") }
        guard let apiKey = config.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !apiKey.isEmpty else {
            throw CoachBrainError.missingAPIKey("Gemini")
        }

        let url = try geminiURL(model: model)
        let headers = ["x-goog-api-key": apiKey]
        var contents: [[String: Any]] = []
        for turn in recentTurns.suffix(8) {
            let q = turn.question.trimmingCharacters(in: .whitespacesAndNewlines)
            let a = turn.answer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !q.isEmpty { contents.append(["role": "user", "parts": [["text": String(q.prefix(400))]]]) }
            if !a.isEmpty { contents.append(["role": "model", "parts": [["text": String(a.prefix(400))]]]) }
        }
        let userContent: [String: Any] = [
            "role": "user",
            "parts": [["text": composeUserPrompt(userMessage: userMessage, context: context)]]
        ]
        contents.append(userContent)

        let firstBody: [String: Any] = [
            "systemInstruction": [
                "parts": [["text": CoachToolCatalog.systemPrompt]]
            ],
            "contents": contents,
            "tools": [
                ["functionDeclarations": CoachToolCatalog.geminiFunctionDeclarationsJSON(isWorkoutActive: isWorkoutActive)]
            ],
            "generationConfig": [
                "temperature": 0.2,
                "maxOutputTokens": 360
            ]
        ]

        let firstJSON = try await postJSON(url: url, body: firstBody, headers: headers, timeout: config.timeoutSeconds)
        var totalUsage = parseGeminiUsage(firstJSON)

        guard let candidates = firstJSON["candidates"] as? [[String: Any]],
              let modelContent = candidates.first?["content"] as? [String: Any],
              let parts = modelContent["parts"] as? [[String: Any]] else {
            throw CoachBrainError.malformedResponse("Gemini returned an empty response.")
        }

        var toolCalls: [CoachToolCall] = []
        for (idx, part) in parts.enumerated() {
            if let call = part["functionCall"] as? [String: Any],
               let name = call["name"] as? String {
                let argsObject = call["args"] ?? [String: Any]()
                let argsJSON = serializeJSONObject(argsObject)
                let id = (call["id"] as? String) ?? "gemini_\(idx)"
                toolCalls.append(CoachToolCall(id: id, name: name, argumentsJSON: argsJSON))
            }
        }

        if toolCalls.isEmpty {
            let text = parts.compactMap { $0["text"] as? String }.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else {
                throw CoachBrainError.malformedResponse("Gemini returned no spoken reply.")
            }
            return CoachBrainReply(text: text, executedTools: 0, askedClarification: false, usage: totalUsage)
        }

        let execution = try await decodeAndExecute(
            toolCalls: toolCalls,
            defaultUnit: config.defaultUnit,
            turnID: turnID,
            executeTool: executeTool
        )

        if let clarification = execution.clarification {
            return CoachBrainReply(text: clarification, executedTools: 0, askedClarification: true, usage: totalUsage)
        }

        let fallbackText = execution.spokenReply ?? execution.fallbackReply
        if !Self.needsSynthesisRoundTrip(toolCalls: toolCalls, preferReasoning: preferReasoning, fallbackReply: fallbackText) {
            return CoachBrainReply(
                text: fallbackText,
                executedTools: execution.executedCommands,
                askedClarification: false,
                usage: totalUsage
            )
        }

        let functionResponseParts: [[String: Any]] = execution.toolOutputs.map { output in
            [
                "functionResponse": [
                    "name": output.call.name,
                    "response": ["result": output.result]
                ]
            ]
        }

        let secondBody: [String: Any] = [
            "systemInstruction": [
                "parts": [["text": CoachToolCatalog.systemPrompt]]
            ],
            "contents": [
                userContent,
                modelContent,
                ["role": "user", "parts": functionResponseParts]
            ],
            "generationConfig": [
                "temperature": 0.2,
                "maxOutputTokens": 320
            ]
        ]

        do {
            let secondJSON = try await postJSON(url: url, body: secondBody, headers: headers, timeout: config.timeoutSeconds)
            totalUsage = totalUsage + parseGeminiUsage(secondJSON)
            let synth = extractGeminiText(from: secondJSON)
            return CoachBrainReply(
                text: synth.isEmpty ? fallbackText : synth,
                executedTools: execution.executedCommands,
                askedClarification: false,
                usage: totalUsage
            )
        } catch {
            return CoachBrainReply(
                text: fallbackText,
                executedTools: execution.executedCommands,
                askedClarification: false,
                usage: totalUsage
            )
        }
    }

    // MARK: - OpenAI Responses API (Reasoning + Function Tools)

    private func respondOpenAIResponses(
        userMessage: String,
        context: String,
        recentTurns: [CoachTurn],
        config: CoachBrainConfig,
        turnID: UUID,
        preferReasoning: Bool,
        isWorkoutActive: Bool?,
        executeTool: @MainActor (CoachCommand, UUID) async throws -> String
    ) async throws -> CoachBrainReply {
        guard let apiKey = config.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !apiKey.isEmpty else {
            throw CoachBrainError.missingAPIKey("OpenAI")
        }
        guard let url = URL(string: "https://api.openai.com/v1/responses") else {
            throw CoachBrainError.invalidEndpoint
        }
        let headers = ["Authorization": "Bearer \(apiKey)"]

        var initialInput: [[String: Any]] = []
        for turn in recentTurns.suffix(8) {
            let q = turn.question.trimmingCharacters(in: .whitespacesAndNewlines)
            let a = turn.answer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !q.isEmpty { initialInput.append(["role": "user", "content": String(q.prefix(400))]) }
            if !a.isEmpty { initialInput.append(["role": "assistant", "content": String(a.prefix(400))]) }
        }
        initialInput.append([
            "role": "user",
            "content": composeUserPrompt(userMessage: userMessage, context: context)
        ])

        let maxTokens = preferReasoning ? 500 : 400
        let effort = preferReasoning ? "low" : "none"
        let firstBody: [String: Any] = [
            "model": config.model,
            "instructions": CoachToolCatalog.systemPrompt,
            "input": initialInput,
            "tools": CoachToolCatalog.openAIResponsesToolsJSON(isWorkoutActive: isWorkoutActive),
            "tool_choice": "auto",
            "reasoning": ["effort": effort],
            "max_output_tokens": maxTokens,
            "store": false
        ]

        let firstJSON = try await postJSON(url: url, body: firstBody, headers: headers, timeout: config.timeoutSeconds)
        var totalUsage = parseOpenAIResponsesUsage(firstJSON)

        let outputItems = firstJSON["output"] as? [[String: Any]] ?? []
        var toolCalls: [CoachToolCall] = []
        for (idx, item) in outputItems.enumerated() {
            guard (item["type"] as? String) == "function_call",
                  let name = item["name"] as? String else { continue }
            let id = (item["call_id"] as? String) ?? (item["id"] as? String) ?? "call_\(idx)"
            let argsString: String
            if let str = item["arguments"] as? String {
                argsString = str
            } else if let obj = item["arguments"] {
                argsString = serializeJSONObject(obj)
            } else {
                argsString = "{}"
            }
            toolCalls.append(CoachToolCall(id: id, name: name, argumentsJSON: argsString))
        }

        if toolCalls.isEmpty {
            let text = extractOpenAIResponsesText(from: firstJSON)
            guard !text.isEmpty else {
                throw CoachBrainError.malformedResponse("OpenAI returned no spoken reply.")
            }
            return CoachBrainReply(text: text, executedTools: 0, askedClarification: false, usage: totalUsage)
        }

        let execution = try await decodeAndExecute(
            toolCalls: toolCalls,
            defaultUnit: config.defaultUnit,
            turnID: turnID,
            executeTool: executeTool
        )

        if let clarification = execution.clarification {
            return CoachBrainReply(text: clarification, executedTools: 0, askedClarification: true, usage: totalUsage)
        }

        let fallbackText = execution.spokenReply ?? execution.fallbackReply
        if !Self.needsSynthesisRoundTrip(toolCalls: toolCalls, preferReasoning: preferReasoning, fallbackReply: fallbackText) {
            return CoachBrainReply(
                text: fallbackText,
                executedTools: execution.executedCommands,
                askedClarification: false,
                usage: totalUsage
            )
        }

        var secondInput: [[String: Any]] = initialInput + outputItems
        for output in execution.toolOutputs {
            secondInput.append([
                "type": "function_call_output",
                "call_id": output.call.id,
                "output": output.result
            ])
        }

        let secondBody: [String: Any] = [
            "model": config.model,
            "instructions": CoachToolCatalog.systemPrompt,
            "input": secondInput,
            "reasoning": ["effort": effort],
            "max_output_tokens": maxTokens,
            "store": false
        ]

        do {
            let secondJSON = try await postJSON(url: url, body: secondBody, headers: headers, timeout: config.timeoutSeconds)
            totalUsage = totalUsage + parseOpenAIResponsesUsage(secondJSON)
            let synth = extractOpenAIResponsesText(from: secondJSON)
            return CoachBrainReply(
                text: synth.isEmpty ? fallbackText : synth,
                executedTools: execution.executedCommands,
                askedClarification: false,
                usage: totalUsage
            )
        } catch {
            return CoachBrainReply(
                text: fallbackText,
                executedTools: execution.executedCommands,
                askedClarification: false,
                usage: totalUsage
            )
        }
    }

    private func parseOpenAIResponsesUsage(_ json: [String: Any]) -> CoachBrainUsage {
        guard let usage = json["usage"] as? [String: Any] else { return CoachBrainUsage() }
        let input = (usage["input_tokens"] as? Int) ?? 0
        let output = (usage["output_tokens"] as? Int) ?? 0
        let details = usage["input_tokens_details"] as? [String: Any]
        let cached = (details?["cached_tokens"] as? Int) ?? 0
        return CoachBrainUsage(inputTokens: input, cachedInputTokens: cached, outputTokens: output)
    }

    private func extractOpenAIResponsesText(from json: [String: Any]) -> String {
        if let direct = json["output_text"] as? String {
            let trimmed = direct.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        guard let output = json["output"] as? [[String: Any]] else { return "" }
        var pieces: [String] = []
        for item in output where (item["type"] as? String) == "message" {
            guard let content = item["content"] as? [[String: Any]] else { continue }
            for part in content where (part["type"] as? String) == "output_text" {
                if let text = part["text"] as? String {
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { pieces.append(trimmed) }
                }
            }
        }
        return pieces.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - OpenAI / Custom Compatible Tool Loop

    private func respondOpenAICompatible(
        userMessage: String,
        context: String,
        recentTurns: [CoachTurn],
        config: CoachBrainConfig,
        turnID: UUID,
        preferReasoning: Bool,
        isWorkoutActive: Bool?,
        executeTool: @MainActor (CoachCommand, UUID) async throws -> String
    ) async throws -> CoachBrainReply {
        let url = try openAIChatCompletionsURL(config: config)
        var headers: [String: String] = [:]
        if let apiKey = config.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !apiKey.isEmpty {
            headers["Authorization"] = "Bearer \(apiKey)"
        } else if config.provider == .openai {
            throw CoachBrainError.missingAPIKey("OpenAI")
        }

        let systemMessage: [String: Any] = ["role": "system", "content": CoachToolCatalog.systemPrompt]
        var historyMessages: [[String: Any]] = [systemMessage]
        for turn in recentTurns.suffix(8) {
            let q = turn.question.trimmingCharacters(in: .whitespacesAndNewlines)
            let a = turn.answer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !q.isEmpty { historyMessages.append(["role": "user", "content": String(q.prefix(400))]) }
            if !a.isEmpty { historyMessages.append(["role": "assistant", "content": String(a.prefix(400))]) }
        }
        let userMessageObj: [String: Any] = [
            "role": "user",
            "content": composeUserPrompt(userMessage: userMessage, context: context)
        ]
        historyMessages.append(userMessageObj)

        // On /chat/completions, reasoning models forbid non-"none" reasoning_effort with function tools.
        let effort = Self.isOpenAIReasoningModel(config.model) ? "none" : "low"
        let maxTokens = preferReasoning ? 500 : 360
        var firstBody: [String: Any] = [
            "model": config.model,
            "messages": historyMessages,
            "tools": CoachToolCatalog.openAIToolsJSON(isWorkoutActive: isWorkoutActive),
            "tool_choice": "auto"
        ]
        if config.provider == .openai {
            firstBody["store"] = false
        }
        Self.applyOpenAIParameters(&firstBody, model: config.model, maxTokens: maxTokens, temperature: 0.2, reasoningEffort: effort)

        let firstJSON = try await postJSON(url: url, body: firstBody, headers: headers, timeout: config.timeoutSeconds)
        var totalUsage = parseOpenAIUsage(firstJSON)

        guard let choices = firstJSON["choices"] as? [[String: Any]],
              let assistantMessage = choices.first?["message"] as? [String: Any] else {
            throw CoachBrainError.malformedResponse("Coach service returned an empty response.")
        }

        let rawToolCalls = assistantMessage["tool_calls"] as? [[String: Any]] ?? []
        if rawToolCalls.isEmpty {
            let text = (assistantMessage["content"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else {
                throw CoachBrainError.malformedResponse("Coach service returned no spoken reply.")
            }
            return CoachBrainReply(text: text, executedTools: 0, askedClarification: false, usage: totalUsage)
        }

        var toolCalls: [CoachToolCall] = []
        for (idx, raw) in rawToolCalls.enumerated() {
            guard let function = raw["function"] as? [String: Any],
                  let name = function["name"] as? String else { continue }
            let id = (raw["id"] as? String) ?? "call_\(idx)"
            let argsString: String
            if let str = function["arguments"] as? String {
                argsString = str
            } else if let obj = function["arguments"] {
                argsString = serializeJSONObject(obj)
            } else {
                argsString = "{}"
            }
            toolCalls.append(CoachToolCall(id: id, name: name, argumentsJSON: argsString))
        }

        let execution = try await decodeAndExecute(
            toolCalls: toolCalls,
            defaultUnit: config.defaultUnit,
            turnID: turnID,
            executeTool: executeTool
        )

        if let clarification = execution.clarification {
            return CoachBrainReply(text: clarification, executedTools: 0, askedClarification: true, usage: totalUsage)
        }

        let fallbackText = execution.spokenReply ?? execution.fallbackReply
        if !Self.needsSynthesisRoundTrip(toolCalls: toolCalls, preferReasoning: preferReasoning, fallbackReply: fallbackText) {
            return CoachBrainReply(
                text: fallbackText,
                executedTools: execution.executedCommands,
                askedClarification: false,
                usage: totalUsage
            )
        }

        var messages: [[String: Any]] = [systemMessage, userMessageObj, assistantMessage]
        for output in execution.toolOutputs {
            messages.append([
                "role": "tool",
                "tool_call_id": output.call.id,
                "content": output.result
            ])
        }

        var secondBody: [String: Any] = [
            "model": config.model,
            "messages": messages
        ]
        if config.provider == .openai {
            secondBody["store"] = false
        }
        Self.applyOpenAIParameters(&secondBody, model: config.model, maxTokens: maxTokens, temperature: 0.2, reasoningEffort: effort)

        do {
            let secondJSON = try await postJSON(url: url, body: secondBody, headers: headers, timeout: config.timeoutSeconds)
            totalUsage = totalUsage + parseOpenAIUsage(secondJSON)
            let synth = extractOpenAIText(from: secondJSON)
            return CoachBrainReply(
                text: synth.isEmpty ? fallbackText : synth,
                executedTools: execution.executedCommands,
                askedClarification: false,
                usage: totalUsage
            )
        } catch {
            return CoachBrainReply(
                text: fallbackText,
                executedTools: execution.executedCommands,
                askedClarification: false,
                usage: totalUsage
            )
        }
    }

    // MARK: - Decode & Commit-Before-Speak Execution

    private struct ToolExecutionResult {
        let clarification: String?
        let toolOutputs: [(call: CoachToolCall, result: String)]
        let executedCommands: Int
        let fallbackReply: String
        let spokenReply: String?
        let hadError: Bool
    }

    private func decodeAndExecute(
        toolCalls: [CoachToolCall],
        defaultUnit: WeightUnit,
        turnID: UUID,
        executeTool: @MainActor (CoachCommand, UUID) async throws -> String
    ) async throws -> ToolExecutionResult {
        // First decode ALL tool calls so we catch ask_clarification or schema errors before any SQLite write.
        var decodedGroups: [(call: CoachToolCall, decoded: [CoachToolDecoded])] = []
        var candidateSpokenReply: String?
        for call in toolCalls {
            let decoded: [CoachToolDecoded]
            do {
                decoded = try CoachToolCatalog.decodeAll(call, defaultUnit: defaultUnit)
            } catch {
                // Treat invalid/incomplete tool arguments as a zero-write clarification question.
                return ToolExecutionResult(
                    clarification: error.localizedDescription,
                    toolOutputs: [],
                    executedCommands: 0,
                    fallbackReply: error.localizedDescription,
                    spokenReply: nil,
                    hadError: true
                )
            }
            if case .clarify(let question) = decoded.first {
                return ToolExecutionResult(
                    clarification: question,
                    toolOutputs: [],
                    executedCommands: 0,
                    fallbackReply: question,
                    spokenReply: nil,
                    hadError: false
                )
            }
            for item in decoded {
                if case .clarify(let question) = item {
                    return ToolExecutionResult(
                        clarification: question,
                        toolOutputs: [],
                        executedCommands: 0,
                        fallbackReply: question,
                        spokenReply: nil,
                        hadError: false
                    )
                }
            }
            if let extracted = Self.extractSpokenReply(from: call.argumentsJSON) {
                candidateSpokenReply = extracted
            }
            decodedGroups.append((call: call, decoded: decoded))
        }

        // Now execute sequentially on @MainActor with deterministic per-command UUIDs derived from (turnID, commandIndex).
        var outputs: [(call: CoachToolCall, result: String)] = []
        var summaries: [String] = []
        var commandIndex = 0
        var hadError = false

        for group in decodedGroups {
            var groupResults: [String] = []
            for item in group.decoded {
                guard case .command(let command) = item else { continue }
                let callUUID = Self.deterministicUUID(turnID: turnID, index: commandIndex)
                commandIndex += 1
                do {
                    let result = try await executeTool(command, callUUID)
                    if result == "Already applied." { hadError = true }
                    groupResults.append(result)
                    if !result.isEmpty { summaries.append(result) }
                } catch {
                    hadError = true
                    let message = error.localizedDescription
                    groupResults.append("ERROR: \(message)")
                    summaries.append(message)
                }
            }
            outputs.append((call: group.call, result: groupResults.joined(separator: " ")))
        }

        let fallback = summaries.isEmpty ? "Done." : summaries.joined(separator: " ")
        return ToolExecutionResult(
            clarification: nil,
            toolOutputs: outputs,
            executedCommands: commandIndex,
            fallbackReply: fallback,
            spokenReply: hadError ? nil : candidateSpokenReply,
            hadError: hadError
        )
    }

    private static func extractSpokenReply(from argumentsJSON: String) -> String? {
        guard let data = argumentsJSON.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let reply = obj["spoken_reply"] as? String else {
            return nil
        }
        let trimmed = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Deterministically derives a repeatable UUID from `(turnID, index)` using byte mixing.
    /// Guarantees retries of the same turn produce identical SQLite request receipts.
    static func deterministicUUID(turnID: UUID, index: Int) -> UUID {
        let base = withUnsafeBytes(of: turnID.uuid) { Data($0) }
        var h1: UInt64 = 0xcbf29ce484222325
        var h2: UInt64 = 0x9e3779b97f4a7c15
        for (i, byte) in base.enumerated() {
            h1 ^= UInt64(byte) &+ UInt64(i &* 31)
            h1 &*= 0x100000001b3
            h2 ^= UInt64(byte) &+ 0x517cc1b727220a95
            h2 &*= 0xbf58476d1ce4e5b9
        }
        let idx = UInt64(bitPattern: Int64(index))
        h1 ^= idx &* 0x94d049bb133111eb
        h1 = (h1 ^ (h1 >> 30)) &* 0xbf58476d1ce4e5b9
        h1 = (h1 ^ (h1 >> 27)) &* 0x94d049bb133111eb
        h1 ^= (h1 >> 31)

        h2 ^= (idx &+ 1) &* 0x2545f4914f6cdd1d
        h2 = (h2 ^ (h2 >> 30)) &* 0x94d049bb133111eb
        h2 = (h2 ^ (h2 >> 27)) &* 0xbf58476d1ce4e5b9
        h2 ^= (h2 >> 31)

        var bytes = [UInt8](repeating: 0, count: 16)
        for i in 0..<8 {
            bytes[i] = UInt8(truncatingIfNeeded: h1 >> (i * 8))
            bytes[i + 8] = UInt8(truncatingIfNeeded: h2 >> (i * 8))
        }
        // RFC 4122 version 5 / variant bits
        bytes[6] = (bytes[6] & 0x0f) | 0x50
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    // MARK: - HTTP & JSON Helpers

    private func geminiURL(model: String) throws -> URL {
        guard let encoded = model.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(encoded):generateContent") else {
            throw CoachBrainError.invalidEndpoint
        }
        return url
    }

    private func openAIChatCompletionsURL(config: CoachBrainConfig) throws -> URL {
        let base: String
        if config.provider == .openai {
            base = "https://api.openai.com/v1"
        } else {
            guard let custom = config.customBaseURL?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty else {
                throw CoachBrainError.invalidEndpoint
            }
            base = custom
        }
        var normalized = base
        while normalized.hasSuffix("/") { normalized.removeLast() }
        let full = normalized.hasSuffix("/chat/completions") ? normalized : "\(normalized)/chat/completions"
        guard let url = URL(string: full),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else {
            throw CoachBrainError.invalidEndpoint
        }
        return url
    }

    private static let toolsRequiringSynthesis: Set<String> = [
        "get_exercise_history",
        "get_exercise_progress",
        "get_workout_summary",
        "get_heart_rate",
        "get_rest_remaining",
        "undo_last_action"
    ]

    private static func needsSynthesisRoundTrip(
        toolCalls: [CoachToolCall],
        preferReasoning: Bool,
        fallbackReply: String
    ) -> Bool {
        if preferReasoning { return true }
        if fallbackReply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        return toolCalls.contains { toolsRequiringSynthesis.contains($0.name) }
    }

    private static func isOpenAIReasoningModel(_ model: String) -> Bool {
        let lower = model.lowercased()
        return lower.hasPrefix("gpt-6") || lower.hasPrefix("gpt-5")
            || lower.hasPrefix("o1") || lower.hasPrefix("o3") || lower.hasPrefix("o4")
    }

    private static func applyOpenAIParameters(
        _ body: inout [String: Any],
        model: String,
        maxTokens: Int,
        temperature: Double,
        reasoningEffort: String
    ) {
        if isOpenAIReasoningModel(model) {
            body["max_completion_tokens"] = maxTokens
            body["reasoning_effort"] = reasoningEffort
        } else {
            body["max_tokens"] = maxTokens
            body["temperature"] = temperature
        }
    }

    private func postJSON(
        url: URL,
        body: [String: Any],
        headers: [String: String],
        timeout: TimeInterval
    ) async throws -> [String: Any] {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw CoachBrainError.malformedResponse("Invalid network response.")
        }

        let jsonObject = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard (200...299).contains(http.statusCode) else {
            let errorMessage: String
            if let err = jsonObject?["error"] as? [String: Any], let msg = err["message"] as? String {
                errorMessage = msg
            } else {
                errorMessage = String(data: data.prefix(240), encoding: .utf8) ?? ""
            }
            throw CoachBrainError.httpError(statusCode: http.statusCode, message: errorMessage)
        }

        guard let json = jsonObject else {
            throw CoachBrainError.malformedResponse("Coach service returned invalid JSON.")
        }
        return json
    }

    private func composeUserPrompt(userMessage: String, context: String) -> String {
        """
        LOCAL WORKOUT CONTEXT:
        \(context)

        USER SAID:
        \(userMessage)
        """
    }

    private func serializeJSONObject(_ object: Any) -> String {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }

    private func extractGeminiText(from json: [String: Any]) -> String {
        guard let candidates = json["candidates"] as? [[String: Any]],
              let content = candidates.first?["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]] else {
            return ""
        }
        return parts.compactMap { $0["text"] as? String }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func extractOpenAIText(from json: [String: Any]) -> String {
        guard let choices = json["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String else {
            return ""
        }
        return content.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func parseGeminiUsage(_ json: [String: Any]) -> CoachBrainUsage {
        guard let usage = json["usageMetadata"] as? [String: Any] else { return CoachBrainUsage() }
        return CoachBrainUsage(
            inputTokens: usage["promptTokenCount"] as? Int ?? 0,
            cachedInputTokens: usage["cachedContentTokenCount"] as? Int ?? 0,
            outputTokens: usage["candidatesTokenCount"] as? Int ?? 0
        )
    }

    private func parseOpenAIUsage(_ json: [String: Any]) -> CoachBrainUsage {
        guard let usage = json["usage"] as? [String: Any] else { return CoachBrainUsage() }
        let details = usage["prompt_tokens_details"] as? [String: Any]
        return CoachBrainUsage(
            inputTokens: usage["prompt_tokens"] as? Int ?? 0,
            cachedInputTokens: details?["cached_tokens"] as? Int ?? 0,
            outputTokens: usage["completion_tokens"] as? Int ?? 0
        )
    }

    // MARK: - Memory Extraction

    private static let memoryExtractorSystemPrompt = """
    You extract durable, long-term coaching facts from a completed workout transcript.
    Return STRICT JSON matching:
    {"memories":[{"category":"goal|constraint|preference|decision","text":"..."}]}

    Rules:
    - ONLY include genuinely durable facts useful weeks later (injuries, joint pain, equipment limits, goals, rest/exercise preferences, training decisions).
    - NEVER include routine sets, weights, reps, timestamps, or duplicates of existing memories.
    - Keep each memory concise (one sentence, under 180 characters).
    - If nothing durable was mentioned, return {"memories":[]}.
    """

    private func buildMemoryExtractionPrompt(
        record: CompletedWorkoutRecord,
        conversation: [CoachTurn],
        existingNotes: [CoachingNote]
    ) -> String {
        var lines: [String] = []
        lines.append("WORKOUT: \(record.title) (\(record.kind.displayName), \(Int(record.activeDurationSeconds / 60)) min)")
        if let note = record.notes, !note.isEmpty {
            lines.append("WORKOUT_NOTE: \(note)")
        }
        let exerciseNotes = record.exercises.compactMap { ex -> String? in
            guard let n = ex.notes, !n.isEmpty else { return nil }
            return "\(ex.title): \(n)"
        }
        if !exerciseNotes.isEmpty {
            lines.append("EXERCISE_NOTES:\n- " + exerciseNotes.joined(separator: "\n- "))
        }
        let setNotes = record.loggedSets.compactMap { set -> String? in
            guard let n = set.note, !n.isEmpty else { return nil }
            return "\(set.exerciseTitle): \(n)"
        }
        if !setNotes.isEmpty {
            lines.append("SET_NOTES:\n- " + setNotes.prefix(10).joined(separator: "\n- "))
        }
        if !conversation.isEmpty {
            lines.append("CONVERSATION:")
            for turn in conversation.suffix(20) {
                lines.append("U: \(turn.question)")
                lines.append("A: \(turn.answer)")
            }
        }
        if !existingNotes.isEmpty {
            lines.append("EXISTING_MEMORIES:")
            for note in existingNotes {
                lines.append("- [\(note.category.rawValue)] \(note.text)")
            }
        }
        return lines.joined(separator: "\n\n")
    }

    private func parseExtractedMemories(from rawText: String) -> [(CoachingNote.Category, String)] {
        var cleaned = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("```") {
            if let firstNewline = cleaned.firstIndex(of: "\n") {
                cleaned = String(cleaned[cleaned.index(after: firstNewline)...])
            }
            if cleaned.hasSuffix("```") {
                cleaned = String(cleaned.dropLast(3))
            }
            cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let data = cleaned.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = json["memories"] as? [[String: Any]] else {
            return []
        }

        var results: [(CoachingNote.Category, String)] = []
        for item in items {
            guard let rawCategory = (item["category"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                  let category = CoachingNote.Category(rawValue: rawCategory),
                  let text = (item["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else {
                continue
            }
            results.append((category, text))
        }
        return results
    }
}
