import Testing
@testable import AtollCore

@Suite("Directed final workout turns")
struct WorkoutLanguageTests {
    private func check(_ examples: [(String, CoachCommand)], active: Bool = true) {
        for (text, expected) in examples {
            let command = WorkoutLanguage.parse(text, active: active)
            #expect(command == expected, "Turn ‘\(text)’")
        }
    }

    @Test func spontaneousStart() {
        check([
            ("Back day, starting with pulldowns", .start(title: "Back day", exercise: "pulldowns")),
            ("Let's do back today.", .start(title: "Back day", exercise: nil)),
            ("Starting an upper-body session.", .start(title: "Upper body day", exercise: nil)),
            ("I’m doing legs.", .start(title: "Legs day", exercise: nil)),
            ("Let's train shoulders and chest.", .start(title: "Shoulders and chest day", exercise: nil)),
            ("Start a workout.", .start(title: "Strength", exercise: nil)),
            ("Starting with lat pulldowns.", .start(title: "Strength", exercise: "lat pulldowns"))
        ], active: false)
    }

    @Test func exerciseChanges() {
        check([
            ("Switch to cable rows", .select("cable rows")),
            ("Starting with lat pulldowns.", .select("lat pulldowns")),
            ("Let's do chest-supported rows.", .select("chest supported rows")),
            ("Next, single-arm dumbbell rows.", .select("single arm dumbbell rows")),
            ("Actually, let's do pull-ups instead.", .select("pull ups")),
            ("Let's switch to... cable rows.", .select("cable rows")),
            ("Switch to pull-up.", .select("pull up")),
            ("Starting with clean and jerk", .select("clean and jerk")),
            ("When I say rows, I normally mean chest-supported rows.", .alias("rows", "chest supported rows")),
            ("Superset this with cable curls.", .link("cable curls", .superset)),
            ("Giant set with Meadows rows.", .link("meadows rows", .giant))
        ])
    }

    @Test func renameRequiresTheCorrectExercise() {
        let text = "I meant incline press, not flat press."
        #expect(WorkoutLanguage.parse(text, active: true, currentExercise: "Flat Press") == .renameExercise("incline press"))
        for exercise in [nil, "Cable Row", "Incline Press"] {
            guard case .clarify = WorkoutLanguage.parse(text, active: true, currentExercise: exercise) else {
                Issue.record("Expected clarification for a mismatched exercise")
                return
            }
        }
    }

    @Test func spokenNumbers() {
        check([
            ("70 for twelve", .set(SetInput(weightKg: 70, reps: 12))),
            ("seventy for twelve", .set(SetInput(weightKg: 70, reps: 12))),
            ("70 4 12", .set(SetInput(weightKg: 70, reps: 12))),
            ("70×12", .set(SetInput(weightKg: 70, reps: 12))),
            ("70 x 12", .set(SetInput(weightKg: 70, reps: 12))),
            ("70kg for 12 reps", .set(SetInput(weightKg: 70, reps: 12))),
            ("70kgx12", .set(SetInput(weightKg: 70, reps: 12))),
            ("70 kg x12", .set(SetInput(weightKg: 70, reps: 12))),
            ("80 kilos for eight.", .set(SetInput(weightKg: 80, reps: 8))),
            ("Seventy five for twelve", .set(SetInput(weightKg: 75, reps: 12))),
            ("One hundred and twenty-five point five kilos for three.", .set(SetInput(weightKg: 125.5, reps: 3))),
            ("Eighty kilos for... actually, seventy-five for eight.", .set(SetInput(weightKg: 75, reps: 8))),
            ("Thirty two point two five for six.", .set(SetInput(weightKg: 32.25, reps: 6))),
            ("I did 12 at 60.", .set(SetInput(weightKg: 60, reps: 12))),
            ("I did twelve reps with sixty kilos", .set(SetInput(weightKg: 60, reps: 12))),
            ("Same weight, ten reps.", .set(SetInput(reps: 10))),
            ("Same weight, ten", .set(SetInput(reps: 10))),
            ("Twelve.", .set(SetInput(reps: 12))),
            ("Same again.", .set(SetInput(repeatLast: true))),
            ("Two more than last time.", .set(SetInput(moreReps: 2)))
        ])
    }

