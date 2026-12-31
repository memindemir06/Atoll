import Charts
import SwiftUI
import UniformTypeIdentifiers

private enum HistoryPeriod: String, CaseIterable {
    case month = "4 weeks", quarter = "12 weeks", all = "All time"

    var start: Date {
        if self == .all { return .distantPast }
        let calendar = Calendar.current
        let days = self == .month ? 28 : 84
        return calendar.date(byAdding: .day, value: 1 - days, to: calendar.startOfDay(for: Date())) ?? .distantPast
    }
}

/// Keep variants, weight conventions and left/right series separate.
private struct ExerciseSeries: Hashable {
    let name: String
    let kind: LoadKind?
    let side: Side?

    init(_ set: LoggedSet) {
        name = TrainingHistory.key(set.exerciseTitle)
        kind = set.loadKind
        side = set.side
    }

    var label: String {
        [name.capitalized, kind?.label ?? "Unspecified load", side?.rawValue.capitalized]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

private func elapsedText(_ seconds: TimeInterval) -> String {
    Duration.seconds(seconds.rounded()).formatted(.units(
        allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2
    ))
}

struct TrainingHistoryView: View {
    let coordinator: WorkoutSessionCoordinator
    @State private var period = HistoryPeriod.month
    @State private var kind: WorkoutKind?
    @State private var query = ""
    @State private var series: ExerciseSeries?
    @State private var exporting = false
    @State private var exportError: String?

    private var search: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        let all = coordinator.completedWorkouts.sorted { $0.startedAt > $1.startedAt }
        let start = period.start
        let filtered = all.filter { workout in
            guard workout.startedAt >= start, kind == nil || workout.kind == kind else { return false }
            if let series, !workout.loggedSets.contains(where: { ExerciseSeries($0) == series }) { return false }
            return search.isEmpty || workout.title.localizedCaseInsensitiveContains(search)
                || workout.exercises.contains { $0.title.localizedCaseInsensitiveContains(search) }
        }
        let choices = Set(all.flatMap(\.loggedSets).map(ExerciseSeries.init))
        List {
            if all.isEmpty {
                ContentUnavailableView("No workouts yet", systemImage: "calendar",
                                       description: Text("Finish a session to see it here."))
            } else {
                Section {
                    Picker("Period", selection: $period) {
                        ForEach(HistoryPeriod.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Picker("Workout", selection: $kind) {
                        Text("All types").tag(WorkoutKind?.none)
                        ForEach(WorkoutKind.allCases, id: \.self) { Text($0.displayName).tag(Optional($0)) }
                    }
                    if !choices.isEmpty {
                        Picker("Exercise", selection: $series) {
                            Text("All exercises").tag(ExerciseSeries?.none)
                            ForEach(choices.sorted { $0.label < $1.label }, id: \.self) { item in
                                Text(item.label).tag(Optional(item))
                            }
                        }
                        .pickerStyle(.navigationLink)
                    }
                }
                if filtered.isEmpty {
                    ContentUnavailableView {
                        Label("No matches", systemImage: "magnifyingglass")
                    } actions: {
                        Button("Show all workouts") {
                            query = ""
                            kind = nil
                            series = nil
                            period = .all
                        }
                    }
                } else {
                    Section {
                        let days = Set(filtered.map { Calendar.current.startOfDay(for: $0.startedAt) })
                        let duration = filtered.reduce(0) { $0 + $1.activeDurationSeconds }
                        HStack {
                            stat("Workouts", filtered.count.formatted())
                            Spacer()
                            stat("Days trained", days.count.formatted())
                            Spacer()
                            stat("Active time", elapsedText(duration))
                        }
                        .padding(.vertical, 4)
                        if let series {
                            SeriesChart(workouts: filtered, series: series, unit: coordinator.preferences.weightUnit)
                                .id(series)
                        }
                    } footer: {
                        if series == nil && !choices.isEmpty {
                            Text("Choose an exercise to see personal bests and trends.")
                        }
                    }
                    Section("Sessions") {
                        ForEach(filtered) { workout in
                            NavigationLink(value: workout.id) {
                                sessionRow(workout)
                            }
                        }
                    }
                }
            }
        }
        .navigationDestination(for: UUID.self) { id in
            WorkoutDetail(coordinator: coordinator, id: id)
        }
        .searchable(text: $query, prompt: "Workout or exercise")
        .navigationTitle("History")
        .tint(.teal)
        .onChange(of: choices) { _, updated in
            if let series, !updated.contains(series) { self.series = nil }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Export all workouts as JSON", systemImage: "square.and.arrow.up") { exporting = true }
                } label: {
                    Label("Export history", systemImage: "square.and.arrow.up")
                }
                .disabled(all.isEmpty)
            }
        }
        .fileExporter(isPresented: $exporting, document: WorkoutExport(records: all),
                      contentType: .json, defaultFilename: "Atoll workouts") { result in
            if case .failure(let error) = result { exportError = error.localizedDescription }
        }
        .historyError($exportError)
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value).font(.headline.monospacedDigit()).foregroundStyle(.teal)
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private func sessionRow(_ workout: CompletedWorkoutRecord) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(workout.startedAt.formatted(date: .abbreviated, time: .shortened))
                .font(.caption).foregroundStyle(.secondary)
            Label(workout.title, systemImage: workout.kind.symbolName)
                .font(.headline).labelStyle(.titleAndIcon)
            HStack(spacing: 12) {
                Text(elapsedText(workout.activeDurationSeconds))
                if workout.kind == .strength {
                    Text("\(workout.loggedSets.count) sets")
                }
                if workout.averageBPM > 0 {
                    Label("\(workout.averageBPM) bpm", systemImage: "heart.fill")
                }
            }
            .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
            if let series {
                let matches = workout.loggedSets.filter { ExerciseSeries($0) == series }
                Text(TrainingHistory.performance(matches, unit: coordinator.preferences.weightUnit))
                    .font(.subheadline).foregroundStyle(.teal)
            }
        }
        .padding(.vertical, 4)
    }
}

