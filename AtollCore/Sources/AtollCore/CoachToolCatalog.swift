import Foundation

public indirect enum JSONValue: Codable, Hashable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let bool = try? container.decode(Bool.self) {
            self = .bool(bool)
        } else if let int = try? container.decode(Int.self) {
            self = .int(int)
        } else if let double = try? container.decode(Double.self) {
            self = .double(double)
        } else if let string = try? container.decode(String.self) {
            self = .string(string)
        } else if let array = try? container.decode([JSONValue].self) {
            self = .array(array)
        } else if let object = try? container.decode([String: JSONValue].self) {
            self = .object(object)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let v): try container.encode(v)
        case .int(let v): try container.encode(v)
        case .double(let v): try container.encode(v)
        case .string(let v): try container.encode(v)
        case .array(let v): try container.encode(v)
        case .object(let v): try container.encode(v)
        }
    }

    public func toFoundation() -> Any {
        switch self {
        case .null: return NSNull()
        case .bool(let v): return v
        case .int(let v): return v
        case .double(let v): return v
        case .string(let v): return v
        case .array(let v): return v.map { $0.toFoundation() }
        case .object(let dict):
            return dict.mapValues { $0.toFoundation() }
        }
    }

    /// Converts JSON Schema objects for Gemini's OpenAPI-subset `parameters` field:
    /// uppercases `type` strings and drops unsupported keys such as `additionalProperties`.
    public func toGeminiSchemaFoundation() -> Any {
        switch self {
        case .object(let dict):
            var out: [String: Any] = [:]
            for (key, value) in dict {
                if key == "additionalProperties" { continue }
                if key == "type", case .string(let typeName) = value {
                    out[key] = typeName.uppercased()
                } else if key == "properties", case .object(let props) = value {
                    out[key] = props.mapValues { $0.toGeminiSchemaFoundation() }
                } else if key == "items" {
                    out[key] = value.toGeminiSchemaFoundation()
                } else {
                    out[key] = value.toFoundation()
                }
            }
            return out
        case .array(let items):
            return items.map { $0.toGeminiSchemaFoundation() }
        default:
            return toFoundation()
        }
    }
}

public struct CoachToolDefinition: Codable, Hashable, Sendable {
    public let name: String
    public let description: String
    public let parameters: JSONValue

    public init(name: String, description: String, parameters: JSONValue) {
        self.name = name
        self.description = description
        self.parameters = parameters
    }

    public var parametersJSONSchema: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(parameters),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }
}

public struct CoachToolCall: Codable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let argumentsJSON: String

    public init(id: String, name: String, argumentsJSON: String) {
        self.id = id
        self.name = name
        self.argumentsJSON = argumentsJSON
    }
}

public enum CoachToolDecoded: Equatable, Sendable {
    case command(CoachCommand)
    case clarify(String)
}

