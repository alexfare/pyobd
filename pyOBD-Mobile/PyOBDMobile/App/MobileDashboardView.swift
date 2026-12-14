import SwiftUI

private enum MobileGaugeStyle: String, Codable, CaseIterable, Identifiable {
    case digital = "Digital"
    case dial = "Dial"

    var id: Self { self }
}

private struct MobileGauge: Codable, Identifiable {
    var id = UUID()
    var pid: StandardPID
    var title = ""
    var style: MobileGaugeStyle
    var minimum: Double
    var maximum: Double

    init(pid: StandardPID, style: MobileGaugeStyle = .digital) {
        self.pid = pid
        self.style = style
        minimum = pid.dashboardScale.lowerBound
        maximum = pid.dashboardScale.upperBound
    }

    var displayTitle: String { title.isEmpty ? pid.dashboardTitle : title }
}

private struct MobileDashboard: Codable, Identifiable {
    var id = UUID()
    var name: String
    var gauges: [MobileGauge] = []
}

private struct MobileDashboardLibrary: Codable {
    private static let storageKey = "mobileDashboard.library.v1"

    var dashboards: [MobileDashboard]
    var selectedID: UUID

    var selected: MobileDashboard { dashboards.first { $0.id == selectedID } ?? dashboards[0] }

    static func load() -> Self {
        if let data = UserDefaults.standard.data(forKey: storageKey),
           let library = try? JSONDecoder().decode(Self.self, from: data),
           !library.dashboards.isEmpty {
            return library
        }

        let starter = MobileDashboard(name: "Daily Driving", gauges: [
            MobileGauge(pid: .engineRPM, style: .dial),
            MobileGauge(pid: .vehicleSpeed),
            MobileGauge(pid: .coolantTemperature),
            MobileGauge(pid: .controlModuleVoltage),
        ])
        return Self(dashboards: [starter], selectedID: starter.id)
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        UserDefaults.standard.set(data, forKey: Self.storageKey)
    }
}

@MainActor
private final class MobileDashboardStore: ObservableObject {
    @Published var library = MobileDashboardLibrary.load()
}

struct MobileDashboardView: View {
    private struct EditRequest: Identifiable {
        let dashboard: MobileDashboard
        let isNew: Bool
        var id: UUID { dashboard.id }
    }

    @EnvironmentObject private var connection: ConnectionManager
    @Environment(\.dynamicTypeSize) private var dynamicType
    @StateObject private var store = MobileDashboardStore()
    @State private var editRequest: EditRequest?