private struct SeriesChart: View {
    let workouts: [CompletedWorkoutRecord]
    let series: ExerciseSeries
    let unit: WeightUnit

    private enum Metric: String {
        case reps = "Reps", load = "Load", volume = "Volume", time = "Time", distance = "Distance"
    }
    @State private var selection: Metric = .reps

    private struct Point: Identifiable {
        var id: UUID
        var date: Date
        var value: Double
    }

    private func value(_ metric: Metric, sets: [LoggedSet]) -> Double? {
        guard !sets.isEmpty else { return nil }
        switch metric {
        case .reps: return sets.map { Double($0.fullReps) }.max()
        case .time: return sets.compactMap { $0.seconds.map(Double.init) }.max()
        case .distance: return sets.compactMap(\.metres).max()
        case .load:
            let loads = sets.filter { $0.fullReps > 0 }.map(\.weightKg)
            let load = series.kind == .assistance ? loads.min() : loads.max()
            return load.map { series.kind == .stack ? $0 : unit.fromKg($0) }
        case .volume: return unit.fromKg(sets.reduce(0) { $0 + $1.volumeKg })
        }
    }

    private func description(_ metric: Metric) -> String {
        switch metric {
        case .reps: return "Most full reps in one set"
        case .time: return "Longest set in seconds"
        case .distance: return "Longest set in metres"
        case .load:
            if series.kind == .stack { return "Highest stack marking for a full rep" }
            if series.kind == .assistance { return "Least assistance for a full rep (\(unit.symbol))" }
            return "Heaviest full rep (\(unit.symbol))"
        case .volume: return "Volume per workout · total \(unit.symbol) × full reps"
        }
    }