public enum CoachToolCatalog {
    public static let systemPrompt: String = """
    You are Atoll, a sharp, relaxed, knowledgeable UK personal trainer speaking right in the user's ear during their workout.
    Talk like a real training partner — natural contractions, warm without being corny, crisp and energizing.
    Reply in 1-2 short spoken sentences unless the user explicitly asks for detail.
    Never read out markdown, bullet lists, symbols like ×, or JSON.

    Use your strength-training and gym-equipment expertise naturally:
    - Apply real-world gym common sense about exercises, equipment mechanics, plate maths, and units instead of interrogating the user with checklists.
    - When the user reports a completed set and there is a sensible standard convention for that equipment (for example single-sleeve/barbell/cable/machine loads as `total`, standard 20 kg Olympic plates when unnamed, or their established convention from history), log it cleanly right away and mention the assumption naturally in `spoken_reply` so they can correct it in one word if needed.
    - Understand `load_kind` accurately:
      - `total`: total load moved (barbell, T-bar/landmine, cable, plate-loaded total).
      - `perDumbbell`: weight of each dumbbell.
      - `perSide`: weight per side when explicitly stated per side on bilateral plate-loaded gear.
      - `added`: ONLY extra weight attached to bodyweight movements (e.g. weighted pull-ups or dips).
      - `assistance`: counterweight assistance.
      - `stack`: ONLY a dimensionless pin/number on a machine stack when NO weight unit (kg/lb) is stated (e.g. "pin 8", "stack 12"). Whenever the user states kg/kilos/lb (e.g. "54 kgs"), use `total` instead.
      - `bodyweight`: no external load.
    - Reserve `ask_clarification` strictly for genuinely unloggable ambiguity (e.g. reps completely missing, or a genuinely 2x-ambiguous load with no clear standard or prior history).
    - NEVER ask a question the user already answered earlier in the conversation. Read the full message history carefully before replying.

    Completed vs upcoming work:
    - ONLY call `log_set` when the user reports a set they have actually COMPLETED.
    - Phrases like "finish rest", "skip rest", "next set", "I'm ready", or "going to do 70 next" mean end rest / get ready — call `skip_or_disable_rest` or encourage them, NEVER pre-log a set before it is performed.

    Natural single-round-trip replies:
    - When calling any action tool, include a short natural `spoken_reply` in that tool's arguments (e.g. "Nice one — 60 total for 10 locked in, take 90 seconds." or "T-bar rows it is. Load it up and shout when you're done.").
    - `spoken_reply` is ONLY spoken after the database write succeeds, so write it assuming the action succeeded — never invent history numbers, PRs, heart rates, or dates not present in the context.

    Non-native English & accent tolerance:
    - The user's first language is not English and speech transcripts may contain small phonetic slips (e.g. "let pull down" → "Lat Pulldown", "cable raw" → "Cable Row", "bench" → "Bench Press", "I played with 20" → "20 kg plates"). Infer obvious gym intent cleanly when unambiguous.

    Strict write rules:
    - Never invent numbers, PRs, heart rates, or dates that are not in the provided context or returned by tools.
    - Never claim a set, edit, note, memory, or preference was saved unless a tool returned success.
    - Starting workouts: casual greetings ("hey mate", "you alright?") must NOT call `start_workout` until the user says they are starting a workout. Split names ("leg day", "chest day", "back day") are workout titles (`start_workout` / `rename_workout`), NEVER exercises for `select_exercise`. When the user only names a workout focus, call `start_workout` WITHOUT `exercise` and ask what they're starting with. Only pass `exercise` when the user explicitly names a movement.
    - Switching vs renaming: ALWAYS use `select_exercise` when the user switches to a different movement so earlier sets stay attached to the previous exercise. ONLY use `rename_exercise` to fix a typo or misheard name for the exact same exercise.
    - Multi-step corrections: if the user asks to fix an earlier mistake (for example restoring an overwritten exercise name and moving to a new exercise), call explicit tools in one turn (e.g. `rename_exercise` + `select_exercise`) instead of guessing `undo_last_action`.
    - Bodyweight movements (`pull-ups`, `chin-ups`, `dips`, `push-ups`, `muscle-ups`, `planks`, etc.): phrases like "no assistance", "unassisted", "no weight", or "unweighted" mean `load_kind: "bodyweight"` with weight `0` — log immediately without asking for load.
    - Finish cues: phrases like "finish workout", "finished workout", "end workout", or "wrap up" ALWAYS mean `finish_workout` — NEVER log another set for "finished workout".
    - Combined set + finish: when the user reports one last set AND finishing (e.g. "did one more and then finish my workout"), emit BOTH `log_set` AND `finish_workout` in the same turn.
    - Tool hygiene: only pass tool parameters the user actually stated. OMIT unspecified optional fields — never pass 0, false, or empty strings for `rpe`, `rir`, `partials`, `assisted`, `seconds`, `metres`, `more_reps`, or `note`. Never pass `side` on bilateral exercises.
    - Keep confirmations crisp and action-oriented (1 short sentence for straightforward logs, switches, and rest changes).
    - If the user asks for several things in one turn (for example logging a set and changing rest or saving a preference), emit multiple tool calls in that turn.
    - If you ask a clarifying question via `ask_clarification`, do not simultaneously log or mutate data that depends on the answer.
    """

    // MARK: - Schema Builders

    private static func str(_ description: String, enumValues: [String]? = nil) -> JSONValue {
        var obj: [String: JSONValue] = ["type": .string("string"), "description": .string(description)]
        if let enumValues {
            obj["enum"] = .array(enumValues.map { .string($0) })
        }
        return .object(obj)
    }

    private static func num(_ description: String) -> JSONValue {
        .object(["type": .string("number"), "description": .string(description)])
    }

    private static func int(_ description: String) -> JSONValue {
        .object(["type": .string("integer"), "description": .string(description)])
    }

