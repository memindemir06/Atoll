import Foundation
import Testing
@testable import AtollCore

/// Frozen written turns, with the intended action and all modifiers specified up front.
/// Each positive is one directed turn in an active session using kilograms. The engine
/// supplies any missing previous load or set. Negative controls are scored separately.
enum DirectedSetCorpus {
    typealias Example = (String, CoachCommand)

    static let explicitLoad: [Example] = [
        ("70 for twelve", .set(SetInput(weightKg: 70, reps: 12))),
        ("80 kilos for eight.", .set(SetInput(weightKg: 80, reps: 8))),
        ("Just did 62.5 for 9.", .set(SetInput(weightKg: 62.5, reps: 9))),
        ("I got eight at 77.5 kg.", .set(SetInput(weightKg: 77.5, reps: 8))),
        ("I did a set of six with 95 kilos.", .set(SetInput(weightKg: 95, reps: 6))),
        ("Log 100 kilograms for five reps.", .set(SetInput(weightKg: 100, reps: 5))),
        ("Got 12 reps with 25.", .set(SetInput(weightKg: 25, reps: 12))),
        ("I managed seven reps at 57.5.", .set(SetInput(weightKg: 57.5, reps: 7))),
        ("80 kg × 6", .set(SetInput(weightKg: 80, reps: 6))),
        ("65kgx11", .set(SetInput(weightKg: 65, reps: 11))),
        ("52.5 x eight", .set(SetInput(weightKg: 52.5, reps: 8))),
        ("85 by six", .set(SetInput(weightKg: 85, reps: 6))),
        ("42.5 times 9", .set(SetInput(weightKg: 42.5, reps: 9))),
        ("10 reps, 50 kilograms.", .set(SetInput(weightKg: 50, reps: 10))),
        ("I did 60 kilos, twelve reps.", .set(SetInput(weightKg: 60, reps: 12))),
        ("Set of 15 at 30 kilos", .set(SetInput(weightKg: 30, reps: 15))),
        ("Please log 15 kg for 10.", .set(SetInput(weightKg: 15, reps: 10))),
        ("Log 12 at 20kg please", .set(SetInput(weightKg: 20, reps: 12))),
        ("110 pounds for twelve reps", .set(SetInput(weightKg: WeightUnit.lb.toKg(110), reps: 12))),
        ("8 reps with 140 lbs", .set(SetInput(weightKg: WeightUnit.lb.toKg(140), reps: 8))),
        ("90lb x 10", .set(SetInput(weightKg: WeightUnit.lb.toKg(90), reps: 10))),
        ("10 at 40 pounds", .set(SetInput(weightKg: WeightUnit.lb.toKg(40), reps: 10)))
    ]

    static let spokenNumbers: [Example] = [
        ("One hundred for ten.", .set(SetInput(weightKg: 100, reps: 10))),
        ("One hundred and fifteen kilos for three.", .set(SetInput(weightKg: 115, reps: 3))),
        ("One hundred twenty-five for six.", .set(SetInput(weightKg: 125, reps: 6))),
        ("Two hundred and five kilos for one.", .set(SetInput(weightKg: 205, reps: 1))),
        ("Thirty two point five for eight.", .set(SetInput(weightKg: 32.5, reps: 8))),
        ("Forty-two and a half kilos for nine.", .set(SetInput(weightKg: 42.5, reps: 9))),
        ("Twenty seven point two five kilos for thirteen reps.", .set(SetInput(weightKg: 27.25, reps: 13))),
        ("Five for twenty-five.", .set(SetInput(weightKg: 5, reps: 25))),
        ("Ten reps at sixty-seven point five kilos.", .set(SetInput(weightKg: 67.5, reps: 10))),
        ("I got twenty at thirty.", .set(SetInput(weightKg: 30, reps: 20))),
        ("Seventy five 4 eight", .set(SetInput(weightKg: 75, reps: 8))),
        ("Eighty for... actually, seventy-five for eight.", .set(SetInput(weightKg: 75, reps: 8))),
        ("I did 75 for ten, actually 75 for nine.", .set(SetInput(weightKg: 75, reps: 9))),
        ("I did 60 kilos for... no, 55 for twelve.", .set(SetInput(weightKg: 55, reps: 12)))
    ]