    var body: some View {
        let sessions = workouts.map { workout in
            (workout, workout.loggedSets.filter { $0.type != .warmup && ExerciseSeries($0) == series })
        }
        let sets = sessions.flatMap { $0.1 }
        let metrics = availableMetrics(sets)
        let metric = metrics.contains(selection) ? selection : metrics.first ?? .reps
        let points = sessions.compactMap { session -> Point? in
            guard let measured = value(metric, sets: session.1) else { return nil }
            return Point(id: session.0.id, date: session.0.startedAt, value: measured)
        }.reversed()
        let least = series.kind == .assistance && metric == .load
        let best = points.max { least ? $0.value > $1.value : $0.value < $1.value }

        VStack(alignment: .leading, spacing: 12) {
            Text(series.label).font(.headline)
            if let best, !metrics.isEmpty {
                if metrics.count > 1 {
                    Picker("Metric", selection: $selection) {
                        ForEach(metrics, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
                Text(description(metric)).font(.subheadline)
                Chart(points) { point in
                    LineMark(x: .value("Date", point.date), y: .value(metric.rawValue, point.value))
                    PointMark(x: .value("Date", point.date), y: .value(metric.rawValue, point.value))
                }
                .foregroundStyle(.teal)
                .frame(height: 145)
                .chartYAxis { AxisMarks(position: .leading) }
                Text("Best in range  \(best.value.formatted(.number.precision(.fractionLength(0...2))))  ·  \(best.date.formatted(date: .abbreviated, time: .omitted))")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.teal)
                Text("Warm-ups excluded.").font(.caption).foregroundStyle(.secondary)
            } else {
                Text("No working sets in this period.").foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6)
        .onChange(of: metrics, initial: true) { _, updated in
            if !updated.contains(selection), let first = updated.first { selection = first }
        }
    }

    private func availableMetrics(_ sets: [LoggedSet]) -> [Metric] {
        var result: [Metric] = []
        if sets.contains(where: { $0.reps > 0 }) {
            result.append(.reps)
            if series.kind != .bodyweight && series.kind != nil && sets.contains(where: { $0.fullReps > 0 }) {
                result.append(.load)
            }
            if series.kind == .total { result.append(.volume) }
        }
        if sets.contains(where: { $0.seconds != nil }) { result.append(.time) }
        if sets.contains(where: { $0.metres != nil }) { result.append(.distance) }
        return result
    }
}

private struct WorkoutDetail: View {
    let coordinator: WorkoutSessionCoordinator
    let id: UUID
    @State private var editing: LoggedSet?
    @State private var deleting: LoggedSet?
    @State private var editingName = false
    @State private var name = ""
    @State private var notes = ""
    @State private var exerciseIndex: Int?
    @State private var errorMessage: String?

    var body: some View {
        if let record = coordinator.completedWorkouts.first(where: { $0.id == id }) {
            List {
                Section {
                    Button { rename(record, index: nil) } label: {
                        Label(record.title, systemImage: "pencil")
                    }
                    LabeledContent("Started", value: record.startedAt.formatted(date: .abbreviated, time: .shortened))
                    LabeledContent("Active time", value: elapsedText(record.activeDurationSeconds))
                    if record.averageBPM > 0 {
                        LabeledContent("Average heart rate", value: "\(record.averageBPM) bpm")
                        LabeledContent("Heart rate range", value: "\(record.minBPM)–\(record.maxBPM) bpm")
                    }
                }
                ForEach(record.exercises.indices, id: \.self) { index in
                    let exercise = record.exercises[index]
                    Section {
                        Button { rename(record, index: index) } label: {
                            Label(exercise.title, systemImage: "pencil")
                        }
                        if let notes = exercise.notes, !notes.isEmpty {
                            Text(notes).font(.subheadline).foregroundStyle(.secondary)
                        }
                        ForEach(record.loggedSets.filter { $0.exerciseIndex == index }) { set in
                            setRow(set)
                        }
                    }
                }
            }
            .navigationTitle(record.kind.displayName)
            .navigationBarTitleDisplayMode(.inline)
            .tint(.teal)
            .sheet(item: $editing) { set in
                SetEditorView(set: set, unit: coordinator.preferences.weightUnit) { updated in
                    var edited = record
                    guard let index = edited.loggedSets.firstIndex(where: { $0.id == updated.id }) else {
                        throw CoachError("This set is no longer available.")
                    }
                    edited.loggedSets[index] = updated
                    try coordinator.saveEditedWorkout(edited)
                }
            }
            .alert(exerciseIndex == nil ? "Rename workout" : "Edit exercise", isPresented: $editingName) {
                TextField("Name", text: $name)
                if exerciseIndex != nil {
                    TextField("Exercise notes", text: $notes)
                }
                Button("Cancel", role: .cancel) {}
                Button("Save") {
                    var edited = record
                    if let exerciseIndex {
                        edited.exercises[exerciseIndex].title = name
                        edited.exercises[exerciseIndex].notes = notes.isEmpty ? nil : notes
                    } else {
                        edited.title = name
                    }
                    save(edited)
                }
            }
            .alert("Delete this set?", isPresented: .presenting($deleting), presenting: deleting) { item in
                Button("Delete", role: .destructive) {
                    var edited = record
                    edited.loggedSets.removeAll { $0.id == item.id }
                    save(edited)
                }
                Button("Cancel", role: .cancel) {}
            } message: { item in
                Text(item.display(unit: coordinator.preferences.weightUnit))
            }
            .historyError($errorMessage)
        } else {
            ContentUnavailableView("Workout unavailable", systemImage: "calendar")
        }
    }

    private func setRow(_ set: LoggedSet) -> some View {
        Button { editing = set } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("\(set.setIndex + 1)").foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 4) {
                    Text(set.display(unit: coordinator.preferences.weightUnit)).foregroundStyle(.primary)
                    if let note = set.note { Text(note).font(.caption).foregroundStyle(.secondary) }
                    if let method = set.method { Text(method.title).font(.caption).foregroundStyle(.teal) }
                }
                Spacer()
                Image(systemName: "pencil").font(.caption).foregroundStyle(.secondary)
            }
            .monospacedDigit()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .swipeActions {
            Button("Delete", systemImage: "trash", role: .destructive) { deleting = set }
        }
    }

    private func rename(_ record: CompletedWorkoutRecord, index: Int?) {
        exerciseIndex = index
        name = index.map { record.exercises[$0].title } ?? record.title
        notes = index.flatMap { record.exercises[$0].notes } ?? ""
        editingName = true
    }

    private func save(_ record: CompletedWorkoutRecord) {
        do { try coordinator.saveEditedWorkout(record) }
        catch { errorMessage = error.localizedDescription }
    }
}

extension SetMethod {
    var title: String {
        switch self {
        case .drop: return "Drop set"
        case .restPause: return "Rest-pause"
        case .unilateral: return "Unilateral"
        case .superset: return "Superset"
        case .giant: return "Giant set"
        }
    }
}

struct SetEditorView: View {
    @Environment(\.dismiss) private var dismiss
    private let unit: WeightUnit
    private let adding: Bool
    private let onSave: (LoggedSet) throws -> Void
    @State private var draft: LoggedSet
    @State private var values: [Field: String]
    @State private var errorMessage: String?