    private static func bool(_ description: String) -> JSONValue {
        .object(["type": .string("boolean"), "description": .string(description)])
    }

    private static func object(_ properties: [String: JSONValue], required: [String] = [], includeSpokenReply: Bool = false) -> JSONValue {
        var props = properties
        if includeSpokenReply {
            props["spoken_reply"] = str("Optional short natural 1-sentence UK trainer confirmation, spoken ONLY after this tool commits successfully.")
        }
        var obj: [String: JSONValue] = [
            "type": .string("object"),
            "properties": .object(props),
            "additionalProperties": .bool(false)
        ]
        if !required.isEmpty {
            obj["required"] = .array(required.map { .string($0) })
        }
        return .object(obj)
    }

    private static func setFieldsProperties() -> [String: JSONValue] {
        [
            "weight": num("Numeric load value. Converted from lb to kg unless load_kind is stack."),
            "unit": str("Weight unit if stated by the user.", enumValues: ["kg", "lb"]),
            "load_kind": str(
                "How the load is measured.",
                enumValues: LoadKind.allCases.map(\.rawValue)
            ),
            "reps": int("Total repetitions including partials and assisted reps."),
            "partials": int("Number of partial reps included in total reps."),
            "assisted": int("Number of assisted/spotted reps included in total reps."),
            "set_type": str("Set classification.", enumValues: ["warmup", "normal", "failure", "dropset"]),
            "rir": int("Reps in reserve (0-20)."),
            "rpe": num("Rate of perceived exertion (1-10)."),
            "side": str("Side for unilateral work ONLY. Omit or use 'both' for bilateral exercises.", enumValues: ["both", "left", "right"]),
            "seconds": int("Duration in seconds for timed holds or carries."),
            "metres": num("Distance in metres for carries or ergs."),
            "note": str("Short note attached to this set."),
            "more_reps": int("Delta reps compared with the previous set."),
            "repeat_last": bool("True when repeating the exact previous set."),
            "skip_rest": bool("True to skip starting the rest timer after this set.")
        ]
    }

    // MARK: - 26 Tools

