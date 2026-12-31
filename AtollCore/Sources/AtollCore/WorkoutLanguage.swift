import Foundation

/// Parses one *complete, directed* turn. No partial or substring matching for commands.
/// Missing context (previous load, active exercise, etc.) is resolved by the workout engine.
public enum WorkoutLanguage {
    public static func parse(_ text: String, active: Bool, unit: WeightUnit = .kg,
                             currentExercise: String? = nil, currentKind: LoadKind? = nil,
                             awaitingExercise: Bool = false) -> CoachCommand? {
        guard text.utf8.count <= 512, let turn = normalized(text), !turn.isEmpty else { return nil }

        // Stack markings are dimensionless even in a pounds-based session.
        if currentKind == .stack, turn.range(of: #"\d (?:kgs?|kilos?|kilograms?|lbs?|pounds?)\b"#, options: .regularExpression) != nil,
           turn.range(of: #"\b(?:total|each|per|added|assistance|plus)\b"#, options: .regularExpression) == nil {
            return .clarify("Was that a stack marking or a total weight?")
        }
        let unit: WeightUnit = currentKind == .stack && !turn.contains("total") && !turn.contains("per ") ? .kg : unit
        switch turn {
        case "stop", "wait", "stop talking", "actually no", "that's not what i meant": return .stopSpeaking
        case "stop listening", "pause listening", "pause voice", "mute the mic": return .pauseVoice
        case "finish workout", "finish the workout", "finish my workout", "end workout",
             "end the workout", "finished workout", "finished the workout", "finished my workout",
             "done with workout", "done with the workout", "finish the whole thing",
             "that's it for today", "we're done", "we are done": return .finish
        case "undo", "undo that", "undo last action": return .undo
        case "delete last set", "delete the last set", "remove last set", "remove the last set",
             "undo last set", "undo the last set": return .deleteLast
        case "skip rest", "skip the rest", "cancel rest", "cancel the timer",
             "i'm ready", "i'm ready now", "i am ready now": return .skipRest
        case "no rest", "no timer", "don't start a timer", "don't start a timer for this one",
             "skip the timer for this one": return .noRest
        case "time left", "how long left", "how much rest is left", "how long have i got left",
             "how much time is left", "how much time do i have left", "how much longer": return .restRemaining
        case "what did i do last time", "what did i lift last time", "how much did i do last time",
             "how much did i lift last time", "last time", "show history", "history": return .history
        case "have i progressed", "have i progressed on this exercise", "show progress",
             "how am i progressing", "progress": return .progress
        case "summarize my workout", "summarise my workout", "workout summary", "summary",
             "how many sets have i done", "what have i done so far": return .summary
        case "heart rate", "what's my heart rate", "what is my heart rate", "my heart rate": return .heartRate
        case "same again", "same as before", "same as last set", "repeat that set", "repeat last set": return .set(SetInput(repeatLast: true))
        case "that wasn't a working set", "that was a warm up", "that was a warmup",
             "that was a warm up set", "that was a warmup set",
             "warm up", "warmup", "warm up set": return .correct(SetInput(type: .warmup))
        case "that was a working set", "working set": return .correct(SetInput(type: .normal))
        case "went to failure", "i went to failure", "to failure", "that was to failure":
            return .correct(SetInput(type: .failure))
        case "what do you remember", "what do you remember about me", "show my preferences",
             "show my memory", "what are my goals": return .memory
        case "that was total", "that was total weight", "i meant total": return .correct(SetInput(kind: .total))
        case "that was per side", "i meant per side", "that was each side": return .correct(SetInput(kind: .perSide))
        case "that was per dumbbell", "i meant per dumbbell", "that was per hand": return .correct(SetInput(kind: .perDumbbell))
        case "that was bodyweight": return .correct(SetInput(weightKg: 0, kind: .bodyweight))
        case "what were my notes", "any notes from last time", "what did i note last time",
             "what were my notes last time", "show previous notes": return .previousNotes
        case "quiet mode", "quiet mode on", "turn on quiet mode", "go quiet": return .quiet(true)
        case "quiet mode off", "turn off quiet mode", "normal mode": return .quiet(false)
        case "use kg", "use kilos", "use kilograms", "switch to kilos", "switch to kilograms",
             "switch to kg", "i prefer kilos", "i prefer kilograms": return .unit(.kg)
        case "use lb", "use lbs", "use pounds", "switch to pounds", "switch to lbs",
             "switch to lb", "i prefer pounds": return .unit(.lb)
        case "don't remind me about prs every time", "don't remind me about prs",
             "stop announcing prs", "turn off pr reminders", "don't announce personal records":
            return .announcePRs(false)
        case "announce prs", "remind me about prs", "announce personal records", "turn on pr reminders":
            return .announcePRs(true)
        case "don't announce rests", "turn off rest reminders", "stop rest reminders": return .announceRest(false)
        case "announce rests", "turn on rest reminders", "tell me when rest is over": return .announceRest(true)
        default: break
        }

        if let number = Int(turn), number > 30 { return .clarify("Was that weight or reps?") }
        if let result = timer(turn) { return result }
        if duration(turn) != nil { return .clarify("Was that a hold or a rest?") }
        if let result = preference(turn, text: text) { return result }
        if let parts = turn.fields(#"(?:rename|call) (?:my|the|this) workout(?: to)? (.+)"#), validName(parts[0]) {
            return .renameWorkout(parts[0].capitalized)
        }
        if let parts = text.fields(#"(?i)\s*(?:add (?:a )?)?workout note[ :]+(.+)"#) {
            return .workoutNote(parts[0])
        }
        if let result = exercise(turn, active: active, currentExercise: currentExercise) { return result }
        if turn.hasPrefix("note ") || turn.hasPrefix("add a note ")
            || turn.hasPrefix("same weight but with ") || turn == "let's stay there but go slower" {
            return .note(text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if turn.range(of: #"\d(?: kgs?| kilos?| kilograms?| lbs?| pounds?)? each\b(?! side\b| dumbbell\b| hand\b)"#,
                      options: .regularExpression) != nil,
           !TrainingHistory.key(currentExercise ?? "").contains("dumbbell") {
            return .clarify("Per dumbbell or per side?")
        }
        if let result = group(turn, unit: unit) { return result }
        if let parts = turn.fields(#"(?:actually |make that |change the )?(left|right) (?:arm |leg )?(?:to |was )?(.+)"#),
           var change = set(parts[1], unit: unit), change.reps != nil {
            change.side = Side(rawValue: parts[0])
            return turn.hasPrefix(parts[0]) ? .set(change) : .correct(change)
        }
        if let fields = turn.fields(#"(?:actually |that was |at )?(?:rpe|r p e) (\d{1,2}(?:\.\d+)?)"#), let rpe = Double(fields[0]) {
            return .correct(SetInput(rpe: rpe))
        }
        if let fields = turn.fields(#"(?:actually |that was )?(?:(?:rir|r i r) (\d\d?)|(\d\d?) (?:reps? in reserve|rir|r i r))"#),
           let rir = Int(fields[0] + fields[1]) {
            return .correct(SetInput(rir: rir))
        }
        if let fields = turn.fields(#"(?:the )?last (\d+) (?:were |was )?(partials?|assisted)(?: reps?)?"#),
           let count = Int(fields[0]) {
            return .correct(fields[1] == "assisted" ? SetInput(assisted: count) : SetInput(partials: count))
        }

        // A self-correction before the turn boundary replaces the unfinished set, never the prior log.
        if let pair = turn.fields(#"((?:i did |did )?\d[\d. ]*(?:kgs?|kilos?|kilograms?|lbs?|pounds?)?(?: for(?: \d+)?)?) (?:actually|no) (.+)"#),
           let replacement = set(pair[1], unit: unit), replacement.weightKg != nil, replacement.reps != nil {
            return .set(replacement)
        }
        if let parts = turn.fields(#"i meant (.+?) not (.+)"#),
           let change = set(parts[0], unit: unit), set(parts[1], unit: unit) != nil,
           change.moreReps == nil, !change.skipRest {
            if let number = Int(parts[0]), number > 30 { return .clarify("Was that weight or reps?") }
            return .correct(change)
        }
        if let fields = turn.fields(#"(?:actually (?:that was |it was )?|make that |that was |i meant |change the last set to )(.+)"#),
           let change = set(fields[0], unit: unit), change.moreReps == nil, !change.skipRest {
            if let number = Int(fields[0]), number > 30 { return .clarify("Was that weight or reps?") }
            return .correct(change)
        }
        if let input = set(turn, unit: unit) { return .set(input) }
        if turn.fields(#"(?:log |i did )?\d+(?:\.\d+)?(?: kgs?| kilos?| lbs?| pounds?)? (?:for|x|times)"#) != nil {
            return .clarify("How much weight and how many reps?")
        }
        if turn.hasPrefix("actually ") || turn.hasPrefix("make that ") {
            return .clarify("What should I change? Give me the weight or reps.")
        }
        if awaitingExercise && validName(turn) && turn.fields(#"(?:[\p{L} ]+ )?(?:pull ?downs?|pull ?ups?|chin ?ups?|push ?ups?|press(?:es)?|rows?|curls?|raises?|squats?|deadlifts?|lunges?|dips?|extensions?|flies|fly|planks?|bench|rdls?|ohp|jumps?|thrusters?|carries|shrugs?|crunches?|swings?)"#) != nil {
            return active ? .select(turn) : .start(title: "Strength", exercise: turn)
        }
        return nil
    }

    private static func preference(_ turn: String, text: String) -> CoachCommand? {
        let original = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let part = original.fields(#"(?i)remind me next time (?:to )?(.+)"#) {
            return .reminder(part[0].trimmingCharacters(in: CharacterSet(charactersIn: ".! ")))
        }
        // Only explicit first-person declarations become coaching memory. Preserve
        // the original words, including units, punctuation and any stated qualifiers.
        if turn.fields(#"(?:i'm (?:currently )?focusing on|i am (?:currently )?focusing on|my (?:current )?goal is|my priority is|remember my goal is) .+"#) != nil {
            return .remember(.goal, original)
        }
        if turn.fields(#"(?:my constraint is|my limitation is|remember (?:that )?i (?:can't|cannot|only have|have an? injury|need to avoid)|i only have) .+"#) != nil {
            return .remember(.constraint, original)
        }
        if turn.fields(#"(?:i prefer|my favourite exercise is|my favorite exercise is|remember (?:that )?i prefer) .+"#) != nil {
            return .remember(.preference, original)
        }
        if !original.hasSuffix("?"), !turn.hasPrefix("remember when "),
           turn.fields(#"(?:remember (?:that )?|we agreed |save (?:this )?decision )(.+)"#) != nil {
            return .remember(.decision, original)
        }
        return nil
    }

    private static func exercise(_ turn: String, active: Bool, currentExercise: String?) -> CoachCommand? {
        if let parts = turn.fields(#"when i say (.+?) i (?:normally |usually )?mean (.+)"#),
           validName(parts[0]), validName(parts[1]) {
            return .alias(parts[0], parts[1])
        }
        if let parts = turn.fields(#"i meant (.+?) not (.+)"#), validName(parts[0]), validName(parts[1]) {
            // Never relabel a different occurrence because a nearby conversation contained "I meant …".
            guard active, let currentExercise,
                  TrainingHistory.key(currentExercise) == TrainingHistory.key(parts[1]) else {
                return .clarify("Which exercise are you correcting?")
            }
            return .renameExercise(parts[0])
        }
        if let parts = turn.fields(#"(superset|giant set)(?: this)? with (.+)"#), validName(parts[1]) {
            return .link(parts[1], parts[0] == "superset" ? .superset : .giant)
        }

        let start = turn.fields(#"(.+?) (?:starting with|start with|beginning with) (.+)"#)
        let opening = start?[0] ?? turn
        if let title = workoutTitle(opening) {
            if let exercise = start?[1], !validName(exercise) { return .clarify("Which exercise first?") }
            return .start(title: title, exercise: start?[1])
        }
        if let parts = turn.fields(#"(?:actually )?(?:(?:let's |let us )?(?:starting with|start with|begin with|switch to|switching to|moving to|move to|back to|go back to|next(?: up)?|select)|(?:let's|let us) do)(?: the)? (.+?)(?: instead)?"#) {
            guard validName(parts[0]) else { return .clarify("Which exercise?") }
            return active ? .select(parts[0]) : .start(title: "Strength", exercise: parts[0])
        }
        return nil
    }

    private static func workoutTitle(_ text: String) -> String? {
        if text.fields(#"(?:let's )?(?:start|starting|begin) (?:a |the |my )?(?:strength )?(?:workout|session)"#) != nil {
            return "Strength"
        }
        // Require a training focus or an explicit workout phrase, so “let's do rows” selects an exercise.
        let body = #"(?:back|upper body|lower body|full body|legs?|arms?|abs|push|pull|shoulders?|chest|glutes|core|biceps|triceps|quads|hamstrings|strength)"#
        let focus = "(" + body + "(?: and " + body + ")*)"
        guard let parts = text.fields(#"(?:(?:let's (?:train|do)|i'm doing|i am doing|(?:start|starting)(?: an?)?) )?"# + focus + #"(?: day| session| workout)?(?: today)?"#),
              text != parts[0] else { return nil }
        return parts[0].prefix(1).uppercased() + parts[0].dropFirst() + " day"
    }

    private static func validName(_ name: String) -> Bool {
        guard (2...70).contains(name.count), name.contains(where: \.isLetter),
              name.fields(#"[\p{L}\d ]+"#) != nil else { return false }
        let blocked = ["cable machine", "machine", "next machine", "something else", "something", "another one",
                       "this", "that", "it", "the same", "up", "rest", "the rest", "a break"]
        let conversation = ["not", "instead", "reps", "kg", "for", "if", "you", "me", "we", "he", "she",
                            "tomorrow", "week", "time", "please", "or", "no", "actually", "the", "more", "x",
                            "want", "get", "my", "your", "after", "could", "should", "would", "today",
                            "will", "going", "when", "until", "was", "did", "then", "later", "minutes", "seconds",
                            "what", "where", "who", "how", "why", "can", "thanks", "yeah", "yes", "maybe",
                            "really", "any", "is", "are", "i", "they", "their", "him", "her", "another"]
        return !blocked.contains(name) && !name.split(separator: " ").contains { conversation.contains(String($0)) }
    }

    private static func timer(_ turn: String) -> CoachCommand? {
        if let parts = turn.fields(#"(?:i prefer|use|give me|set) (.+?) (?:of )?rest (?:on|for|after) (.+)"#),
           let seconds = duration(parts[0]) {
            if ["heavy compounds", "heavy compound lifts", "compound lifts", "compound exercises"].contains(parts[1]) {
                return .heavyCompoundRest(seconds)
            }
            if ["this", "this exercise", "this lift"].contains(parts[1]) {
                return .exerciseRest(seconds: seconds, exercise: nil)
            }
            if validName(parts[1]) { return .exerciseRest(seconds: seconds, exercise: parts[1]) }
            return .clarify("Which exercise is that rest for?")
        }
        if let parts = turn.fields(#"(?:set |change )?(?:my )?rest (?:for|on) (.+?) to (.+)"#),
           let seconds = duration(parts[1]) {
            if ["this", "this exercise", "this lift"].contains(parts[0]) {
                return .exerciseRest(seconds: seconds, exercise: nil)
            }
            if validName(parts[0]) { return .exerciseRest(seconds: seconds, exercise: parts[0]) }
            return .clarify("Which exercise is that rest for?")
        }
        if let parts = turn.fields(#"i prefer (.+?) (?:of )?rest"#), let seconds = duration(parts[0]) {
            return .defaultRest(seconds)
        }
        if let fields = turn.fields(#"(?:set |change )?(?:my )?default rest(?: to| is)? (.+)"#),
           let seconds = duration(fields[0]) { return .defaultRest(seconds) }
        if let fields = turn.fields(#"(?:(?:give me )?another |add |extend (?:my |the )?rest by )(.+?)(?: of rest)?"#),
           let seconds = duration(fields[0]) { return .rest(seconds: seconds, extend: true) }
        if let fields = turn.fields(#"(?:give me )?(\d+) (?:more|extra) (.+?)(?: of rest)?"#),
           let seconds = duration(fields[0] + " " + fields[1]) { return .rest(seconds: seconds, extend: true) }
        if let parts = turn.fields(#"(?:give me|rest(?: for)?|set (?:a )?timer for|start (?:a )?timer for) (.+?)(?: of rest)?"#)
            ?? turn.fields(#"(.+) of rest"#), let seconds = duration(parts[0]) {
            return .rest(seconds: seconds, extend: false)
        }
        return nil
    }

    private static func duration(_ text: String) -> Int? {
        switch text {
        case "a minute", "a min": return 60
        case "a minute and a half", "1 minute and a half", "1 and a half minutes": return 90
        case "half a minute": return 30
        default: break
        }
        guard let fields = text.fields(#"(\d{1,4}(?:\.\d{1,2})?) (seconds?|secs?|minutes?|mins?)(?: (?:and )?(\d\d?) (?:seconds?|secs?))?"#),
              let value = Double(fields[0]) else { return nil }
        let minutes = fields[1].hasPrefix("m")
        let extra = Int(fields[2]) ?? 0
        guard extra < 60, minutes || fields[2].isEmpty else { return nil }
        return Int(exactly: value * (minutes ? 60 : 1) + Double(extra))
    }

    private static func group(_ turn: String, unit: WeightUnit) -> CoachCommand? {
        if let fields = turn.fields(#"left (?:arm |leg )?(?:did )?(.+?) (?:and )?right (?:arm |leg )?(?:did )?(.+)"#),
           var left = set(fields[0], unit: unit), var right = set(fields[1], unit: unit),
           left.reps != nil, right.reps != nil {
            left.side = .left
            right.side = .right
            return .group([left, right], .unilateral)
        }
        if let fields = turn.fields(#"right (?:arm |leg )?(?:did )?(.+?) (?:and )?left (?:arm |leg )?(?:did )?(.+)"#),
           var right = set(fields[0], unit: unit), var left = set(fields[1], unit: unit),
           left.reps != nil, right.reps != nil {
            left.side = .left
            right.side = .right
            return .group([left, right], .unilateral)
        }
        if let fields = turn.fields(#"(?:(.+?) (?:and then |and |then )?)?(?:drop|dropped) to (\d+(?:\.\d+)?(?: kg| kilos?)?) (?:and (?:do|did) (?:another )?|for )(\d+)(?: reps?)?"#),
           let drop = set(fields[1] + " for " + fields[2], unit: unit) {
            if fields[0].isEmpty { return .group([drop], .drop) }
            if let first = set(fields[0], unit: unit), first.reps != nil { return .group([first, drop], .drop) }
        }
        if let fields = turn.fields(#"(?:(.+?) )?rest pause (?:another )?(.+)"#),
           let last = set(fields[1], unit: unit), last.reps != nil {
            if fields[0].isEmpty { return .group([last], .restPause) }
            if let first = set(fields[0], unit: unit), first.reps != nil { return .group([first, last], .restPause) }
        }
        return nil
    }

    private static func set(_ text: String, unit: WeightUnit) -> SetInput? {
        var phrase = text.fields(#"(?:please )?(.+?)(?: please)?"#)?[0] ?? text
        phrase = phrase.fields(#"(?:i just did|just did|i did|did|log|i got|got|i managed|managed) (.+)"#)?[0] ?? phrase
        phrase = phrase.fields(#"(?:a )?set of (.+)"#)?[0] ?? phrase
        var input = SetInput()

        if let parts = phrase.fields(#"(?:warm up set|warmup set|warm up|warmup|working set)(?: at| with)? (.+)"#) {
            input.type = phrase.hasPrefix("working") ? .normal : .warmup
            phrase = parts[0]
        }
        if let parts = phrase.fields(#"(.+?) (?:no rest|no timer|without rest|skip rest|don't start a timer(?: for this one)?)"#) {
            phrase = parts[0]
            input.skipRest = true
        }
        if let parts = phrase.fields(#"(.+?) (?:to failure|went to failure|warm up|warmup|working set)"#) {
            input.type = phrase.hasSuffix("failure") ? .failure : phrase.hasSuffix("working set") ? .normal : .warmup
            phrase = parts[0]
        }
        if let parts = phrase.fields(#"(.+?) (?:at |with )?(?:rpe|r p e) (\d{1,2}(?:\.\d+)?)"#) {
            input.rpe = Double(parts[1])
            phrase = parts[0]
        } else if let parts = phrase.fields(#"(.+?) (?:at |with )?(?:(?:rir|r i r) (\d\d?)|(\d\d?) (?:(?:reps? )?in reserve|(?:reps? )?left in the tank|rir|r i r))"#) {
            input.rir = Int(parts[1] + parts[2])
            phrase = parts[0]
        }

        if let parts = phrase.fields(#"(.+?) (?:and )?(?:the )?last (\d{1,3}) (?:were |was )?(partials?|assisted)(?: reps?)?"#) {
            phrase = parts[0]
            if parts[2] == "assisted" { input.assisted = Int(parts[1]) }
            else { input.partials = Int(parts[1]) }
        } else if let parts = phrase.fields(#"(.+?) (?:and|plus) (\d{1,3}) (partials?|assisted)(?: reps?)?"#),
                  let base = set(parts[0], unit: unit), let reps = base.reps, let extra = Int(parts[1]),
                  base.assisted == nil, base.partials == nil, base.type == nil, base.rir == nil,
                  base.rpe == nil, !base.skipRest {
            input.reps = reps + extra
            input.weightKg = base.weightKg
            input.kind = base.kind
            if parts[2] == "assisted" { input.assisted = extra } else { input.partials = extra }
            return input
        }

        if let parts = phrase.fields(#"(?:same (?:weight|load)(?: as before)?(?: for)? )?(\d{1,3})(?: full)?(?: reps?| repetitions?)?"#) {
            input.reps = Int(parts[0])
        } else if let parts = phrase.fields(#"(\d{1,3})(?: full)?(?: reps?| repetitions?)? (?:at|with) (?:the )?same (?:weight|load)"#) {
            input.reps = Int(parts[0])
        } else if let parts = phrase.fields(#"(\d\d?) (more|fewer|less)(?: reps?)? than last time"#),
                  let delta = Int(parts[0]) {
            input.moreReps = parts[1] == "more" ? delta : -delta
        } else if let parts = phrase.fields(#"(.+?) (?:hold|held|for) (.+)"#),
                  let seconds = duration(parts[1]), let load = parseLoad(parts[0], unit: unit) {
            input.seconds = seconds
            input.weightKg = load.kg
            input.kind = load.kind
        } else if let parts = phrase.fields(#"(?:held it|hold|held|duration)(?: for)? (.+)"#),
                  let seconds = duration(parts[0]) {
            input.seconds = seconds
        } else if let parts = phrase.fields(#"(?:ran |walked |rowed |distance )?(\d{1,6}(?:\.\d+)?) (m|metres?|meters?|km|kilometres?|kilometers?|k)(?: in (.+))?"#),
                  let distance = Double(parts[0]) {
            if !parts[2].isEmpty {
                guard let seconds = duration(parts[2]) else { return nil }
                input.seconds = seconds
            }
            input.metres = distance * (parts[1].hasPrefix("k") ? 1_000 : 1)
        } else {
            let load: String
            if let parts = phrase.fields(#"(.+?) (?:for|x|times|4|by) (\d{1,3})(?: full)?(?: reps?)?"#) {
                load = parts[0]
                input.reps = Int(parts[1])
            } else if let parts = phrase.fields(#"(\d{1,3})(?: reps?)? (?:at|with) (.+)"#) {
                input.reps = Int(parts[0])
                load = parts[1]
            } else if let parts = phrase.fields(#"(\d{1,3}) reps? (.+)"#) {
                input.reps = Int(parts[0])
                load = parts[1]
            } else if let parts = phrase.fields(#"(.+?) (\d{1,3}) reps?"#) {
                load = parts[0]
                input.reps = Int(parts[1])
            } else {
                load = phrase
            }
            guard let parsed = parseLoad(load, unit: unit) else { return nil }
            input.kind = parsed.kind
            input.weightKg = parsed.kg
        }
        return input
    }

    private static func parseLoad(_ text: String, unit: WeightUnit) -> (kg: Double, kind: LoadKind?)? {
        if text == "bodyweight" || text == "body weight" || text == "just bodyweight" || text == "just body weight" {
            return (0, .bodyweight)
        }
        if let parts = text.fields(#"number (\d{1,4}(?:\.\d{1,3})?) on the stack"#),
           let weight = Double(parts[0]) {
            return (weight, .stack)
        }
        let prefix = #"(?:((?:body ?weight )?plus|added|assisted by|assisted|stack|machine stack) )?"#
        let value = #"(\d{1,4}(?:\.\d{1,3})?)(?: (kg|kgs|kilos?|kilograms?|lb|lbs|pounds?))?"#
        let suffix = #"(?: (total|on each side|each side|per side|a side|each dumbbell|per dumbbell|per hand|each hand|each|added|assistance|of assistance|on the stack))?"#
        guard let parts = text.fields(prefix + value + suffix),
              let weight = Double(parts[1]), parts[0].isEmpty || parts[3].isEmpty else { return nil }
        let kind: LoadKind?
        switch parts[0] + parts[3] {
        case "": kind = nil
        case "total": kind = .total
        case "per side", "each side", "on each side", "a side": kind = .perSide
        case "each dumbbell", "per dumbbell", "per hand", "each hand", "each": kind = .perDumbbell
        case "body weight plus", "bodyweight plus", "plus", "added": kind = .added
        case "assisted", "assisted by", "assistance", "of assistance": kind = .assistance
        case "stack", "machine stack", "on the stack": kind = .stack
        default: return nil
        }
        let source: WeightUnit = parts[2].isEmpty ? unit : parts[2].hasPrefix("k") ? .kg : .lb
        return (kind == .stack ? weight : source.toKg(weight), kind)
    }

    // NumberFormatter(.spellOut) can read "seventy five" as 7005. Parse only the small
    // English number grammar used in workouts. Preserve all other words for full-turn matching.
    private static let small = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight",
                                "nine", "ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen",
                                "sixteen", "seventeen", "eighteen", "nineteen"]
    private static let tens = ["twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety"]

    private static func normalized(_ text: String) -> String? {
        let lower = text.lowercased().replacingOccurrences(of: "’", with: "'")
        guard lower.range(of: #"(?:^|\s)[−-]\s*\w|(?<!\d)\.\d|\d[–-]\d"#, options: .regularExpression) == nil else { return nil }
        let clean = lower
            .replacingOccurrences(of: #"(?<=\d|kg|lb|\s)\s*[×x]\s*(?=\d)"#, with: " x ", options: .regularExpression)
            .replacingOccurrences(of: #"(?<=\d)(?=kgs?|lbs?|km|k\b|m\b|reps?|secs?\b|mins?\b|seconds?\b|minutes?\b)"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"(?<!\d)\.|\.(?!\d)|[,?!…:;–-]"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: "+", with: " plus ")
        let tokens = clean.split(whereSeparator: \.isWhitespace).map(String.init)
        var words = [String]()
        var cursor = 0
        func token(_ offset: Int = 0) -> String {
            cursor + offset < tokens.count ? tokens[cursor + offset] : ""
        }
        func digit(_ word: String) -> Int? {
            guard let digit = small.firstIndex(of: word), digit < 10 else { return nil }
            return digit
        }
        func belowHundred() -> Int? {
            if let index = tens.firstIndex(of: token()) {
                cursor += 1
                if let ones = digit(token()), ones > 0 {
                    cursor += 1
                    return (index + 2) * 10 + ones
                }
                return (index + 2) * 10
            }
            guard let n = small.firstIndex(of: token()) else { return nil }
            cursor += 1
            return n
        }
        while cursor < tokens.count {
            if token() == "one", words.last == "this" {
                words.append(token())
                cursor += 1
                continue
            }
            let whole: Int
            if let hundreds = digit(token()), hundreds > 0, token(1) == "hundred" {
                cursor += 2
                let next = cursor
                if token() == "and" { cursor += 1 }
                if let remainder = belowHundred() { whole = hundreds * 100 + remainder }
                else { cursor = next; whole = hundreds * 100 }
            } else if let value = belowHundred() {
                whole = value
            } else {
                words.append(token())
                cursor += 1
                continue
            }
            var number = String(whole)
            if token() == "point", digit(token(1)) != nil {
                cursor += 1
                number += "."
                while let d = digit(token()) { number += String(d); cursor += 1 }
            } else if token() == "and", token(1) == "a", token(2) == "half" {
                cursor += 3
                number += ".5"
            }
            words.append(number)
        }
        return words.joined(separator: " ")
    }
}

private extension String {
    /// Anchoring both ends prevents a passing remark containing "70 for ten" from logging a set.
    func fields(_ pattern: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: "^(?:" + pattern + ")$"),
              let match = regex.firstMatch(in: self, range: NSRange(startIndex..., in: self)) else { return nil }
        return (0..<regex.numberOfCaptureGroups).map { index in
            guard let range = Range(match.range(at: index + 1), in: self) else { return "" }
            return String(self[range])
        }
    }
}