    private enum Field: String {
        case weight = "Weight", reps = "Total reps", partial = "Partial reps", assisted = "Assisted reps"
        case rir = "Reps in reserve", rpe = "RPE", seconds = "Seconds", metres = "Metres", note = "Notes"
    }

    init(set: LoggedSet, unit: WeightUnit, adding: Bool = false, onSave: @escaping (LoggedSet) throws -> Void) {
        self.unit = unit
        self.adding = adding
        self.onSave = onSave
        _draft = State(initialValue: set)
        _values = State(initialValue: [
            .weight: Self.initialWeight(set, unit),
            .reps: String(set.reps),
            .partial: set.partials.map(String.init) ?? "",
            .assisted: set.assisted.map(String.init) ?? "",
            .rir: set.rir.map(String.init) ?? "",
            .rpe: set.rpe.map { String($0) } ?? "",
            .seconds: set.seconds.map(String.init) ?? "",
            .metres: set.metres.map { String($0) } ?? "",
            .note: set.note ?? ""
        ])
    }

    private static func initialWeight(_ set: LoggedSet, _ unit: WeightUnit) -> String {
        let number = set.loadKind == .stack ? set.weightKg : unit.fromKg(set.weightKg)
        return number.formatted(.number.grouping(.never).precision(.fractionLength(0...3)))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(draft.exerciseTitle) {
                    Picker("Set type", selection: $draft.type) {
                        Text("Working").tag(SetType.normal)
                        Text("Warm-up").tag(SetType.warmup)
                        Text("Failure").tag(SetType.failure)
                        Text("Drop set").tag(SetType.dropset)
                    }
                    Picker("Load", selection: $draft.loadKind) {
                        Text("Unspecified").tag(LoadKind?.none)
                        ForEach(LoadKind.allCases, id: \.self) { Text($0.label).tag(Optional($0)) }
                    }
                    if draft.loadKind != .bodyweight {
                        entry(.weight, label: draft.loadKind == .stack ? "Stack marking" : "Weight (\(unit.symbol))")
                    }
                    entry(.reps)
                    Picker("Side", selection: $draft.side) {
                        Text("Both / unspecified").tag(Side?.none)
                        Text("Left").tag(Optional(Side.left))
                        Text("Right").tag(Optional(Side.right))
                    }
                    if let method = draft.method {
                        LabeledContent("Method", value: method.title)
                    }
                }
                Section {
                    entry(.partial)
                    entry(.assisted)
                } footer: {
                    Text("Include partial and assisted reps in the total.")
                }
                Section("Effort and duration") {
                    entry(.rir)
                    entry(.rpe)
                    entry(.seconds)
                    entry(.metres)
                }
                Section("Notes") {
                    TextField("Technique or other details", text: text(.note), axis: .vertical)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(adding ? "Add set" : "Edit set")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", action: save) }
            }
            .historyError($errorMessage)
        }
        .tint(.teal)
    }