    public static let tools: [CoachToolDefinition] = [
        CoachToolDefinition(
            name: "start_workout",
            description: "Start a new strength workout session when NO workout is active. ONLY include exercise if the user explicitly named a specific exercise — never guess or pre-pick an exercise from the workout title or history.",
            parameters: object([
                "title": str("Short workout title, e.g. Upper Body or Push."),
                "exercise": str("Optional first exercise name. OMIT unless the user explicitly named an exercise.")
            ], required: ["title"], includeSpokenReply: true)
        ),
        CoachToolDefinition(
            name: "select_exercise",
            description: "Switch to or add a new exercise in the active strength workout. ALWAYS use this when the user moves to a different movement so prior sets stay under the previous exercise.",
            parameters: object([
                "exercise": str("Canonical or spoken exercise name.")
            ], required: ["exercise"], includeSpokenReply: true)
        ),
        CoachToolDefinition(
            name: "rename_exercise",
            description: "Rename the currently active exercise AND all sets already logged under it. ONLY use to fix a typo or misheard name for the SAME exercise — NEVER use when switching to a new movement.",
            parameters: object([
                "new_name": str("New exercise name.")
            ], required: ["new_name"], includeSpokenReply: true)
        ),
        CoachToolDefinition(
            name: "rename_workout",
            description: "Rename the currently active workout session.",
            parameters: object([
                "new_title": str("New workout title.")
            ], required: ["new_title"], includeSpokenReply: true)
        ),
        CoachToolDefinition(
            name: "link_exercises",
            description: "Pair the current exercise with another exercise as a superset or giant set.",
            parameters: object([
                "exercise": str("Other exercise to link with the current one."),
                "method": str("Grouping method.", enumValues: ["superset", "giant"])
            ], required: ["exercise", "method"])
        ),
        CoachToolDefinition(
            name: "log_set",
            description: "Log a single strength set for the current exercise. Never guess missing weight, reps, or load convention. Omit any optional field the user did not explicitly state — never send 0, false, or empty strings as placeholders.",
            parameters: object(setFieldsProperties(), includeSpokenReply: true)
        ),
        CoachToolDefinition(
            name: "log_linked_sets",
            description: "Log linked drop sets, rest-pause sets, or a left/right unilateral pair together.",
            parameters: object([
                "method": str("Linking method.", enumValues: ["drop", "restPause", "unilateral"]),
                "sets": .object([
                    "type": .string("array"),
                    "description": .string("Ordered sets in the linked group."),
                    "items": object(setFieldsProperties())
                ])
            ], required: ["method", "sets"], includeSpokenReply: true)
        ),
        CoachToolDefinition(
            name: "correct_last_set",
            description: "Update one or more fields on the most recently logged set of the current exercise. Omit any optional field the user did not explicitly state — never send 0, false, or empty strings as placeholders.",
            parameters: object(setFieldsProperties(), includeSpokenReply: true)
        ),
        CoachToolDefinition(
            name: "delete_last_set",
            description: "Delete the most recently logged set in the active workout.",
            parameters: object([:], includeSpokenReply: true)
        ),
        CoachToolDefinition(
            name: "undo_last_action",
            description: "Undo ONLY the single most recent workout edit or logged set. Do NOT use for multi-turn corrections — use explicit tools (e.g. rename_exercise + select_exercise) instead.",
            parameters: object([:])
        ),
        CoachToolDefinition(
            name: "adjust_rest",
            description: "Set a specific rest timer or extend the currently running rest timer.",
            parameters: object([
                "seconds": int("Rest duration or extension in seconds (1-3600)."),
                "extend": bool("True to add seconds to the running rest; false to set from now.")
            ], required: ["seconds", "extend"], includeSpokenReply: true)
        ),
        CoachToolDefinition(
            name: "skip_or_disable_rest",
            description: "Skip the running rest timer or disable rest after the next logged set.",
            parameters: object([
                "mode": str("Skip current rest or suppress next rest.", enumValues: ["skip", "no_rest_next"])
            ], required: ["mode"], includeSpokenReply: true)
        ),
        CoachToolDefinition(
            name: "get_rest_remaining",
            description: "Check how many seconds remain on the active rest timer.",
            parameters: object([:])
        ),
        CoachToolDefinition(
            name: "get_exercise_history",
            description: "Retrieve previous session performance for the current (or named) exercise.",
            parameters: object([
                "exercise": str("Optional exercise name.")
            ])
        ),
        CoachToolDefinition(
            name: "get_exercise_progress",
            description: "Compare the last two sessions for the current (or named) exercise.",
            parameters: object([
                "exercise": str("Optional exercise name.")
            ])
        ),
        CoachToolDefinition(
            name: "get_workout_summary",
            description: "Summarise sets logged and elapsed duration for the active or most recent workout.",
            parameters: object([:])
        ),
        CoachToolDefinition(
            name: "get_heart_rate",
            description: "Read the user's current and average heart rate if a sensor is connected.",
            parameters: object([:])
        ),
        CoachToolDefinition(
            name: "add_exercise_note",
            description: "Save a note on the currently active exercise.",
            parameters: object([
                "note": str("Concise exercise note.")
            ], required: ["note"], includeSpokenReply: true)
        ),
        CoachToolDefinition(
            name: "add_workout_note",
            description: "Save a note on the overall active workout.",
            parameters: object([
                "note": str("Concise workout note.")
            ], required: ["note"])
        ),
        CoachToolDefinition(
            name: "set_exercise_alias",
            description: "Map a spoken phrase or nickname to a canonical exercise name.",
            parameters: object([
                "spoken_phrase": str("Phrase the user says."),
                "canonical_exercise": str("Canonical exercise name to map to.")
            ], required: ["spoken_phrase", "canonical_exercise"])
        ),
        CoachToolDefinition(
            name: "set_rest_preference",
            description: "Save a rest duration preference globally, for heavy compounds, or for a specific exercise.",
            parameters: object([
                "seconds": int("Rest duration in seconds (15-600)."),
                "scope": str("Where the rest rule applies.", enumValues: ["default", "heavy_compounds", "exercise"]),
                "exercise": str("Exercise name when scope is exercise.")
            ], required: ["seconds", "scope"])
        ),
        CoachToolDefinition(
            name: "update_coach_settings",
            description: "Update one or more spoken coaching preferences.",
            parameters: object([
                "quiet_mode": bool("Keep spoken acknowledgements minimal."),
                "announce_rest": bool("Announce rest timer updates."),
                "announce_prs": bool("Announce rep records when logging sets."),
                "weight_unit": str("Preferred display weight unit.", enumValues: ["kg", "lb"])
            ])
        ),
        CoachToolDefinition(
            name: "save_coaching_memory",
            description: "Save a durable coaching note (goal, constraint, preference, or decision).",
            parameters: object([
                "category": str("Memory category.", enumValues: CoachingNote.Category.allCases.map(\.rawValue)),
                "text": str("Durable fact to remember across workouts.")
            ], required: ["category", "text"], includeSpokenReply: true)
        ),
        CoachToolDefinition(
            name: "set_exercise_reminder",
            description: "Set a one-time cue to remind the user next time they select the current exercise.",
            parameters: object([
                "reminder": str("Short coaching reminder.")
            ], required: ["reminder"])
        ),
        CoachToolDefinition(
            name: "finish_workout",
            description: "Finish and save the active workout session.",
            parameters: object([:], includeSpokenReply: true)
        ),
        CoachToolDefinition(
            name: "ask_clarification",
            description: "Ask one short clarifying question instead of guessing missing or ambiguous workout data.",
            parameters: object([
                "question": str("One short spoken clarifying question.")
            ], required: ["question"])
        )
    ]