    private var library: MobileDashboardLibrary { store.library }
    private var selected: MobileDashboard { library.selected }
    private var dashboardPIDs: Set<Int> { Set(selected.gauges.map { $0.pid.number }) }
    private var columns: [GridItem] {
        dynamicType.isAccessibilitySize
            ? [GridItem(.flexible())]
            : [GridItem(.adaptive(minimum: 140), spacing: 10, alignment: .top)]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    Text("Dashboard").font(.headline)
                    Spacer()
                    dashboardControls
                }
                VStack(alignment: .leading) {
                    Text("Dashboard").font(.headline)
                    dashboardControls
                }
            }

            if selected.gauges.isEmpty {
                Button {
                    editRequest = EditRequest(dashboard: selected, isNew: false)
                } label: {
                    Label("Add your first gauge", systemImage: "plus.circle")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
                }
                .buttonStyle(.plain)
            } else {
                let readings = Dictionary(connection.liveReadings.map { ($0.pid, $0) }, uniquingKeysWith: { _, latest in latest })
                let supported = Set(connection.supportedPIDs.map(\.number))
                LazyVGrid(columns: columns, alignment: .leading, spacing: 10) {
                    ForEach(selected.gauges) { gauge in
                        let connected = connection.state == .connected
                        let unavailable = connected && !supported.isEmpty && !supported.contains(gauge.pid.number)
                        MobileGaugeTile(
                            gauge: gauge,
                            reading: connected && !unavailable ? readings[gauge.pid] : nil,
                            unavailable: unavailable
                        )
                    }
                }
            }
        }
        .onChange(of: dashboardPIDs, initial: true) { _, pids in
            connection.setDashboardPIDs(pids)
        }
        .sheet(item: $editRequest) { request in
            MobileDashboardEditor(
                dashboard: request.dashboard,
                isNew: request.isNew,
                canDelete: library.dashboards.count > 1,
                onSave: save,
                onDelete: delete
            )
        }
    }

    private var dashboardControls: some View {
        HStack(spacing: 12) {
            Menu {
                ForEach(library.dashboards) { dashboard in
                    Button {
                        store.library.selectedID = dashboard.id
                        library.save()
                    } label: {
                        if dashboard.id == selected.id {
                            Label(dashboard.name, systemImage: "checkmark")
                        } else {
                            Text(dashboard.name)
                        }
                    }
                }
                Divider()
                Button("New dashboard", systemImage: "plus") {
                    editRequest = EditRequest(dashboard: MobileDashboard(name: ""), isNew: true)
                }
            } label: {
                Label(selected.name, systemImage: "chevron.down")
                    .lineLimit(1)
            }
            .accessibilityLabel("Select dashboard")
            .accessibilityValue(selected.name)

            Button("Edit") {
                editRequest = EditRequest(dashboard: selected, isNew: false)
            }
            .accessibilityLabel("Edit dashboard")
        }
        .font(.subheadline.weight(.semibold))
    }

    private func save(_ dashboard: MobileDashboard) {
        var library = store.library
        if let index = library.dashboards.firstIndex(where: { $0.id == dashboard.id }) {
            library.dashboards[index] = dashboard
        } else {
            library.dashboards.append(dashboard)
        }
        library.selectedID = dashboard.id
        library.save()
        store.library = library
    }

    private func delete(_ id: UUID) {
        var library = store.library
        guard library.dashboards.count > 1 else { return }
        library.dashboards.removeAll { $0.id == id }
        if library.selectedID == id {
            library.selectedID = library.dashboards[0].id
        }
        library.save()
        store.library = library
    }
}

private struct MobileGaugeTile: View {
    let gauge: MobileGauge
    let reading: PIDReading?
    let unavailable: Bool

    private var position: Double? {
        guard let reading,
              gauge.minimum.isFinite, gauge.maximum.isFinite, gauge.maximum > gauge.minimum else { return nil }
        return min(1, max(0, (reading.value - gauge.minimum) / (gauge.maximum - gauge.minimum)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(gauge.displayTitle)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)

            if gauge.style == .dial {
                ZStack {
                    Circle().trim(from: 0, to: 0.75)
                        .stroke(Color.secondary.opacity(0.25), style: StrokeStyle(lineWidth: 6, lineCap: .round))
                        .rotationEffect(.degrees(135))
                    if let position, position > 0 {
                        Circle().trim(from: 0, to: position * 0.75)
                            .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                            .rotationEffect(.degrees(135))
                    }
                }
                .frame(width: 52, height: 52)
                .frame(maxWidth: .infinity)
                .accessibilityHidden(true)
            }

            Text(reading?.formattedValue ?? "—")
                .font(gauge.style == .dial ? .title3.weight(.semibold) : .title2.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.65)

            if unavailable {
                Text("Not supported").font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 115, alignment: .topLeading)
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(gauge.displayTitle)
        .accessibilityValue(unavailable ? "Not supported" : reading?.formattedValue ?? "No reading")
    }
}

private struct MobileDashboardEditor: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var connection: ConnectionManager
    @State private var draft: MobileDashboard
    @State private var confirmingDelete = false
    let isNew: Bool
    let canDelete: Bool
    let onSave: (MobileDashboard) -> Void
    let onDelete: (UUID) -> Void

    init(
        dashboard: MobileDashboard, isNew: Bool, canDelete: Bool,
        onSave: @escaping (MobileDashboard) -> Void, onDelete: @escaping (UUID) -> Void
    ) {
        _draft = State(initialValue: dashboard)
        self.isNew = isNew
        self.canDelete = canDelete
        self.onSave = onSave
        self.onDelete = onDelete
    }