    @Test func loadSemantics() {
        check([
            ("Twenty per side", .set(SetInput(weightKg: 20, kind: .perSide))),
            ("Twenty kilos each side, eight reps.", .set(SetInput(weightKg: 20, kind: .perSide, reps: 8))),
            ("Thirty kg per dumbbell for 10", .set(SetInput(weightKg: 30, kind: .perDumbbell, reps: 10))),
            ("Bodyweight for fifteen.", .set(SetInput(weightKg: 0, kind: .bodyweight, reps: 15))),
            ("Body weight plus 25 kilos for 3", .set(SetInput(weightKg: 25, kind: .added, reps: 3))),
            ("10 kilos of assistance for eight.", .set(SetInput(weightKg: 10, kind: .assistance, reps: 8))),
            ("Stack 12 for eight.", .set(SetInput(weightKg: 12, kind: .stack, reps: 8))),
            ("40 total for ten", .set(SetInput(weightKg: 40, kind: .total, reps: 10))),
            ("100 lbs for 12", .set(SetInput(weightKg: WeightUnit.lb.toKg(100), reps: 12)))
        ])
        #expect(WorkoutLanguage.parse("75 for 8", active: true, unit: .lb) ==
                .set(SetInput(weightKg: WeightUnit.lb.toKg(75), reps: 8)))
        #expect(WorkoutLanguage.parse("75kg for 8", active: true, unit: .lb) ==
                .set(SetInput(weightKg: 75, reps: 8)))
        #expect(WorkoutLanguage.parse("Thirty kg each for 10", active: true, currentExercise: "Dumbbell curl") ==
                .set(SetInput(weightKg: 30, kind: .perDumbbell, reps: 10)))
    }

    @Test func setMethodsAndDetails() {
        check([
            ("Eight, last two partials", .set(SetInput(reps: 8, partials: 2))),
            ("Ten reps, last two were partials.", .set(SetInput(reps: 10, partials: 2))),
            ("Eight full reps and three partials.", .set(SetInput(reps: 11, partials: 3))),
            ("I did ten reps, and... the last three were assisted.", .set(SetInput(reps: 10, assisted: 3))),
            ("Eight, one rep in reserve.", .set(SetInput(reps: 8, rir: 1))),
            ("75 for eight at RPE 8.5", .set(SetInput(weightKg: 75, reps: 8, rpe: 8.5))),
            ("Ten reps to failure", .set(SetInput(reps: 10, type: .failure))),
            ("50 for ten, no timer", .set(SetInput(weightKg: 50, reps: 10, skipRest: true))),
            ("Drop to 40 and do another eight", .group([SetInput(weightKg: 40, reps: 8)], .drop)),
            ("Did 12 at 60, dropped to 40 and did another eight.",
             .group([SetInput(weightKg: 60, reps: 12), SetInput(weightKg: 40, reps: 8)], .drop)),
            ("Rest pause another four.", .group([SetInput(reps: 4)], .restPause)),
            ("Left ten, right twelve", .group([SetInput(reps: 10, side: .left), SetInput(reps: 12, side: .right)], .unilateral)),
            ("Left arm did ten, right arm did twelve.",
             .group([SetInput(reps: 10, side: .left), SetInput(reps: 12, side: .right)], .unilateral)),
            ("Left 30 for 8 and right 32.5 for 10",
             .group([SetInput(weightKg: 30, reps: 8, side: .left), SetInput(weightKg: 32.5, reps: 10, side: .right)], .unilateral)),
            ("Held for one minute and twenty seconds.", .set(SetInput(seconds: 80))),
            ("Distance 2.5 km", .set(SetInput(metres: 2500))),
            ("Same weight, but with a three-second eccentric.", .note("Same weight, but with a three-second eccentric."))
        ])
    }

    @Test func corrections() {
        check([
            ("Actually, nine", .correct(SetInput(reps: 9))),
            ("Make that nine reps.", .correct(SetInput(reps: 9))),
            ("Actually, that was 75 kilos.", .correct(SetInput(weightKg: 75))),
            ("Make that 75 for 8.", .correct(SetInput(weightKg: 75, reps: 8))),
            ("The last two were partials.", .correct(SetInput(partials: 2))),
            ("That was a warm-up.", .correct(SetInput(type: .warmup))),
            ("That was a warm-up set.", .correct(SetInput(type: .warmup))),
            ("That wasn't a working set.", .correct(SetInput(type: .warmup))),
            ("Went to failure.", .correct(SetInput(type: .failure))),
            ("Delete the last set.", .deleteLast),
            ("Undo that.", .undo)
        ])
    }

    @Test func restAndSession() {
        check([
            ("Give me two minutes.", .rest(seconds: 120, extend: false)),
            ("Give me another thirty seconds", .rest(seconds: 30, extend: true)),
            ("Another thirty seconds.", .rest(seconds: 30, extend: true)),
            ("Give me another one minute.", .rest(seconds: 60, extend: true)),
            ("Give me thirty more seconds.", .rest(seconds: 30, extend: true)),
            ("Extend my rest by 45 seconds", .rest(seconds: 45, extend: true)),
            ("Add 1 minute 30 seconds.", .rest(seconds: 90, extend: true)),
            ("Rest for 1 minute.", .rest(seconds: 60, extend: false)),
            ("Skip the rest.", .skipRest),
            ("How long have I got left?", .restRemaining),
            ("I'm ready now.", .skipRest),
            ("Don't start a timer for this one.", .noRest),
            ("Set default rest to 2 minutes.", .defaultRest(120)),
            ("What did I do last time?", .history),
            ("How much did I do last time?", .history),
            ("Have I progressed on this exercise?", .progress),
            ("What's my heart rate?", .heartRate),
            ("That's it for today.", .finish),
            ("Finish workout", .finish),
            ("Finished workout", .finish),
            ("Finished my workout", .finish),
            ("Done with the workout", .finish),
            ("We're done.", .finish),
            ("Stop listening.", .pauseVoice),
            ("Wait.", .stopSpeaking)
        ])
    }

    @Test func neverCommitIncompleteOrUnrelatedTurns() {
        for text in [
            "", "Mm-hmm", "Can you spot me?", "Do you want a hand?", "He did seventy for twelve.",
            "I could do eighty for eight", "I think he said 70 for 12", "70 for 12 or 75 for 8",
            "Don't log 70 for 12", "Don't delete the last set", "Can we finish workout later",
            "70 for", "seventy for... actually", "70 for 8 and the last", "Actually", "Switch to",
            "Moving to the cable machine", "Make that seventy-five", "Give me", "20 for -5", "-70 for 12",
            "30 kilograms each for ten", "Thirty seconds",
            "There are 10 people", "Are you doing 8 reps", "Don't switch to cable rows", "Not 70 for 12",
            "Have you done 90 for 8 before?", "Anyone using the bench?", "I'm doing well, thanks.",
            "Did you do 12?", "Are we doing cable rows?", "Did you say finish workout?",
            "Next week let's do leg day", "Last week I did 70 for 12.", "I did 70 for 12 last week.",
            "I usually do 70 for twelve", "Then do 70 for 12", "If I do 70 for twelve is that good?",
            "I meant Saturday, not Sunday.", "Let's do three more", "Give me 10 reps next time.",
            "70 for .5 reps", "70 for 8-10", "70 for 8 or 9", "I said 70, not 90",
            "We're done with the bench", "No, don’t finish the workout.", "Don't undo that.",
            "I almost went to failure", "What if I went to failure?", "I'm ready now if you are",
            String(repeating: "1", count: 514)
        ] {
            let command = WorkoutLanguage.parse(text, active: true)
            if case .clarify = command { continue }
            #expect(command == nil, "Unexpected action from ‘\(text)’")
        }
    }
}