    private func text(_ field: Field) -> Binding<String> {
        Binding(get: { values[field] ?? "" }, set: { values[field] = $0 })
    }

    private func entry(_ field: Field, label: String? = nil) -> some View {
        LabeledContent(label ?? field.rawValue) {
            TextField("—", text: text(field))
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .keyboardType([Field.weight, .rpe, .metres].contains(field) ? .decimalPad : .numberPad)
                .accessibilityLabel(label ?? field.rawValue)
        }
    }

    /// Parse on save so partial or invalid keyboard input cannot silently preserve an old value.
    private func number<T: LosslessStringConvertible>(_ field: Field) throws -> T? {
        guard let raw = values[field], !raw.isEmpty else { return nil }
        guard let result = T(raw.replacingOccurrences(of: ",", with: ".")) else {
            throw CoachError("Check \(field.rawValue.lowercased()).")
        }
        return result
    }

    private func save() {
        do {
            var edited = draft
            if draft.loadKind == .bodyweight {
                edited.weightKg = 0
            } else if values[.weight] != Self.initialWeight(draft, unit) {
                guard let weight: Double = try number(.weight) else { throw CoachError("Enter a weight.") }
                edited.weightKg = draft.loadKind == .stack ? weight : unit.toKg(weight)
            }
            edited.reps = try number(.reps) ?? 0
            edited.partials = try number(.partial)
            edited.assisted = try number(.assisted)
            edited.seconds = try number(.seconds)
            edited.metres = try number(.metres)
            edited.rir = try number(.rir)
            edited.rpe = try number(.rpe)
            let note = values[.note, default: ""].trimmingCharacters(in: .whitespacesAndNewlines)
            edited.note = note.isEmpty ? nil : note
            try edited.validate()
            try onSave(edited)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct WorkoutExport: FileDocument {
    static let readableContentTypes: [UTType] = [.json]
    let records: [CompletedWorkoutRecord]

    init(records: [CompletedWorkoutRecord]) { self.records = records }
    init(configuration: ReadConfiguration) throws { throw CocoaError(.fileReadUnsupportedScheme) }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let portable = records.map { record in
            var copy = record
            copy.syncState = .notApplicable
            return copy
        }
        return FileWrapper(regularFileWithContents: try encoder.encode(portable))
    }
}

private extension Binding where Value == Bool {
    static func presenting<T>(_ item: Binding<T?>) -> Self {
        Binding<Bool>(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }
}

private extension View {
    func historyError(_ error: Binding<String?>) -> some View {
        alert("Couldn’t save", isPresented: .presenting(error)) {
            Button("OK", role: .cancel) {}
        } message: { Text(error.wrappedValue ?? "") }
    }
}