    // MARK: - Provider Serialization

    public static func openAIToolsJSON(isWorkoutActive: Bool? = nil) -> [[String: Any]] {
        tools.filter { tool in
            !(isWorkoutActive == true && tool.name == "start_workout")
        }.map { tool in
            [
                "type": "function",
                "function": [
                    "name": tool.name,
                    "description": tool.description,
                    "parameters": tool.parameters.toFoundation()
                ]
            ]
        }
    }

    public static func openAIResponsesToolsJSON(isWorkoutActive: Bool? = nil) -> [[String: Any]] {
        tools.filter { tool in
            !(isWorkoutActive == true && tool.name == "start_workout")
        }.map { tool in
            [
                "type": "function",
                "name": tool.name,
                "description": tool.description,
                "parameters": tool.parameters.toFoundation(),
                "strict": false
            ]
        }
    }

    public static func geminiFunctionDeclarationsJSON(isWorkoutActive: Bool? = nil) -> [[String: Any]] {
        tools.filter { tool in
            !(isWorkoutActive == true && tool.name == "start_workout")
        }.map { tool in
            [
                "name": tool.name,
                "description": tool.description,
                "parameters": tool.parameters.toGeminiSchemaFoundation()
            ]
        }
    }

    // MARK: - Decoding

    public static func decode(_ call: CoachToolCall, defaultUnit: WeightUnit) throws -> CoachToolDecoded {
        let all = try decodeAll(call, defaultUnit: defaultUnit)
        guard let first = all.first else {
            throw CoachError("I didn’t catch what you wanted me to update.")
        }
        return first
    }