    private var name: String { draft.name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            List {
                Section("Name") {
                    TextField("Dashboard name", text: $draft.name)
                }
                Section {
                    ForEach(draft.gauges) { gauge in
                        NavigationLink {
                            MobileGaugeEditor(gauge: gauge, adding: false) { updated in
                                if let index = draft.gauges.firstIndex(where: { $0.id == updated.id }) {
                                    draft.gauges[index] = updated
                                }
                            }
                        } label: {
                            VStack(alignment: .leading) {
                                Text(gauge.displayTitle)
                                Text(gauge.style.rawValue).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .onMove { draft.gauges.move(fromOffsets: $0, toOffset: $1) }
                    .onDelete { draft.gauges.remove(atOffsets: $0) }
                    NavigationLink {
                        MobileGaugeEditor(gauge: MobileGauge(pid: starterPID), adding: true) {
                            draft.gauges.append($0)
                        }
                    } label: {
                        Label("Add gauge", systemImage: "plus.circle")
                    }
                } header: {
                    Text("Gauges")
                } footer: {
                    if !draft.gauges.isEmpty {
                        Text("Tap Edit to reorder or remove gauges.")
                    }
                }
                if !isNew && canDelete {
                    Section {
                        Button("Delete dashboard", role: .destructive) { confirmingDelete = true }
                    }
                }
            }
            .navigationTitle(isNew ? "New Dashboard" : "Edit Dashboard")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Save") {
                        draft.name = name
                        onSave(draft)
                        dismiss()
                    }
                    .disabled(name.isEmpty)
                }
                ToolbarItem(placement: .bottomBar) {
                    EditButton()
                        .accessibilityHint("Reorder or remove dashboard gauges")
                }
            }
            .confirmationDialog("Delete this dashboard?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("Delete dashboard", role: .destructive) {
                    onDelete(draft.id)
                    dismiss()
                }
            }
        }
    }

    private var starterPID: StandardPID {
        let supported = Set(connection.supportedPIDs.map(\.number))
        if supported.isEmpty || supported.contains(StandardPID.engineRPM.number) { return .engineRPM }
        return StandardPID.allCases.first { supported.contains($0.number) } ?? .engineRPM
    }
}

private struct MobileGaugeEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @EnvironmentObject private var connection: ConnectionManager
    @State private var draft: MobileGauge
    @State private var minimum = ""
    @State private var maximum = ""
    @State private var loadedRange = false
    let adding: Bool
    let onSave: (MobileGauge) -> Void

    init(gauge: MobileGauge, adding: Bool, onSave: @escaping (MobileGauge) -> Void) {
        _draft = State(initialValue: gauge)
        self.adding = adding
        self.onSave = onSave
    }

    private var range: ClosedRange<Double>? {
        let separator = locale.decimalSeparator ?? "."
        func number(_ text: String) -> Double? {
            Double(text.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: separator, with: "."))
        }
        guard let lower = number(minimum), let upper = number(maximum),
              lower.isFinite, upper.isFinite, lower < upper, (upper - lower).isFinite else { return nil }
        return lower...upper
    }

    private var unit: String {
        connection.liveReadings.first { $0.pid == draft.pid }?.unit ?? ""
    }

    var body: some View {
        Form {
            Section("Gauge") {
                NavigationLink {
                    MobileDashboardSensorPicker(selection: $draft.pid)
                } label: {
                    LabeledContent("Sensor", value: draft.pid.dashboardTitle)
                }
                TextField("Custom label (optional)", text: $draft.title)
                Picker("Display", selection: $draft.style) {
                    ForEach(MobileGaugeStyle.allCases) { style in
                        Text(style.rawValue).tag(style)
                    }
                }
                .pickerStyle(.segmented)
            }
            if draft.style == .dial {
                Section {
                    LabeledContent("Minimum") {
                        TextField("Minimum", text: $minimum)
                            .keyboardType(.numbersAndPunctuation)
                            .multilineTextAlignment(.trailing)
                            .accessibilityLabel("Dial minimum")
                    }
                    LabeledContent("Maximum") {
                        TextField("Maximum", text: $maximum)
                            .keyboardType(.numbersAndPunctuation)
                            .multilineTextAlignment(.trailing)
                            .accessibilityLabel("Dial maximum")
                    }
                    Button("Reset display range") { setRange(draft.pid.dashboardScale) }
                } header: {
                    Text(unit.isEmpty ? "Dial range" : "Dial range (\(unit))")
                } footer: {
                    Text(range == nil ? "Enter a maximum greater than the minimum."
                        : "This range sets the dial scale. It does not change the vehicle reading.")
                }
            }
        }
        .navigationTitle(adding ? "Add Gauge" : "Edit Gauge")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(adding ? "Add" : "Done") {
                    draft.title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let range {
                        draft.minimum = range.lowerBound
                        draft.maximum = range.upperBound
                    }
                    onSave(draft)
                    dismiss()
                }
                .disabled(draft.style == .dial && range == nil)
            }
        }
        .onAppear {
            if !loadedRange {
                let valid = draft.minimum.isFinite && draft.maximum.isFinite && draft.minimum < draft.maximum
                setRange(valid ? draft.minimum...draft.maximum : draft.pid.dashboardScale)
                loadedRange = true
            }
        }
        .onChange(of: draft.pid) { _, pid in setRange(pid.dashboardScale) }
    }

    private func setRange(_ range: ClosedRange<Double>) {
        let format = FloatingPointFormatStyle<Double>.number.grouping(.never).locale(locale)
        minimum = range.lowerBound.formatted(format)
        maximum = range.upperBound.formatted(format)
    }
}