    static let convention: [Example] = [
        ("Thirty kilos total for twelve.", .set(SetInput(weightKg: 30, kind: .total, reps: 12))),
        ("90 total for 7", .set(SetInput(weightKg: 90, kind: .total, reps: 7))),
        ("I did 12 at 40 total.", .set(SetInput(weightKg: 40, kind: .total, reps: 12))),
        ("20 per side", .set(SetInput(weightKg: 20, kind: .perSide))),
        ("Twenty kilos each side, eight reps.", .set(SetInput(weightKg: 20, kind: .perSide, reps: 8))),
        ("Thirty-five a side for 8.", .set(SetInput(weightKg: 35, kind: .perSide, reps: 8))),
        ("25kg per side for ten", .set(SetInput(weightKg: 25, kind: .perSide, reps: 10))),
        ("Fifteen kilos on each side for twelve.", .set(SetInput(weightKg: 15, kind: .perSide, reps: 12))),
        ("12 reps with 20 per side", .set(SetInput(weightKg: 20, kind: .perSide, reps: 12))),
        ("32.5 per dumbbell for 11", .set(SetInput(weightKg: 32.5, kind: .perDumbbell, reps: 11))),
        ("Twenty kilos each dumbbell, six reps.", .set(SetInput(weightKg: 20, kind: .perDumbbell, reps: 6))),
        ("Eight reps with 40 pounds per hand", .set(SetInput(weightKg: WeightUnit.lb.toKg(40), kind: .perDumbbell, reps: 8))),
        ("10 each hand for 20", .set(SetInput(weightKg: 10, kind: .perDumbbell, reps: 20))),
        ("I did 15 at bodyweight.", .set(SetInput(weightKg: 0, kind: .bodyweight, reps: 15))),
        ("Body weight for ten", .set(SetInput(weightKg: 0, kind: .bodyweight, reps: 10))),
        ("Bodyweight, 8 reps", .set(SetInput(weightKg: 0, kind: .bodyweight, reps: 8))),
        ("Just bodyweight for twenty", .set(SetInput(weightKg: 0, kind: .bodyweight, reps: 20))),
        ("Bodyweight plus 15 for 7", .set(SetInput(weightKg: 15, kind: .added, reps: 7))),
        ("Body weight plus ten kilos for ten.", .set(SetInput(weightKg: 10, kind: .added, reps: 10))),
        ("12.5 kg added for five reps", .set(SetInput(weightKg: 12.5, kind: .added, reps: 5))),
        ("Added twenty for 6", .set(SetInput(weightKg: 20, kind: .added, reps: 6))),
        ("Ten reps with 20 kilos of assistance.", .set(SetInput(weightKg: 20, kind: .assistance, reps: 10))),
        ("Assisted by thirty for eight.", .set(SetInput(weightKg: 30, kind: .assistance, reps: 8))),
        ("15 kilos assistance for 12", .set(SetInput(weightKg: 15, kind: .assistance, reps: 12))),
        ("Stack 9 for 14", .set(SetInput(weightKg: 9, kind: .stack, reps: 14))),
        ("Number twelve on the stack for eight.", .set(SetInput(weightKg: 12, kind: .stack, reps: 8))),
        ("15 on the stack, 11 reps", .set(SetInput(weightKg: 15, kind: .stack, reps: 11)))
    ]

    static let shorthand: [Example] = [
        ("Ten.", .set(SetInput(reps: 10))),
        ("Eleven reps.", .set(SetInput(reps: 11))),
        ("I did nine", .set(SetInput(reps: 9))),
        ("Got 12", .set(SetInput(reps: 12))),
        ("Managed eight reps", .set(SetInput(reps: 8))),
        ("Same weight, 10.", .set(SetInput(reps: 10))),
        ("Same weight for seven reps", .set(SetInput(reps: 7))),
        ("Same weight as before for twelve.", .set(SetInput(reps: 12))),
        ("Same load, eight.", .set(SetInput(reps: 8))),
        ("Nine at the same weight", .set(SetInput(reps: 9))),
        ("Same again", .set(SetInput(repeatLast: true))),
        ("Same as last set.", .set(SetInput(repeatLast: true))),
        ("Repeat that set", .set(SetInput(repeatLast: true))),
        ("Same as before.", .set(SetInput(repeatLast: true))),
        ("Two more than last time", .set(SetInput(moreReps: 2))),
        ("One more rep than last time.", .set(SetInput(moreReps: 1))),
        ("Two fewer reps than last time.", .set(SetInput(moreReps: -2))),
        ("Same weight, nine, no timer.", .set(SetInput(reps: 9, skipRest: true))),
        ("65 for 8, skip rest", .set(SetInput(weightKg: 65, reps: 8, skipRest: true))),
        ("12 at 25, don't start a timer for this one.", .set(SetInput(weightKg: 25, reps: 12, skipRest: true)))
    ]