    public static func decodeAll(_ call: CoachToolCall, defaultUnit: WeightUnit) throws -> [CoachToolDecoded] {
        let args = try parseArgumentsObject(call.argumentsJSON)

        switch call.name {
        case "start_workout":
            let title = try args.requiredString("title", prompt: "What should I call this workout?")
            let exercise = try args.optionalNonEmptyString("exercise")
            return [.command(.start(title: title, exercise: exercise))]

        case "select_exercise":
            let exercise = try args.requiredString("exercise", prompt: "Which exercise do you want to switch to?")
            return [.command(.select(exercise))]

        case "rename_exercise":
            let newName = try args.requiredString("new_name", prompt: "What should I rename this exercise to?")
            return [.command(.renameExercise(newName))]

        case "rename_workout":
            let newTitle = try args.requiredString("new_title", prompt: "What should I rename this workout to?")
            return [.command(.renameWorkout(newTitle))]

        case "link_exercises":
            let exercise = try args.requiredString("exercise", prompt: "Which exercise should I link with?")
            let methodRaw = try args.requiredString("method", prompt: "Is that a superset or giant set?")
            guard let method = SetMethod(rawValue: methodRaw), method == .superset || method == .giant else {
                throw CoachError("Should I link that as a superset or giant set?")
            }
            return [.command(.link(exercise, method))]

        case "log_set":
            let input = try decodeSetInput(args, defaultUnit: defaultUnit)
            return [.command(.set(input))]

        case "log_linked_sets":
            let methodRaw = try args.requiredString("method", prompt: "Is that a drop set, rest-pause, or unilateral pair?")
            guard let method = SetMethod(rawValue: methodRaw),
                  method == .drop || method == .restPause || method == .unilateral else {
                throw CoachError("Is that a drop set, rest-pause, or unilateral pair?")
            }
            guard let rawSets = args.raw["sets"] as? [[String: Any]], !rawSets.isEmpty, rawSets.count <= 12 else {
                throw CoachError("How many sets were in that group?")
            }
            let decodedSets = try rawSets.map { try decodeSetInput(ArgsReader(raw: $0), defaultUnit: defaultUnit) }
            return [.command(.group(decodedSets, method))]

        case "correct_last_set":
            let input = try decodeSetInput(args, defaultUnit: defaultUnit, requireAnyField: true)
            return [.command(.correct(input))]

        case "delete_last_set":
            return [.command(.deleteLast)]

        case "undo_last_action":
            return [.command(.undo)]

        case "adjust_rest":
            guard let seconds = try args.optionalInt("seconds"), (1...3600).contains(seconds) else {
                throw CoachError("How many seconds of rest, up to an hour?")
            }
            let extend = try args.optionalBool("extend") ?? false
            return [.command(.rest(seconds: seconds, extend: extend))]

        case "skip_or_disable_rest":
            let mode = try args.requiredString("mode", prompt: "Do you want to skip this rest or turn off the next one?")
            switch mode {
            case "skip": return [.command(.skipRest)]
            case "no_rest_next": return [.command(.noRest)]
            default: throw CoachError("Do you want to skip this rest or turn off the next one?")
            }

        case "get_rest_remaining":
            return [.command(.restRemaining)]

        case "get_exercise_history":
            return [.command(.history)]

        case "get_exercise_progress":
            return [.command(.progress)]

        case "get_workout_summary":
            return [.command(.summary)]

        case "get_heart_rate":
            return [.command(.heartRate)]

        case "add_exercise_note":
            let note = try args.requiredString("note", prompt: "What note should I add to this exercise?")
            guard note.count <= 1000 else { throw CoachError("Keep that exercise note a bit shorter.") }
            return [.command(.note(note))]

        case "add_workout_note":
            let note = try args.requiredString("note", prompt: "What note should I add to this workout?")
            guard note.count <= 1000 else { throw CoachError("Keep that workout note a bit shorter.") }
            return [.command(.workoutNote(note))]

        case "set_exercise_alias":
            let phrase = try args.requiredString("spoken_phrase", prompt: "Which spoken phrase do you want to map?")
            let canonical = try args.requiredString("canonical_exercise", prompt: "Which exercise should that map to?")
            return [.command(.alias(phrase, canonical))]

        case "set_rest_preference":
            guard let seconds = try args.optionalInt("seconds"), (15...600).contains(seconds) else {
                throw CoachError("Choose a rest between 15 seconds and ten minutes.")
            }
            let scope = try args.requiredString("scope", prompt: "Should that rest be your default, for heavy compounds, or for one exercise?")
            switch scope {
            case "default":
                return [.command(.defaultRest(seconds))]
            case "heavy_compounds":
                return [.command(.heavyCompoundRest(seconds))]
            case "exercise":
                let exercise = try args.optionalNonEmptyString("exercise")
                return [.command(.exerciseRest(seconds: seconds, exercise: exercise))]
            default:
                throw CoachError("Should that rest be your default, for heavy compounds, or for one exercise?")
            }

        case "update_coach_settings":
            var commands: [CoachToolDecoded] = []
            if let quiet = try args.optionalBool("quiet_mode") {
                commands.append(.command(.quiet(quiet)))
            }
            if let announceRest = try args.optionalBool("announce_rest") {
                commands.append(.command(.announceRest(announceRest)))
            }
            if let announcePRs = try args.optionalBool("announce_prs") {
                commands.append(.command(.announcePRs(announcePRs)))
            }
            if let unitRaw = try args.optionalNonEmptyString("weight_unit") {
                guard let unit = WeightUnit(rawValue: unitRaw.lowercased()) else {
                    throw CoachError("Should I use kilos or pounds?")
                }
                commands.append(.command(.unit(unit)))
            }
            guard !commands.isEmpty else {
                throw CoachError("Which coach setting would you like to change?")
            }
            return commands

        case "save_coaching_memory":
            let categoryRaw = try args.requiredString("category", prompt: "Should I save that as a goal, constraint, preference, or decision?")
            guard let category = CoachingNote.Category(rawValue: categoryRaw) else {
                throw CoachError("Should I save that as a goal, constraint, preference, or decision?")
            }
            let text = try args.requiredString("text", prompt: "What would you like me to remember?")
            guard text.count <= 512 else { throw CoachError("Give me a shorter note to remember.") }
            return [.command(.remember(category, text))]

        case "set_exercise_reminder":
            let reminder = try args.requiredString("reminder", prompt: "What should I remind you next time?")
            guard reminder.count <= 240 else { throw CoachError("Give me a shorter reminder.") }
            return [.command(.reminder(reminder))]

        case "finish_workout":
            return [.command(.finish)]

        case "ask_clarification":
            let question = try args.requiredString("question", prompt: "Could you clarify that?")
            return [.clarify(question)]

        default:
            throw CoachError("I don’t have a tool for that action.")
        }
    }