private struct MobileDashboardSensorPicker: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var connection: ConnectionManager
    @Binding var selection: StandardPID
    @State private var search = ""

    private var sensors: [StandardPID] {
        let supported = Set(connection.supportedPIDs.map(\.number))
        return StandardPID.allCases.filter { pid in
            (supported.isEmpty || supported.contains(pid.number) || pid == selection)
                && (search.isEmpty || pid.name.localizedCaseInsensitiveContains(search)
                    || pid.dashboardTitle.localizedCaseInsensitiveContains(search)
                    || pid.rawValue.localizedCaseInsensitiveContains(search))
        }
        .sorted { $0.dashboardTitle.localizedStandardCompare($1.dashboardTitle) == .orderedAscending }
    }

    var body: some View {
        List(sensors) { pid in
            Button {
                selection = pid
                dismiss()
            } label: {
                HStack {
                    VStack(alignment: .leading) {
                        Text(pid.name).foregroundStyle(.primary)
                        Text(pid.rawValue).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if pid == selection { Image(systemName: "checkmark") }
                }
            }
        }
        .navigationTitle("Select Sensor")
        .searchable(text: $search, prompt: "Search sensors or PIDs")
        .overlay {
            if sensors.isEmpty {
                ContentUnavailableView.search(text: search)
            }
        }
    }
}

private extension StandardPID {
    var dashboardTitle: String {
        switch self {
        case .engineRPM: "Engine RPM"
        case .vehicleSpeed: "Speed"
        case .coolantTemperature: "Coolant Temp"
        case .controlModuleVoltage: "Voltage"
        case .engineLoad: "Engine Load"
        case .intakeTemperature: "Intake Air Temp"
        case .engineOilTemperature: "Oil Temp"
        default: name
        }
    }

    var dashboardScale: ClosedRange<Double> {
        switch self {
        case .engineRPM: 0...8_000
        case .vehicleSpeed: 0...200
        case .coolantTemperature, .engineOilTemperature: 0...150
        case .intakeTemperature, .ambientTemperature: -40...100
        case .catalystTemperature: 0...1_200
        case .controlModuleVoltage: 0...18
        case .shortFuelTrimBank1, .longFuelTrimBank1, .shortFuelTrimBank2, .longFuelTrimBank2: -30...30
        case .timingAdvance, .fuelInjectionTiming: -40...60
        case .fuelPressure: 0...765
        case .intakeManifoldPressure, .barometricPressure: 0...255
        case .massAirFlow: 0...300
        case .engineRunTime: 0...3_600
        case .distanceWithMIL, .distanceSinceClear: 0...1_000
        case .warmupsSinceClear: 0...255
        default: 0...100
        }
    }
}