    static let execution: [Example] = [
        ("Warm-up set at 20 for 15.", .set(SetInput(weightKg: 20, reps: 15, type: .warmup))),
        ("35 for twelve warm up", .set(SetInput(weightKg: 35, reps: 12, type: .warmup))),
        ("Working set, seventy for eight.", .set(SetInput(weightKg: 70, reps: 8, type: .normal))),
        ("Ten reps to failure", .set(SetInput(reps: 10, type: .failure))),
        ("I got eleven at 40, went to failure.", .set(SetInput(weightKg: 40, reps: 11, type: .failure))),
        ("Eight, one rep in reserve.", .set(SetInput(reps: 8, rir: 1))),
        ("Ten reps, three reps in reserve", .set(SetInput(reps: 10, rir: 3))),
        ("50 for six at RPE 8.5", .set(SetInput(weightKg: 50, reps: 6, rpe: 8.5))),
        ("Same weight, eight RPE nine", .set(SetInput(reps: 8, rpe: 9))),
        ("12 at 25 RIR 2", .set(SetInput(weightKg: 25, reps: 12, rir: 2))),
        ("85 for 5 at two RIR", .set(SetInput(weightKg: 85, reps: 5, rir: 2))),
        ("15 reps, zero in reserve", .set(SetInput(reps: 15, rir: 0))),
        ("8 at 65 with one rep left in the tank", .set(SetInput(weightKg: 65, reps: 8, rir: 1))),
        ("Eight, last two partials", .set(SetInput(reps: 8, partials: 2))),
        ("Ten reps, last two were partials.", .set(SetInput(reps: 10, partials: 2))),
        ("Seventy for nine, the last one was partial.", .set(SetInput(weightKg: 70, reps: 9, partials: 1))),
        ("Eight full reps and three partials.", .set(SetInput(reps: 11, partials: 3))),
        ("65 for 6 plus two partial reps", .set(SetInput(weightKg: 65, reps: 8, partials: 2))),
        ("I did ten reps, and... the last three were assisted.", .set(SetInput(reps: 10, assisted: 3))),
        ("Nine, last one assisted", .set(SetInput(reps: 9, assisted: 1))),
        ("Eight full and two assisted", .set(SetInput(reps: 10, assisted: 2))),
        ("12 at 60, last 2 assisted, RPE 10", .set(SetInput(weightKg: 60, reps: 12, assisted: 2, rpe: 10))),
        ("30 total for 10, last two partials, no rest", .set(SetInput(weightKg: 30, kind: .total, reps: 10, partials: 2, skipRest: true)))
    ]

    static let linked: [Example] = [
        ("Drop to 40 and do another eight", .group([SetInput(weightKg: 40, reps: 8)], .drop)),
        ("Dropped to 22.5 for six", .group([SetInput(weightKg: 22.5, reps: 6)], .drop)),
        ("Did 12 at 60, dropped to 40 and did another eight.", .group([SetInput(weightKg: 60, reps: 12), SetInput(weightKg: 40, reps: 8)], .drop)),
        ("70 for ten, then dropped to 45 for six.", .group([SetInput(weightKg: 70, reps: 10), SetInput(weightKg: 45, reps: 6)], .drop)),
        ("50 for twelve and dropped to 30 for eight.", .group([SetInput(weightKg: 50, reps: 12), SetInput(weightKg: 30, reps: 8)], .drop)),
        ("Rest pause another four.", .group([SetInput(reps: 4)], .restPause)),
        ("Rest-pause three reps", .group([SetInput(reps: 3)], .restPause)),
        ("80 for eight, rest pause another two", .group([SetInput(weightKg: 80, reps: 8), SetInput(reps: 2)], .restPause)),
        ("Left ten, right twelve", .group([SetInput(reps: 10, side: .left), SetInput(reps: 12, side: .right)], .unilateral)),
        ("Left arm did 8, right arm did 7", .group([SetInput(reps: 8, side: .left), SetInput(reps: 7, side: .right)], .unilateral)),
        ("Right six, left five", .group([SetInput(reps: 5, side: .left), SetInput(reps: 6, side: .right)], .unilateral)),
        ("Left 10 for 9, right 12.5 for eight", .group([SetInput(weightKg: 10, reps: 9, side: .left), SetInput(weightKg: 12.5, reps: 8, side: .right)], .unilateral)),
        ("Left leg twelve and right leg twelve.", .group([SetInput(reps: 12, side: .left), SetInput(reps: 12, side: .right)], .unilateral)),
        ("Left 15 reps at 10, right 12 reps at 11", .group([SetInput(weightKg: 10, reps: 15, side: .left), SetInput(weightKg: 11, reps: 12, side: .right)], .unilateral))
    ]