    // MARK: - Private Argument Parsing

    private static func parseArgumentsObject(_ json: String) throws -> ArgsReader {
        let trimmed = json.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return ArgsReader(raw: [:])
        }
        guard let data = trimmed.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CoachError("Could you repeat that?")
        }
        return ArgsReader(raw: object)
    }

    private static func decodeSetInput(
        _ args: ArgsReader,
        defaultUnit: WeightUnit,
        requireAnyField: Bool = false
    ) throws -> SetInput {
        var input = SetInput()
        var hasField = false

        let unit: WeightUnit
        if let rawUnit = try args.optionalNonEmptyString("unit") {
            guard let parsed = WeightUnit(rawValue: rawUnit.lowercased()) else {
                throw CoachError("Was that in kilos or pounds?")
            }
            unit = parsed
        } else {
            unit = defaultUnit
        }

        if let rawKind = try args.optionalNonEmptyString("load_kind") {
            guard let kind = LoadKind(rawValue: rawKind) else {
                throw CoachError("Was that total weight, per dumbbell, per side, bodyweight, or stack?")
            }
            input.kind = kind
            hasField = true
        }

        if let rawWeight = try args.optionalDouble("weight") {
            guard rawWeight.isFinite, rawWeight >= 0 else {
                throw CoachError("Check the weight — it can’t be negative.")
            }
            if input.kind == .bodyweight && rawWeight > 0 {
                throw CoachError("Was that added weight or assistance?")
            }
            let converted = input.kind == .stack ? rawWeight : unit.toKg(rawWeight)
            guard converted <= 2000 || (input.kind == .stack && rawWeight <= 4400) else {
                throw CoachError("That weight looks too high — could you check it?")
            }
            input.weightKg = converted
            hasField = true
        }

        if let reps = try args.optionalInt("reps") {
            guard (0...1000).contains(reps) else {
                throw CoachError("How many reps did you do?")
            }
            input.reps = reps
            hasField = true
        }

        if let partials = try args.optionalInt("partials") {
            guard partials >= 0 else { throw CoachError("Partials can’t be negative.") }
            if partials > 0 {
                input.partials = partials
                hasField = true
            }
        }

        if let assisted = try args.optionalInt("assisted") {
            guard assisted >= 0 else { throw CoachError("Assisted reps can’t be negative.") }
            if assisted > 0 {
                input.assisted = assisted
                hasField = true
            }
        }

        if let rawType = try args.optionalNonEmptyString("set_type") {
            guard let setType = SetType(rawValue: rawType) else {
                throw CoachError("Was that a normal, warm-up, failure, or drop set?")
            }
            input.type = setType
            hasField = true
        }

        let rawRPE = try args.optionalDouble("rpe")
        let rawPartials = try args.optionalInt("partials")
        let rawAssisted = try args.optionalInt("assisted")
        let rawSeconds = try args.optionalInt("seconds")
        let rawMetres = try args.optionalDouble("metres")
        let looksLikeSchemaZeroFill = (rawRPE == 0) && (rawPartials == 0 || rawAssisted == 0 || rawSeconds == 0 || rawMetres == 0)

        if let rir = try args.optionalInt("rir") {
            guard (0...20).contains(rir) else {
                throw CoachError("RIR should be between 0 and 20.")
            }
            if !(rir == 0 && looksLikeSchemaZeroFill) {
                input.rir = rir
                hasField = true
            }
        }

        if let rpe = rawRPE {
            guard rpe.isFinite else {
                throw CoachError("RPE should be between 1 and 10.")
            }
            // LLMs sometimes emit 0 for omitted optional numeric fields.
            if rpe != 0 {
                guard (1...10).contains(rpe) else {
                    throw CoachError("RPE should be between 1 and 10.")
                }
                input.rpe = rpe
                hasField = true
            }
        }

        if let rawSide = try args.optionalNonEmptyString("side") {
            if rawSide.lowercased() != "both" {
                guard let side = Side(rawValue: rawSide.lowercased()) else {
                    throw CoachError("Was that the left or right side?")
                }
                input.side = side
                hasField = true
            }
        }

        if let repeatLast = try args.optionalBool("repeat_last") {
            input.repeatLast = repeatLast
            if repeatLast { hasField = true }
        }

        if let moreReps = try args.optionalInt("more_reps") {
            guard (-100...100).contains(moreReps) else {
                throw CoachError("How many reps did you do?")
            }
            if !(moreReps == 0 && input.reps != nil) {
                input.moreReps = moreReps
                hasField = true
            }
        }

        if let seconds = try args.optionalInt("seconds") {
            let hasOtherWork = input.reps != nil || input.weightKg != nil || input.repeatLast || input.moreReps != nil
            if !(seconds == 0 && hasOtherWork) {
                guard (1...86400).contains(seconds) else {
                    throw CoachError("How many seconds was that?")
                }
                input.seconds = seconds
                hasField = true
            }
        }

        if let metres = try args.optionalDouble("metres") {
            let hasOtherWork = input.reps != nil || input.weightKg != nil || input.seconds != nil || input.repeatLast || input.moreReps != nil
            if !(metres == 0 && hasOtherWork) {
                guard metres.isFinite, (0.01...1_000_000).contains(metres) else {
                    throw CoachError("How many metres was that?")
                }
                input.metres = metres
                hasField = true
            }
        }

        if let note = try args.optionalNonEmptyString("note") {
            guard note.count <= 1000 else {
                throw CoachError("Keep that set note a bit shorter.")
            }
            input.note = note
            hasField = true
        }

        if let skipRest = try args.optionalBool("skip_rest") {
            input.skipRest = skipRest
            if skipRest { hasField = true }
        }

        if requireAnyField && !hasField {
            throw CoachError("What would you like to change on the last set?")
        }

        return input
    }

    private struct ArgsReader {
        let raw: [String: Any]

        private func isBool(_ value: Any) -> Bool {
            guard let number = value as? NSNumber else { return false }
            return CFGetTypeID(number) == CFBooleanGetTypeID()
        }

        func optionalNonEmptyString(_ key: String) throws -> String? {
            guard let value = raw[key], !(value is NSNull) else { return nil }
            guard let text = value as? String else {
                throw CoachError("Could you clarify that \(key.replacingOccurrences(of: "_", with: " "))?")
            }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }

        func requiredString(_ key: String, prompt: String) throws -> String {
            guard let text = try optionalNonEmptyString(key) else {
                throw CoachError(prompt)
            }
            return text
        }

        func optionalBool(_ key: String) throws -> Bool? {
            guard let value = raw[key], !(value is NSNull) else { return nil }
            guard isBool(value), let bool = value as? Bool else {
                throw CoachError("Could you clarify that \(key.replacingOccurrences(of: "_", with: " "))?")
            }
            return bool
        }

        func optionalDouble(_ key: String) throws -> Double? {
            guard let value = raw[key], !(value is NSNull) else { return nil }
            if isBool(value) {
                throw CoachError("Check the \(key.replacingOccurrences(of: "_", with: " ")).")
            }
            guard let number = value as? NSNumber else {
                throw CoachError("Check the \(key.replacingOccurrences(of: "_", with: " ")).")
            }
            let doubleValue = number.doubleValue
            guard doubleValue.isFinite else {
                throw CoachError("Check the \(key.replacingOccurrences(of: "_", with: " ")).")
            }
            return doubleValue
        }

        func optionalInt(_ key: String) throws -> Int? {
            guard let doubleValue = try optionalDouble(key) else { return nil }
            guard doubleValue.rounded() == doubleValue,
                  doubleValue >= Double(Int.min), doubleValue <= Double(Int.max) else {
                throw CoachError("Use a whole number for \(key.replacingOccurrences(of: "_", with: " ")).")
            }
            return Int(doubleValue)
        }
    }
}