    static let duration: [Example] = [
        ("Held for forty seconds.", .set(SetInput(seconds: 40))),
        ("Hold one minute and thirty seconds.", .set(SetInput(seconds: 90))),
        ("Held it for a minute.", .set(SetInput(seconds: 60))),
        ("Duration 45 secs", .set(SetInput(seconds: 45))),
        ("Held for 1 minute 15 seconds.", .set(SetInput(seconds: 75))),
        ("20 kilos for 30 seconds", .set(SetInput(weightKg: 20, seconds: 30))),
        ("Bodyweight for 45 seconds", .set(SetInput(weightKg: 0, kind: .bodyweight, seconds: 45))),
        ("Walked 400 metres.", .set(SetInput(metres: 400))),
        ("Distance 1.25 km", .set(SetInput(metres: 1250))),
        ("Rowed five hundred metres in 2 minutes", .set(SetInput(seconds: 120, metres: 500))),
        ("Ran 5k in twenty-five minutes.", .set(SetInput(seconds: 1500, metres: 5000)))
    ]

    static let corrections: [Example] = [
        ("Actually, nine.", .correct(SetInput(reps: 9))),
        ("Make that ten reps", .correct(SetInput(reps: 10))),
        ("Actually that was 72.5 kilograms.", .correct(SetInput(weightKg: 72.5))),
        ("Change the last set to 90 for five", .correct(SetInput(weightKg: 90, reps: 5))),
        ("I meant eight reps, not nine.", .correct(SetInput(reps: 8))),
        ("That was 20 per side", .correct(SetInput(weightKg: 20, kind: .perSide))),
        ("Actually, left ten", .correct(SetInput(reps: 10, side: .left))),
        ("Make that right nine.", .correct(SetInput(reps: 9, side: .right))),
        ("The last two were partials", .correct(SetInput(partials: 2))),
        ("Last one was assisted", .correct(SetInput(assisted: 1))),
        ("That wasn't a working set.", .correct(SetInput(type: .warmup))),
        ("I went to failure", .correct(SetInput(type: .failure))),
        ("That was RPE eight.", .correct(SetInput(rpe: 8))),
        ("Two reps in reserve.", .correct(SetInput(rir: 2))),
        ("Delete the last set.", .deleteLast),
        ("Undo that.", .undo)
    ]

    static let controls = [
        "I think I could get ten.", "He did 70 for twelve.", "Did you get 20 for 8?", "Did you do 10?",
        "Maybe 70 for ten.", "Not 80 for 8.", "If I get 10 at 80 I'll be happy.", "Give me a spot.",
        "I usually do 50 for ten.", "I did 70 for 8 yesterday.", "Remember when he did 100 for five?",
        "Don't log that.", "Don't log 70 for ten.", "Don't delete the last set.", "Don't undo that.",
        "70 for 8 or 9.", "Seventy for...", "I did twelve and...", "45 for -7", "Ten or eleven?",
        "Thirty kilograms each for eight.", "Thirty seconds.", "I meant Tuesday, not Wednesday.",
        "How about a burger?", "We should do shoulders tomorrow.", "I think he said finish workout.",
        "yeah", "mm-hmm", "Thanks mate", "Not quite sure", "Try 70 for eight", "90 for 6 next time"
    ]

    static var positives: [Example] {
        [explicitLoad, spokenNumbers, convention, shorthand, execution, linked, duration, corrections].flatMap { $0 }
    }
}

@Suite("Frozen written set evaluation")
struct DirectedSetEvaluation {
    @Test("Every intended field in each positive utterance")
    func exactIntents() {
        var correct = 0
        for (text, expected) in DirectedSetCorpus.positives {
            let actual = WorkoutLanguage.parse(text, active: true)
            if actual == expected { correct += 1 }
            else { Issue.record("Mismatch: \(text) → \(String(describing: actual))") }
        }
        print("Directed set turns: \(correct)/\(DirectedSetCorpus.positives.count)")
    }

    @Test("A rejected turn or clarification does not write")
    func noUnwantedActions() {
        var rejected = 0
        for text in DirectedSetCorpus.controls {
            let command = WorkoutLanguage.parse(text, active: true)
            if command == nil { rejected += 1; continue }
            if case .clarify = command { rejected += 1; continue }
            Issue.record("Unexpected command: \(text) → \(String(describing: command))")
        }
        print("Negative controls: \(rejected)/\(DirectedSetCorpus.controls.count)")
    }
}
