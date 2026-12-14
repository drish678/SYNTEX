import SwiftUI
import Charts
import PhotosUI
import HealthKit

@main
struct SyntexiOSApp: App {
    @StateObject private var store = SyntexStore()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
        }
    }
}

// MARK: - Models

struct UserProfile: Codable, Equatable {
    var name = ""
    var age = ""
    var gender = ""
    var diagnosis: [String] = []
    var environment = ""
    var triggers: [String] = []
    var fatigueFrequency = 5
    var dismissed = false
    var completedAt = Date()
}

enum PixelAvatarType: String, Codable, CaseIterable {
    case girl, boy, cat, dog, dragon, flower, photo
    var label: String { rawValue.capitalized }
}

struct AvatarConfig: Codable, Equatable {
    var type: PixelAvatarType = .girl
    var photoData: Data? = nil
}

enum Priority: String, Codable, CaseIterable, Identifiable {
    case low
    case medium
    case high

    var id: String { rawValue }
    var label: String { rawValue.capitalized }

    var loadWeight: Double {
        switch self {
        case .low: return 25
        case .medium: return 55
        case .high: return 85
        }
    }
}

struct SyntexTask: Codable, Identifiable, Equatable {
    var id = UUID()
    var title: String
    var description: String
    var complexity: Priority
    var urgency: Priority
    var estimatedMinutes: Int
    var completed = false
    var createdAt = Date()
}

enum Relationship: String, Codable, CaseIterable, Identifiable {
    case caregiver = "Caregiver"
    case family = "Family"
    case friend = "Friend"
    case therapist = "Therapist"
    case other = "Other"

    var id: String { rawValue }
}

struct CircleMember: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var relationship: Relationship
    var phone: String
    var biometricPermission: Bool
    var isOnline = false
    var sensoryLoad = 35.0
    var cognitiveLoad = 35.0
    var heartRate: Double?
    var currentLocation: String?
    var lastSeen = "just added"
    var canReceiveAlerts: Bool

    var avatar: String {
        String(name.prefix(2)).uppercased()
    }

    var isDesignatedCaregiver: Bool {
        relationship == .caregiver || relationship == .therapist
    }
}

struct CircleGroup: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var symbol: String
    var members: [CircleMember] = []
}

struct AlertItem: Codable, Identifiable, Equatable {
    var id = UUID()
    var memberId: UUID
    var memberName: String
    var reason: String
    var createdAt = Date()
}

struct AppSettings: Codable, Equatable {
    var biometricEnabled = true
    var notificationsEnabled = true
    var autoFilterEnabled = false
    var crisisDetectionEnabled = true
    var sensitivityLevel = 60.0
    var healthKitAuthorized = false
    var reduceNotificationSounds = false
    var extraDimEnabled = false
    var dndSync = false
    var pauseMonitoring = false
}

struct CheckIn: Codable, Identifiable, Equatable {
    var id = UUID()
    var timestamp = Date()
    var sensoryLoad: Double
    var mentalLoad: Double
    var cognitiveReservoir: Double
    var timeToOverload: Double?
    var heartRate: Double?
    var screenBrightness: Double?
    var screenTime: Double?

    var cognitiveLoad: Double {
        min(100, mentalLoad * 0.55 + sensoryLoad * 0.45)
    }
}

struct SyntexData: Codable, Equatable {
    var profile: UserProfile?
    var avatar: AvatarConfig?
    var tasks: [SyntexTask]
    var circles: [CircleGroup]
    var alerts: [AlertItem]
    var settings: AppSettings
    var location: String
    var checkIns: [CheckIn]

    static let empty = SyntexData(
        profile: nil,
        avatar: AvatarConfig(),
        tasks: [],
        circles: [
            CircleGroup(name: "Care Team", symbol: "person.2.fill"),
            CircleGroup(name: "Family", symbol: "house.fill")
        ],
        alerts: [],
        settings: AppSettings(),
        location: "Not set",
        checkIns: []
    )
}

// MARK: - Store

final class SyntexStore: ObservableObject {
    @Published var data: SyntexData {
        didSet { save() }
    }
    @Published var liveHeartRate: Double? = nil  // actual bpm from HealthKit

    private let healthStore = HKHealthStore()
    private var heartRateObserver: HKObserverQuery?

    static var isHealthKitAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    // Normalized to 0–100 for use in sensory load calculation (40 bpm → 0, 180 bpm → 100)
    var liveHeartRateNormalized: Double? {
        liveHeartRate.map { bpm in min(100, max(0, (bpm - 40) / 140 * 100)) }
    }

    init() {
        self.data = Self.load()
        if data.checkIns.isEmpty {
            seedCheckIns()
        }
        if data.settings.healthKitAuthorized {
            startHeartRateObserver()
        }
    }

    func requestHealthKitAuthorization() {
        guard HKHealthStore.isHealthDataAvailable(),
              let heartRateType = HKQuantityType.quantityType(forIdentifier: .heartRate) else { return }
        healthStore.requestAuthorization(toShare: nil, read: [heartRateType]) { [weak self] granted, _ in
            DispatchQueue.main.async {
                self?.data.settings.healthKitAuthorized = granted
                if granted { self?.startHeartRateObserver() }
            }
        }
    }

    private func startHeartRateObserver() {
        guard let heartRateType = HKQuantityType.quantityType(forIdentifier: .heartRate) else { return }
        let observer = HKObserverQuery(sampleType: heartRateType, predicate: nil) { [weak self] _, _, _ in
            self?.fetchLatestHeartRate()
        }
        heartRateObserver = observer
        healthStore.execute(observer)
        fetchLatestHeartRate()
    }

    private func fetchLatestHeartRate() {
        guard let heartRateType = HKQuantityType.quantityType(forIdentifier: .heartRate) else { return }
        let sort = NSSortDescriptor(key: HKSampleSortIdentifierEndDate, ascending: false)
        let query = HKSampleQuery(sampleType: heartRateType, predicate: nil, limit: 1, sortDescriptors: [sort]) { [weak self] _, samples, _ in
            guard let sample = samples?.first as? HKQuantitySample else { return }
            let bpm = sample.quantity.doubleValue(for: HKUnit(from: "count/min"))
            DispatchQueue.main.async { self?.liveHeartRate = bpm }
        }
        healthStore.execute(query)
    }

    var sensoryLoad: Double {
        data.checkIns.last?.sensoryLoad ?? 38
    }

    var mentalLoad: Double {
        data.checkIns.last?.mentalLoad ?? calculatedMentalLoad
    }

    var cognitiveLoad: Double {
        data.checkIns.last?.cognitiveLoad ?? calculatedCognitiveLoad(sensoryLoad: sensoryLoad, mentalLoad: mentalLoad)
    }

    var cognitiveReservoir: Double {
        data.checkIns.last?.cognitiveReservoir ?? 64
    }

    var timeToOverload: Double? {
        data.checkIns.last?.timeToOverload
    }

    var activeTasks: [SyntexTask] {
        data.tasks.filter { !$0.completed }
    }

    var completedTasks: [SyntexTask] {
        data.tasks.filter(\.completed)
    }

    var calculatedMentalLoad: Double {
        guard !activeTasks.isEmpty else { return 20 }
        let totalLoad = activeTasks.map(taskMentalLoad).reduce(0, +)
        return min(100, totalLoad / Double(activeTasks.count))
    }

    func taskMentalLoad(_ task: SyntexTask) -> Double {
        let durationLoad = min(100, Double(task.estimatedMinutes) / 120 * 100)
        return min(100, task.complexity.loadWeight * 0.65 + durationLoad * 0.35)
    }

    func calculatedSensoryLoad(heartRate: Double, screenBrightness: Double, screenTime: Double) -> Double {
        min(100, heartRate * 0.45 + screenBrightness * 0.30 + screenTime * 0.25)
    }

    func calculatedCognitiveLoad(sensoryLoad: Double, mentalLoad: Double) -> Double {
        min(100, mentalLoad * 0.55 + sensoryLoad * 0.45)
    }

    func saveProfile(_ profile: UserProfile) {
        var copy = profile
        copy.completedAt = Date()
        data.profile = copy
    }

    func addTask(title: String, description: String, complexity: Priority, urgency: Priority, estimatedMinutes: Int) {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return }
        data.tasks.insert(
            SyntexTask(
                title: trimmedTitle,
                description: description.trimmingCharacters(in: .whitespacesAndNewlines),
                complexity: complexity,
                urgency: urgency,
                estimatedMinutes: estimatedMinutes
            ),
            at: 0
        )
    }

    func toggleTask(_ task: SyntexTask) {
        guard let index = data.tasks.firstIndex(where: { $0.id == task.id }) else { return }
        data.tasks[index].completed.toggle()
    }

    func deleteTasks(at offsets: IndexSet) {
        data.tasks.remove(atOffsets: offsets)
    }

    func addCircle(name: String, symbol: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        data.circles.append(CircleGroup(name: trimmed, symbol: symbol))
    }

    func addMember(to circle: CircleGroup, name: String, relationship: Relationship, phone: String, biometricPermission: Bool) {
        guard let index = data.circles.firstIndex(where: { $0.id == circle.id }) else { return }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return }
        let trimmedPhone = phone.trimmingCharacters(in: .whitespacesAndNewlines)
        data.circles[index].members.append(
            CircleMember(
                name: trimmedName,
                relationship: relationship,
                phone: trimmedPhone,
                biometricPermission: biometricPermission,
                heartRate: biometricPermission ? 70 : nil,
                canReceiveAlerts: !trimmedPhone.isEmpty
            )
        )
    }

    func sendAlert(to member: CircleMember, reason: String) {
        data.alerts.insert(AlertItem(memberId: member.id, memberName: member.name, reason: reason), at: 0)
    }

    func addCheckIn(heartRate: Double, screenBrightness: Double, screenTime: Double, cognitiveReservoir: Double) {
        let sensoryLoad = calculatedSensoryLoad(
            heartRate: heartRate,
            screenBrightness: screenBrightness,
            screenTime: screenTime
        )
        let mentalLoad = calculatedMentalLoad
        let cognitiveLoad = calculatedCognitiveLoad(sensoryLoad: sensoryLoad, mentalLoad: mentalLoad)
        let overloadRisk = cognitiveLoad - cognitiveReservoir
        let minutes = overloadRisk > 0 ? max(5, 45 - overloadRisk) : nil
        data.checkIns.append(
            CheckIn(
                sensoryLoad: sensoryLoad,
                mentalLoad: mentalLoad,
                cognitiveReservoir: cognitiveReservoir,
                timeToOverload: minutes,
                heartRate: heartRate,
                screenBrightness: screenBrightness,
                screenTime: screenTime
            )
        )
        trimCheckIns()
    }

    func wipeData() {
        data = .empty
        seedCheckIns()
    }

    private static var fileURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("syntex-data.json")
    }

    private static func load() -> SyntexData {
        do {
            let rawData = try Data(contentsOf: fileURL)
            return try JSONDecoder.syntex.decode(SyntexData.self, from: rawData)
        } catch {
            return .empty
        }
    }

    private func save() {
        do {
            let encoded = try JSONEncoder.syntex.encode(data)
            try encoded.write(to: Self.fileURL, options: [.atomic])
        } catch {
            assertionFailure("Could not save Syntex data: \(error)")
        }
    }

    private func seedCheckIns() {
        let day: TimeInterval = 24 * 60 * 60
        data.checkIns = [
            CheckIn(timestamp: Date().addingTimeInterval(-6 * day), sensoryLoad: 28, mentalLoad: 35, cognitiveReservoir: 78, timeToOverload: nil, heartRate: 22, screenBrightness: 30, screenTime: 25),
            CheckIn(timestamp: Date().addingTimeInterval(-6 * day + 3600), sensoryLoad: 35, mentalLoad: 38, cognitiveReservoir: 74, timeToOverload: nil, heartRate: 30, screenBrightness: 38, screenTime: 30),
            CheckIn(timestamp: Date().addingTimeInterval(-5 * day), sensoryLoad: 42, mentalLoad: 44, cognitiveReservoir: 68, timeToOverload: nil, heartRate: 38, screenBrightness: 45, screenTime: 40),
            CheckIn(timestamp: Date().addingTimeInterval(-4 * day), sensoryLoad: 55, mentalLoad: 52, cognitiveReservoir: 60, timeToOverload: nil, heartRate: 52, screenBrightness: 58, screenTime: 52),
            CheckIn(timestamp: Date().addingTimeInterval(-4 * day + 3600), sensoryLoad: 62, mentalLoad: 58, cognitiveReservoir: 54, timeToOverload: 38, heartRate: 62, screenBrightness: 65, screenTime: 58),
            CheckIn(timestamp: Date().addingTimeInterval(-3 * day), sensoryLoad: 38, mentalLoad: 42, cognitiveReservoir: 70, timeToOverload: nil, heartRate: 32, screenBrightness: 40, screenTime: 35),
            CheckIn(timestamp: Date().addingTimeInterval(-2 * day), sensoryLoad: 68, mentalLoad: 62, cognitiveReservoir: 48, timeToOverload: 22, heartRate: 70, screenBrightness: 72, screenTime: 65),
            CheckIn(timestamp: Date().addingTimeInterval(-1 * day), sensoryLoad: 45, mentalLoad: 48, cognitiveReservoir: 64, timeToOverload: nil, heartRate: 42, screenBrightness: 48, screenTime: 40),
            CheckIn(timestamp: Date().addingTimeInterval(-3600), sensoryLoad: 52, mentalLoad: 50, cognitiveReservoir: 60, timeToOverload: nil, heartRate: 50, screenBrightness: 55, screenTime: 48),
            CheckIn(timestamp: Date(), sensoryLoad: 44, mentalLoad: 46, cognitiveReservoir: 66, timeToOverload: nil, heartRate: 40, screenBrightness: 47, screenTime: 40)
        ]
    }

    private func trimCheckIns() {
        let cutoff = Date().addingTimeInterval(-30 * 24 * 60 * 60)
        data.checkIns = data.checkIns.filter { $0.timestamp > cutoff }
    }
}

private extension JSONEncoder {
    static var syntex: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }
}

private extension JSONDecoder {
    static var syntex: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

enum SyntexPalette {
    static let background    = Color(red: 0.06, green: 0.04, blue: 0.13)
    static let card          = Color(red: 0.12, green: 0.08, blue: 0.22)
    static let cardLight     = Color(red: 0.16, green: 0.11, blue: 0.28)
    static let lavender      = Color(red: 0.66, green: 0.44, blue: 0.96)
    static let softLavender  = Color(red: 0.80, green: 0.68, blue: 0.98)
    static let deepPurple    = Color(red: 0.28, green: 0.14, blue: 0.55)
    static let periwinkle    = Color(red: 0.48, green: 0.50, blue: 0.92)
    static let mauve         = Color(red: 0.78, green: 0.38, blue: 0.72)
    static let mint          = Color(red: 0.42, green: 0.68, blue: 0.61)
}

// MARK: - App Shell

struct ContentView: View {
    @EnvironmentObject private var store: SyntexStore

    var body: some View {
        TabView {
            HomeView()
                .tabItem { Label("Home", systemImage: "house") }

            DashboardView()
                .tabItem { Label("Dashboard", systemImage: "gauge.with.dots.needle.67percent") }

            TasksView()
                .tabItem { Label("Tasks", systemImage: "checklist") }

            CircleView()
                .tabItem { Label("Circle", systemImage: "person.2") }

            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape") }
        }
        .tint(SyntexPalette.lavender)
        .preferredColorScheme(.dark)
        .fullScreenCover(isPresented: Binding(
            get: { store.data.profile == nil },
            set: { _ in }
        )) {
            ProfileSetupView()
        }
    }
}

// MARK: - Home

struct HomeView: View {
    @EnvironmentObject private var store: SyntexStore
    @State private var showingCalibration = false
    @State private var showingCrisisMode = false
    @State private var showingAvatarPicker = false

    private var greeting: String {
        store.data.profile?.name.isEmpty == false ? "Hi, \(store.data.profile!.name)" : "Syntex"
    }

    var body: some View {
        NavigationStack {
            ZStack {
                SyntexPalette.background.ignoresSafeArea()
                PixelDriftBackground()
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        // Header
                        HStack(spacing: 14) {
                            BouncingAvatarButton(config: store.data.avatar ?? AvatarConfig()) {
                                showingAvatarPicker = true
                            }
                            VStack(alignment: .leading, spacing: 3) {
                                Text(greeting)
                                    .font(.title2.bold())
                                    .foregroundStyle(.white)
                                Text("Here's your current load.")
                                    .font(.subheadline)
                                    .foregroundStyle(.white.opacity(0.55))
                            }
                            Spacer()
                            Button {
                                showingCalibration = true
                            } label: {
                                Image(systemName: "slider.horizontal.3")
                                    .font(.title3)
                                    .foregroundStyle(SyntexPalette.lavender)
                                    .frame(width: 40, height: 40)
                                    .background(SyntexPalette.card, in: RoundedRectangle(cornerRadius: 4))
                                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(SyntexPalette.deepPurple, lineWidth: 1.5))
                            }
                        }
                        .padding(.horizontal)

                        // Main load cards
                        HStack(spacing: 14) {
                            LoadCard(title: "Sensory Load", value: store.sensoryLoad, color: SyntexPalette.mauve)
                            LoadCard(title: "Cognitive Load", value: store.cognitiveLoad, color: SyntexPalette.lavender)
                        }
                        .padding(.horizontal)

                        // Weekly patterns chart
                        WeeklyPatternChart()
                            .padding(.horizontal)

                        // Daily guide
                        PixelStreakBanner()
                            .padding(.horizontal)

                        // Check-in
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Log Check-in")
                                .font(.headline)
                                .foregroundStyle(.white)
                                .padding(.horizontal)
                            CheckInCard()
                                .padding(.horizontal)
                        }

                        // Crisis
                        Button {
                            showingCrisisMode = true
                        } label: {
                            Label("Start crisis mode", systemImage: "exclamationmark.triangle.fill")
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 4)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color.red.opacity(0.85))
                        .padding(.horizontal)
                        .padding(.bottom, 100)
                    }
                    .padding(.top, 16)
                }
                // Floating buddy
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        PixelBuddyOverlay()
                            .padding(.trailing, 20)
                            .padding(.bottom, 20)
                    }
                }
            }
            .navigationBarHidden(true)
            .sheet(isPresented: $showingCalibration) { CalibrationView() }
            .sheet(isPresented: $showingCrisisMode) { CrisisModeView() }
            .sheet(isPresented: $showingAvatarPicker) { AvatarPickerSheet() }
        }
    }
}

// MARK: - Load Card

struct LoadCard: View {
    let title: String
    let value: Double
    let color: Color
    @State private var displayValue: Double = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.system(.caption, design: .monospaced))
                .fontWeight(.bold)
                .foregroundStyle(.white.opacity(0.65))
                .textCase(.uppercase)
                .kerning(0.8)

            ZStack {
                Circle()
                    .stroke(color.opacity(0.20), lineWidth: 14)
                Circle()
                    .trim(from: 0, to: displayValue / 100)
                    .stroke(color, style: StrokeStyle(lineWidth: 14, lineCap: .square))
                    .rotationEffect(.degrees(-90))
                    .animation(.spring(response: 1.2, dampingFraction: 0.8), value: displayValue)

                VStack(spacing: 2) {
                    Text("\(Int(displayValue))")
                        .font(.system(size: 32, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white)
                    Text("%")
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.45))
                }
            }
            .frame(height: 108)

            Text(loadLabel)
                .font(.system(.caption2, design: .monospaced))
                .fontWeight(.bold)
                .foregroundStyle(loadColor)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(loadColor.opacity(0.18))
                .overlay(Rectangle().stroke(loadColor.opacity(0.5), lineWidth: 1))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(SyntexPalette.card)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(SyntexPalette.deepPurple, lineWidth: 2))
        .onAppear {
            withAnimation(.spring(response: 1.4, dampingFraction: 0.75).delay(0.15)) {
                displayValue = value
            }
        }
        .onChange(of: value) { _, newValue in
            withAnimation(.spring(response: 0.9, dampingFraction: 0.8)) {
                displayValue = newValue
            }
        }
    }

    private var loadLabel: String {
        switch value {
        case 0..<35: return "Low"
        case 35..<60: return "Moderate"
        case 60..<80: return "High"
        default: return "Critical"
        }
    }

    private var loadColor: Color {
        switch value {
        case 0..<35: return .green
        case 35..<60: return color
        case 60..<80: return .orange
        default: return .red
        }
    }
}

// MARK: - Weekly Pattern Chart

struct WeeklyPatternChart: View {
    @EnvironmentObject private var store: SyntexStore

    struct ChartPoint: Identifiable {
        let id = UUID()
        let timestamp: Date
        let value: Double
        let series: String
    }

    private var chartData: [ChartPoint] {
        let cutoff = Date().addingTimeInterval(-7 * 24 * 60 * 60)
        let recent = store.data.checkIns.filter { $0.timestamp > cutoff }
        return recent.flatMap { c in [
            ChartPoint(timestamp: c.timestamp, value: c.sensoryLoad, series: "Sensory"),
            ChartPoint(timestamp: c.timestamp, value: c.cognitiveLoad, series: "Cognitive")
        ]}
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("This Week")
                    .font(.headline)
                    .foregroundStyle(.white)
                Spacer()
                HStack(spacing: 14) {
                    Label("Sensory", systemImage: "circle.fill")
                        .font(.caption2)
                        .foregroundStyle(SyntexPalette.mauve)
                    Label("Cognitive", systemImage: "circle.fill")
                        .font(.caption2)
                        .foregroundStyle(SyntexPalette.lavender)
                }
            }

            if chartData.isEmpty {
                Text("Log check-ins to see your weekly patterns here.")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.45))
                    .frame(maxWidth: .infinity, minHeight: 130, alignment: .center)
            } else {
                Chart(chartData) { point in
                    LineMark(
                        x: .value("Time", point.timestamp),
                        y: .value("Load", point.value)
                    )
                    .foregroundStyle(by: .value("Series", point.series))
                    .interpolationMethod(.linear)
                    .lineStyle(StrokeStyle(lineWidth: 2.5))

                    AreaMark(
                        x: .value("Time", point.timestamp),
                        y: .value("Load", point.value)
                    )
                    .foregroundStyle(by: .value("Series", point.series))
                    .opacity(0.15)
                    .interpolationMethod(.linear)
                }
                .chartForegroundStyleScale([
                    "Sensory": SyntexPalette.mauve,
                    "Cognitive": SyntexPalette.lavender
                ])
                .chartYScale(domain: 0...100)
                .frame(height: 150)
                .chartXAxis {
                    AxisMarks(values: .stride(by: .day)) {
                        AxisGridLine().foregroundStyle(.white.opacity(0.12))
                        AxisValueLabel(format: .dateTime.weekday(.narrow))
                            .foregroundStyle(.white.opacity(0.6))
                    }
                }
                .chartYAxis {
                    AxisMarks(values: [0, 50, 100]) {
                        AxisGridLine().foregroundStyle(.white.opacity(0.12))
                        AxisValueLabel()
                            .foregroundStyle(.white.opacity(0.6))
                    }
                }
            }
        }
        .padding(16)
        .background(SyntexPalette.card)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(SyntexPalette.deepPurple, lineWidth: 2))
    }
}

// MARK: - Check-in Card

struct CheckInCard: View {
    @EnvironmentObject private var store: SyntexStore
    @State private var heartRate = 40.0
    @State private var brightness = 50.0
    @State private var screenTime = 30.0
    @State private var reservoir = 70.0
    @State private var burstParticles: [BurstParticle] = []
    @State private var burstActive = false
    @State private var scoreOpacity: Double = 0
    @State private var scoreYOffset: CGFloat = 0

    private var effectiveHeartRate: Double {
        store.liveHeartRateNormalized ?? heartRate
    }

    private var computedSensory: Double {
        store.calculatedSensoryLoad(heartRate: effectiveHeartRate, screenBrightness: brightness, screenTime: screenTime)
    }

    private var computedCognitive: Double {
        store.calculatedCognitiveLoad(sensoryLoad: computedSensory, mentalLoad: store.calculatedMentalLoad)
    }

    var body: some View {
        ZStack {
        VStack(spacing: 16) {
            VStack(spacing: 12) {
                if store.data.settings.healthKitAuthorized {
                    if let bpm = store.liveHeartRate {
                        HStack {
                            Image(systemName: "heart.fill")
                                .font(.caption)
                                .foregroundStyle(Color(red: 0.9, green: 0.3, blue: 0.4))
                            Text("Heart Rate")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.75))
                            Spacer()
                            HStack(spacing: 5) {
                                Image(systemName: "applewatch")
                                    .font(.caption2)
                                    .foregroundStyle(SyntexPalette.lavender)
                                Text("\(Int(bpm)) bpm")
                                    .font(.caption.bold())
                                    .foregroundStyle(Color(red: 0.9, green: 0.3, blue: 0.4))
                                    .monospacedDigit()
                            }
                        }
                    } else {
                        HStack {
                            Image(systemName: "heart.fill")
                                .font(.caption)
                                .foregroundStyle(Color(red: 0.9, green: 0.3, blue: 0.4))
                            Text("Heart Rate")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.75))
                            Spacer()
                            HStack(spacing: 4) {
                                ProgressView()
                                    .scaleEffect(0.6)
                                    .tint(SyntexPalette.lavender)
                                Text("syncing…")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                } else {
                    SensorSliderRow(title: "Heart Rate", icon: "heart.fill", value: $heartRate, tint: Color(red: 0.9, green: 0.3, blue: 0.4))
                }
                SensorSliderRow(title: "Screen Brightness", icon: "sun.max.fill", value: $brightness, tint: SyntexPalette.periwinkle)
                SensorSliderRow(title: "Screen Time", icon: "clock.fill", value: $screenTime, tint: SyntexPalette.mauve)
                SensorSliderRow(title: "Cognitive Reservoir", icon: "battery.75percent", value: $reservoir, tint: SyntexPalette.lavender)
            }

            Divider().background(.white.opacity(0.1))

            HStack(spacing: 12) {
                MiniMetricPill(title: "Sensory", value: computedSensory, color: SyntexPalette.mauve)
                MiniMetricPill(title: "Cognitive", value: computedCognitive, color: SyntexPalette.lavender)
                MiniMetricPill(title: "Reservoir", value: reservoir, color: SyntexPalette.periwinkle)
            }

            Button {
                store.addCheckIn(heartRate: effectiveHeartRate, screenBrightness: brightness, screenTime: screenTime, cognitiveReservoir: reservoir)
                triggerBurst()
            } label: {
                Label("Log Check-in", systemImage: "waveform.path.ecg")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .tint(SyntexPalette.lavender)
        }

        ForEach(burstParticles) { p in
            Rectangle()
                .fill(p.color)
                .frame(width: p.size, height: p.size)
                .offset(
                    x: burstActive ? CGFloat(cos(p.angle)) * p.distance : 0,
                    y: burstActive ? CGFloat(sin(p.angle)) * p.distance - 15 : 0
                )
                .opacity(burstActive ? 0 : 1)
                .animation(.easeOut(duration: 0.65), value: burstActive)
                .allowsHitTesting(false)
        }

        Text("+LOGGED")
            .font(.system(.callout, design: .monospaced).bold())
            .foregroundStyle(SyntexPalette.lavender)
            .opacity(scoreOpacity)
            .offset(y: scoreYOffset)
            .allowsHitTesting(false)
        }
        .padding(16)
        .background(SyntexPalette.card)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(SyntexPalette.deepPurple, lineWidth: 2))
    }

    private func triggerBurst() {
        let count = 16
        let burstColors: [Color] = [
            SyntexPalette.lavender, SyntexPalette.mauve,
            Color(red: 0.98, green: 0.88, blue: 0.10),
            Color(red: 0.30, green: 0.90, blue: 0.40),
            SyntexPalette.periwinkle
        ]
        burstParticles = (0..<count).map { i in
            BurstParticle(
                color: burstColors[i % burstColors.count],
                size: CGFloat([4, 6, 8][i % 3]),
                angle: Double(i) / Double(count) * 2 * .pi,
                distance: CGFloat(50 + (i * 7) % 51)
            )
        }
        burstActive = false
        DispatchQueue.main.async {
            withAnimation(.easeOut(duration: 0.65)) { burstActive = true }
        }
        scoreYOffset = 0
        scoreOpacity = 1
        withAnimation(.easeOut(duration: 0.85)) { scoreYOffset = -55 }
        withAnimation(.easeIn(duration: 0.3).delay(0.6)) { scoreOpacity = 0 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.85) {
            burstParticles = []
            burstActive = false
        }
    }
}

struct SensorSliderRow: View {
    let title: String
    let icon: String
    @Binding var value: Double
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: icon)
                    .font(.caption)
                    .foregroundStyle(tint)
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.75))
                Spacer()
                Text("\(Int(value))")
                    .font(.caption.bold())
                    .foregroundStyle(.white)
                    .monospacedDigit()
            }
            Slider(value: $value, in: 0...100)
                .tint(tint)
        }
    }
}

struct MiniMetricPill: View {
    let title: String
    let value: Double
    let color: Color

    var body: some View {
        VStack(spacing: 4) {
            Text("\(Int(value))%")
                .font(.subheadline.bold())
                .foregroundStyle(color)
                .monospacedDigit()
            Text(title)
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.55))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(color.opacity(0.14))
        .overlay(Rectangle().stroke(color.opacity(0.35), lineWidth: 1))
    }
}

struct MonitoringSummaryView: View {
    @EnvironmentObject private var store: SyntexStore

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Cognitive reservoir")
                        .font(.headline)
                    Text(statusText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Gauge(value: store.cognitiveReservoir, in: 0...100) {
                    Text("Reservoir")
                } currentValueLabel: {
                    Text("\(Int(store.cognitiveReservoir))")
                }
                .gaugeStyle(.accessoryCircularCapacity)
                .tint(reservoirColor)
            }

            MetricBar(title: "Cognitive load", value: store.cognitiveLoad, tint: SyntexPalette.lavender)
            MetricBar(title: "Mental load", value: store.mentalLoad, tint: SyntexPalette.periwinkle)
            MetricBar(title: "Sensory load", value: store.sensoryLoad, tint: SyntexPalette.mauve)
        }
        .padding()
        .background(SyntexPalette.card)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(SyntexPalette.deepPurple, lineWidth: 2))
    }

    private var reservoirColor: Color {
        switch store.cognitiveReservoir {
        case 0..<35: return .red
        case 35..<60: return .orange
        default: return SyntexPalette.lavender
        }
    }

    private var statusText: String {
        if let timeToOverload = store.timeToOverload {
            return "Estimated overload risk in \(Int(timeToOverload)) minutes."
        }
        return "Current load is within your normal range."
    }
}

// MARK: - Calibration

struct CalibrationView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: SyntexStore
    @State private var profile = UserProfile()
    @State private var diagnosisText = ""
    @State private var triggersText = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Identity") {
                    TextField("Name", text: $profile.name)
                    TextField("Age", text: $profile.age)
                        .keyboardType(.numberPad)
                    TextField("Gender", text: $profile.gender)
                }

                Section("Profile") {
                    TextField("Diagnosis, separated by commas", text: $diagnosisText, axis: .vertical)
                    TextField("Primary environment", text: $profile.environment)
                    TextField("Triggers, separated by commas", text: $triggersText, axis: .vertical)
                    Stepper("Fatigue frequency: \(profile.fatigueFrequency)", value: $profile.fatigueFrequency, in: 1...10)
                    Toggle("Dismiss intro prompts", isOn: $profile.dismissed)
                }
            }
            .navigationTitle("Calibration")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        profile.diagnosis = splitList(diagnosisText)
                        profile.triggers = splitList(triggersText)
                        store.saveProfile(profile)
                        dismiss()
                    }
                }
            }
            .onAppear {
                if let existing = store.data.profile {
                    profile = existing
                    diagnosisText = existing.diagnosis.joined(separator: ", ")
                    triggersText = existing.triggers.joined(separator: ", ")
                }
            }
        }
    }

    private func splitList(_ value: String) -> [String] {
        value.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}

// MARK: - Dashboard

struct DashboardView: View {
    @EnvironmentObject private var store: SyntexStore
    @State private var showingAvatarPicker = false

    var body: some View {
        NavigationStack {
            List {
                    Section {
                        MonitoringSummaryView()
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }

                    Section {
                        DashboardStat(title: "Open tasks", value: "\(store.activeTasks.count)", systemImage: "checklist")
                        DashboardStat(title: "Support contacts", value: "\(store.data.circles.flatMap(\.members).count)", systemImage: "person.2")
                        DashboardStat(title: "Alerts sent", value: "\(store.data.alerts.count)", systemImage: "bell")
                        DashboardStat(title: "Current location", value: store.data.location, systemImage: "location")
                    } header: {
                        PixelSectionHeader("Today")
                    }
                    .listRowBackground(SyntexPalette.card)
                    .listRowSeparatorTint(SyntexPalette.deepPurple)

                    Section {
                        ForEach(store.data.checkIns.suffix(6).reversed()) { checkIn in
                            VStack(alignment: .leading, spacing: 14) {
                                Text(checkIn.timestamp, style: .time)
                                    .font(.system(.headline, design: .monospaced))
                                    .foregroundStyle(SyntexPalette.lavender)
                                MetricBar(title: "Sensory load", value: checkIn.sensoryLoad, tint: SyntexPalette.mauve)
                                MetricBar(title: "Mental load", value: checkIn.mentalLoad, tint: SyntexPalette.periwinkle)
                                MetricBar(title: "Cognitive reservoir", value: checkIn.cognitiveReservoir, tint: SyntexPalette.lavender)
                            }
                            .padding(.vertical, 12)
                        }
                    } header: {
                        PixelSectionHeader("Latest Check-ins")
                    }
                    .listRowBackground(SyntexPalette.card)
                    .listRowSeparatorTint(SyntexPalette.deepPurple)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .background {
                    ZStack {
                        SyntexPalette.background
                        PixelDriftBackground()
                    }
                    .ignoresSafeArea()
                }
            .navigationTitle("Dashboard")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(SyntexPalette.card, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    NavAvatarButton { showingAvatarPicker = true }
                }
            }
            .sheet(isPresented: $showingAvatarPicker) { AvatarPickerSheet() }
        }
    }
}

struct DashboardStat: View {
    let title: String
    let value: String
    let systemImage: String

    var body: some View {
        HStack {
            Image(systemName: systemImage)
                .foregroundStyle(SyntexPalette.lavender)
                .frame(width: 28)
            Text(title)
            Spacer()
            Text(value)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
        }
    }
}

// MARK: - Tasks

struct TasksView: View {
    @EnvironmentObject private var store: SyntexStore
    @State private var showingNewTask = false
    @State private var showingAvatarPicker = false

    var body: some View {
        NavigationStack {
            List {
                    Section {
                        if store.activeTasks.isEmpty {
                            EmptyStateView(title: "No active tasks", systemImage: "checkmark.circle", detail: "Add a task and Syntex will help track effort and urgency.")
                        } else {
                            ForEach(store.activeTasks) { task in
                                TaskRow(task: task)
                            }
                        }
                    } header: {
                        PixelSectionHeader("Active")
                    }
                    .listRowBackground(SyntexPalette.card)
                    .listRowSeparatorTint(SyntexPalette.deepPurple)

                    Section {
                        if store.completedTasks.isEmpty {
                            Text("Completed tasks will appear here.")
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(store.completedTasks) { task in
                                TaskRow(task: task)
                            }
                        }
                    } header: {
                        PixelSectionHeader("Completed")
                    }
                    .listRowBackground(SyntexPalette.card)
                    .listRowSeparatorTint(SyntexPalette.deepPurple)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .background {
                    ZStack {
                        SyntexPalette.background
                        PixelDriftBackground()
                    }
                    .ignoresSafeArea()
                }
            .navigationTitle("Tasks")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(SyntexPalette.card, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    NavAvatarButton { showingAvatarPicker = true }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showingNewTask = true
                    } label: {
                        Label("Add Task", systemImage: "plus")
                    }
                }
            }
            .sheet(isPresented: $showingNewTask) {
                NewTaskView()
            }
            .sheet(isPresented: $showingAvatarPicker) { AvatarPickerSheet() }
        }
    }
}

struct TaskRow: View {
    @EnvironmentObject private var store: SyntexStore
    let task: SyntexTask
    @State private var checkScale: CGFloat = 1.0

    var body: some View {
        Button {
            store.toggleTask(task)
        } label: {
            HStack(alignment: .top, spacing: 0) {
                Rectangle()
                    .fill(urgencyColor)
                    .frame(width: 4)
                    .opacity(task.completed ? 0.3 : 1)
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: task.completed ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(task.completed ? SyntexPalette.lavender : .secondary)
                        .font(.title3)
                        .scaleEffect(checkScale)
                        .onChange(of: task.completed) { _, completed in
                            guard completed else { return }
                            withAnimation(.spring(response: 0.15, dampingFraction: 0.35)) { checkScale = 1.5 }
                            withAnimation(.spring(response: 0.25, dampingFraction: 0.5).delay(0.15)) { checkScale = 1.0 }
                        }
                    VStack(alignment: .leading, spacing: 5) {
                        Text(task.title)
                            .font(.headline)
                            .strikethrough(task.completed)
                        if !task.description.isEmpty {
                            Text(task.description)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        HStack {
                            Label(task.complexity.label, systemImage: "square.stack.3d.up")
                                .foregroundStyle(Color.secondary)
                            Label(task.urgency.label, systemImage: "flag")
                                .foregroundStyle(urgencyColor)
                            Label("\(task.estimatedMinutes)m", systemImage: "clock")
                                .foregroundStyle(Color.secondary)
                        }
                        .font(.caption)
                    }
                }
                .padding(.leading, 10)
            }
        }
        .buttonStyle(.plain)
    }

    private var urgencyColor: Color {
        switch task.urgency {
        case .high:   return Color(red: 0.95, green: 0.28, blue: 0.28)
        case .medium: return Color(red: 0.98, green: 0.82, blue: 0.12)
        case .low:    return Color(red: 0.28, green: 0.85, blue: 0.45)
        }
    }
}

struct NewTaskView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: SyntexStore
    @State private var title = ""
    @State private var description = ""
    @State private var complexity = Priority.medium
    @State private var urgency = Priority.medium
    @State private var estimatedMinutes = 30

    var body: some View {
        NavigationStack {
            Form {
                Section("Task") {
                    TextField("Title", text: $title)
                    TextField("Description", text: $description, axis: .vertical)
                    Picker("Complexity", selection: $complexity) {
                        ForEach(Priority.allCases) { priority in
                            Text(priority.label).tag(priority)
                        }
                    }
                    Picker("Urgency", selection: $urgency) {
                        ForEach(Priority.allCases) { priority in
                            Text(priority.label).tag(priority)
                        }
                    }
                    Stepper("Estimated time: \(estimatedMinutes) minutes", value: $estimatedMinutes, in: 5...240, step: 5)
                }
            }
            .navigationTitle("New Task")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        store.addTask(title: title, description: description, complexity: complexity, urgency: urgency, estimatedMinutes: estimatedMinutes)
                        dismiss()
                    }
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

// MARK: - Circle

struct CircleView: View {
    @EnvironmentObject private var store: SyntexStore
    @State private var showingNewCircle = false
    @State private var showingAvatarPicker = false

    var body: some View {
        NavigationStack {
            List {
                    ForEach(store.data.circles) { circle in
                        Section {
                            if circle.members.isEmpty {
                                EmptyStateView(title: "No members", systemImage: circle.symbol, detail: "Add caregivers, family, friends, or clinicians.")
                            } else {
                                ForEach(circle.members) { member in
                                    MemberRow(member: member)
                                }
                            }
                            NavigationLink {
                                AddMemberView(circle: circle)
                            } label: {
                                Label("Add member", systemImage: "person.badge.plus")
                                    .foregroundStyle(SyntexPalette.lavender)
                            }
                        } header: {
                            PixelSectionHeader(circle.name)
                        }
                        .listRowBackground(SyntexPalette.card)
                        .listRowSeparatorTint(SyntexPalette.deepPurple)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .background {
                    ZStack {
                        SyntexPalette.background
                        PixelDriftBackground()
                    }
                    .ignoresSafeArea()
                }
            .navigationTitle("Circle")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(SyntexPalette.card, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    NavAvatarButton { showingAvatarPicker = true }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showingNewCircle = true
                    } label: {
                        Label("Add Circle", systemImage: "plus")
                    }
                }
            }
            .sheet(isPresented: $showingNewCircle) {
                NewCircleView()
            }
            .sheet(isPresented: $showingAvatarPicker) { AvatarPickerSheet() }
        }
    }
}

struct MemberRow: View {
    @EnvironmentObject private var store: SyntexStore
    let member: CircleMember
    @State private var showingAlertReason = false
    @State private var reason = "I need support right now."

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Text(member.avatar)
                    .font(.headline)
                    .frame(width: 44, height: 44)
                    .background(SyntexPalette.lavender.opacity(0.15), in: Circle())
                VStack(alignment: .leading) {
                    Text(member.name)
                        .font(.headline)
                    Text(member.relationship.rawValue)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if member.canReceiveAlerts {
                    Button {
                        showingAlertReason = true
                    } label: {
                        Image(systemName: "bell.badge")
                    }
                    .buttonStyle(.bordered)
                }
            }

            if member.biometricPermission {
                MetricBar(title: "Sensory", value: member.sensoryLoad, tint: SyntexPalette.mauve)
                MetricBar(title: "Cognitive", value: member.cognitiveLoad, tint: SyntexPalette.periwinkle)
                if let heartRate = member.heartRate {
                    Label("\(Int(heartRate)) bpm", systemImage: "heart.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
        }
        .alert("Send alert", isPresented: $showingAlertReason) {
            TextField("Reason", text: $reason)
            Button("Cancel", role: .cancel) { }
            Button("Send") {
                store.sendAlert(to: member, reason: reason)
            }
        } message: {
            Text("This records an alert for \(member.name).")
        }
    }
}

struct AddMemberView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: SyntexStore
    let circle: CircleGroup
    @State private var name = ""
    @State private var relationship = Relationship.friend
    @State private var phone = ""
    @State private var biometricPermission = false

    var body: some View {
        Form {
            Section("Member") {
                TextField("Name", text: $name)
                Picker("Relationship", selection: $relationship) {
                    ForEach(Relationship.allCases) { relationship in
                        Text(relationship.rawValue).tag(relationship)
                    }
                }
                TextField("Phone", text: $phone)
                    .keyboardType(.phonePad)
                Toggle("Biometric permission", isOn: $biometricPermission)
            }
        }
        .navigationTitle("Add Member")
        .toolbar {
            Button("Save") {
                store.addMember(to: circle, name: name, relationship: relationship, phone: phone, biometricPermission: biometricPermission)
                dismiss()
            }
            .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }
}

struct NewCircleView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: SyntexStore
    @State private var name = ""
    @State private var symbol = "person.2.fill"

    var body: some View {
        NavigationStack {
            Form {
                Section("Circle") {
                    TextField("Name", text: $name)
                    TextField("SF Symbol", text: $symbol)
                }
            }
            .navigationTitle("New Circle")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        store.addCircle(name: name, symbol: symbol)
                        dismiss()
                    }
                }
            }
        }
    }
}

// MARK: - Insights

struct InsightsView: View {
    @EnvironmentObject private var store: SyntexStore

    var body: some View {
        NavigationStack {
            List {
                Section("Load Pattern") {
                    ForEach(store.data.checkIns.suffix(10)) { checkIn in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(checkIn.timestamp, style: .time)
                                    .font(.headline)
                                Spacer()
                                if let time = checkIn.timeToOverload {
                                    Text("\(Int(time))m risk")
                                        .font(.caption)
                                        .foregroundStyle(.orange)
                                }
                            }
                            MetricBar(title: "Sensory", value: checkIn.sensoryLoad, tint: SyntexPalette.mauve)
                            MetricBar(title: "Mental", value: checkIn.mentalLoad, tint: SyntexPalette.periwinkle)
                            MetricBar(title: "Reservoir", value: checkIn.cognitiveReservoir, tint: SyntexPalette.lavender)
                        }
                        .padding(.vertical, 6)
                    }
                }

                Section("Signals") {
                    InsightRow(title: "Highest sensory load", value: "\(Int(store.data.checkIns.map(\.sensoryLoad).max() ?? 0))%", systemImage: "speaker.wave.3")
                    InsightRow(title: "Average reservoir", value: "\(Int(average(store.data.checkIns.map(\.cognitiveReservoir))))%", systemImage: "battery.75percent")
                    InsightRow(title: "Check-ins logged", value: "\(store.data.checkIns.count)", systemImage: "waveform.path.ecg")
                }
            }
            .navigationTitle("Insights")
        }
    }

    private func average(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        return values.reduce(0, +) / Double(values.count)
    }
}

struct InsightRow: View {
    let title: String
    let value: String
    let systemImage: String

    var body: some View {
        HStack {
            Label(title, systemImage: systemImage)
            Spacer()
            Text(value)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Settings

struct SettingsView: View {
    @EnvironmentObject private var store: SyntexStore
    @State private var showingWipeConfirmation = false
    @State private var showingAvatarPicker = false

    var body: some View {
        NavigationStack {
            Form {
                    Section {
                        Toggle("Biometrics", isOn: $store.data.settings.biometricEnabled)
                        Toggle("Notifications", isOn: $store.data.settings.notificationsEnabled)
                        Toggle("Auto filter", isOn: $store.data.settings.autoFilterEnabled)
                        Toggle("Crisis detection", isOn: $store.data.settings.crisisDetectionEnabled)
                        VStack(alignment: .leading) {
                            Text("Sensitivity: \(Int(store.data.settings.sensitivityLevel))")
                            Slider(value: $store.data.settings.sensitivityLevel, in: 0...100)
                                .tint(SyntexPalette.lavender)
                        }
                    } header: {
                        PixelSectionHeader("Monitoring")
                    }
                    .listRowBackground(SyntexPalette.card)
                    .tint(SyntexPalette.lavender)

                    Section {
                        if SyntexStore.isHealthKitAvailable {
                            if store.data.settings.healthKitAuthorized {
                                HStack {
                                    Label("HealthKit", systemImage: "checkmark.circle.fill")
                                        .foregroundStyle(SyntexPalette.lavender)
                                    Spacer()
                                    if let bpm = store.liveHeartRate {
                                        Text("\(Int(bpm)) bpm")
                                            .font(.callout.monospacedDigit())
                                            .foregroundStyle(Color(red: 0.9, green: 0.3, blue: 0.4))
                                    } else {
                                        Text("Syncing…")
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            } else {
                                Button { store.requestHealthKitAuthorization() } label: {
                                    Label("Connect Health & Wearables", systemImage: "applewatch")
                                        .foregroundStyle(SyntexPalette.lavender)
                                }
                            }
                        }
                        Toggle("Reduce notification sounds", isOn: $store.data.settings.reduceNotificationSounds)
                        Toggle("Extra dim", isOn: $store.data.settings.extraDimEnabled)
                        Toggle("Sync Do Not Disturb", isOn: $store.data.settings.dndSync)
                        Toggle("Pause monitoring", isOn: $store.data.settings.pauseMonitoring)
                    } header: {
                        PixelSectionHeader("Device")
                    }
                    .listRowBackground(SyntexPalette.card)
                    .tint(SyntexPalette.lavender)

                    Section {
                        TextField("Current location", text: $store.data.location)
                    } header: {
                        PixelSectionHeader("Location")
                    }
                    .listRowBackground(SyntexPalette.card)

                    Section {
                        NavigationLink("Insights") { InsightsView() }
                        Button("Wipe local data", role: .destructive) {
                            showingWipeConfirmation = true
                        }
                    } header: {
                        PixelSectionHeader("Data")
                    }
                    .listRowBackground(SyntexPalette.card)
                }
                .scrollContentBackground(.hidden)
                .background {
                    ZStack {
                        SyntexPalette.background
                        PixelDriftBackground()
                    }
                    .ignoresSafeArea()
                }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(SyntexPalette.card, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    NavAvatarButton { showingAvatarPicker = true }
                }
            }
            .alert("Wipe local data?", isPresented: $showingWipeConfirmation) {
                Button("Cancel", role: .cancel) { }
                Button("Wipe", role: .destructive) {
                    store.wipeData()
                }
            } message: {
                Text("This clears the profile, tasks, circles, alerts, settings, and check-ins saved on this device.")
            }
            .sheet(isPresented: $showingAvatarPicker) { AvatarPickerSheet() }
        }
    }
}

// MARK: - Crisis Mode

struct CrisisModeView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: SyntexStore
    @State private var breathingStep = 0
    @State private var ringScale: CGFloat = 1.0

    private let steps = [
        "Lower stimulation where you are.",
        "Breathe in for four counts.",
        "Hold for four counts.",
        "Breathe out for six counts.",
        "Contact your designated support person if needed."
    ]

    var body: some View {
        NavigationStack {
            ZStack {
                SyntexPalette.background.ignoresSafeArea()
                PixelDriftBackground()
                VStack(spacing: 24) {
                    Spacer()
                    ZStack {
                        ForEach(0..<3, id: \.self) { i in
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(Color.red.opacity(0.20 - Double(i) * 0.06), lineWidth: 2)
                                .frame(width: 100 + CGFloat(i) * 32, height: 100 + CGFloat(i) * 32)
                                .scaleEffect(ringScale)
                                .animation(
                                    .easeInOut(duration: 1.8).repeatForever(autoreverses: true).delay(Double(i) * 0.28),
                                    value: ringScale
                                )
                        }
                        Image(systemName: "shield.lefthalf.filled")
                            .font(.system(size: 70))
                            .foregroundStyle(.red)
                    }
                    .onAppear { ringScale = 1.18 }
                    Text("Crisis Mode")
                        .font(.largeTitle.bold())
                        .foregroundStyle(.white)
                    Text(steps[breathingStep])
                        .font(.title3)
                        .foregroundStyle(.white.opacity(0.85))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                        .transition(.asymmetric(
                            insertion: .opacity.combined(with: .offset(y: 10)),
                            removal: .opacity
                        ))
                        .id(breathingStep)

                    Button {
                        withAnimation { breathingStep = (breathingStep + 1) % steps.count }
                    } label: {
                        Label("Next step", systemImage: "arrow.right.circle.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .padding(.horizontal)

                    if let member = store.data.circles.flatMap(\.members).first(where: { $0.isDesignatedCaregiver && $0.canReceiveAlerts }) {
                        Button {
                            store.sendAlert(to: member, reason: "Crisis mode support requested.")
                        } label: {
                            Label("Alert \(member.name)", systemImage: "bell.badge.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .padding(.horizontal)
                    }
                    Spacer()
                }
            }
            .navigationTitle("Support")
            .toolbar {
                Button("Done") { dismiss() }
            }
        }
    }
}

// MARK: - Shared Views

struct HeaderCard: View {
    let title: String
    let subtitle: String
    let systemImage: String

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: systemImage)
                .font(.title)
                .foregroundStyle(SyntexPalette.lavender)
                .frame(width: 48, height: 48)
                .background(SyntexPalette.lavender.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
            VStack(alignment: .leading, spacing: 8) {
                Text(title)
                    .font(.largeTitle.bold())
                Text(subtitle)
                    .font(.body)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(.background, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(.quaternary))
    }
}

struct SectionTitle: View {
    let title: String

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        Text(title)
            .font(.headline)
            .padding(.top, 4)
    }
}

struct PixelSectionHeader: View {
    let title: String
    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title.uppercased())
            .font(.system(.caption, design: .monospaced).bold())
            .foregroundStyle(SyntexPalette.lavender)
            .kerning(1.0)
            .textCase(.none)
    }
}

struct NavAvatarButton: View {
    @EnvironmentObject private var store: SyntexStore
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            PixelAvatarView(config: store.data.avatar ?? AvatarConfig(), size: 32)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(SyntexPalette.deepPurple, lineWidth: 1.5))
        }
        .buttonStyle(.plain)
    }
}

struct MetricBar: View {
    let title: String
    let value: Double
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                    .font(.subheadline)
                    .fontWeight(.medium)
                Spacer()
                Text("\(Int(value))%")
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle()
                        .fill(tint.opacity(0.18))
                        .frame(height: 10)
                    Rectangle()
                        .fill(tint)
                        .frame(width: geo.size.width * CGFloat(value) / 100, height: 10)
                        .animation(.spring(duration: 0.5), value: value)
                }
            }
            .frame(height: 10)
        }
    }
}

struct SliderRow: View {
    let title: String
    @Binding var value: Double
    let tint: Color

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Text(title)
                Spacer()
                Text("\(Int(value))")
                    .foregroundStyle(.secondary)
            }
            Slider(value: $value, in: 0...100)
                .tint(tint)
        }
    }
}

struct AlertRow: View {
    let alert: AlertItem

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "bell.badge.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 4) {
                Text(alert.memberName)
                    .font(.headline)
                Text(alert.reason)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text(alert.createdAt, style: .relative)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            Spacer()
        }
        .padding()
        .background(.background, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(.quaternary))
    }
}

struct EmptyStateView: View {
    let title: String
    let systemImage: String
    let detail: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: systemImage)
                .font(.title2)
                .foregroundStyle(.secondary)
            Text(title)
                .font(.headline)
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
    }
}

// MARK: - Profile Setup

struct ProfileSetupView: View {
    @EnvironmentObject private var store: SyntexStore
    @State private var step = 0
    @State private var name = ""
    @State private var age = ""
    @State private var avatar = AvatarConfig()

    var body: some View {
        ZStack {
            SyntexPalette.background.ignoresSafeArea()
            PixelDriftBackground()
            switch step {
            case 0:
                nameStep
                    .transition(.asymmetric(insertion: .move(edge: .trailing), removal: .move(edge: .leading)))
            case 1:
                ageStep
                    .transition(.asymmetric(insertion: .move(edge: .trailing), removal: .move(edge: .leading)))
            default:
                AvatarBuilderView(avatar: $avatar) {
                    var profile = UserProfile()
                    profile.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    profile.age = age.trimmingCharacters(in: .whitespacesAndNewlines)
                    store.saveProfile(profile)
                    store.data.avatar = avatar
                }
                .transition(.asymmetric(insertion: .move(edge: .trailing), removal: .move(edge: .leading)))
            }
        }
        .animation(.easeInOut(duration: 0.35), value: step)
    }

    // MARK: - Step Views

    private var nameStep: some View {
        VStack(alignment: .leading, spacing: 0) {
            progressDots(current: 0)
                .padding(.top, 64)

            Spacer()

            HStack {
                Spacer()
                BouncingPixelMascot(type: .girl, size: 88)
                Spacer()
            }
            .padding(.bottom, 24)

            VStack(alignment: .leading, spacing: 8) {
                Text("welcome to")
                    .font(.system(.title3, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.55))
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Syntex")
                        .font(.system(size: 52, weight: .bold, design: .monospaced))
                        .foregroundStyle(SyntexPalette.lavender)
                    BlinkingPixelCursor()
                        .padding(.bottom, 6)
                }
            }
            .padding(.bottom, 40)

            pixelField("What's your name?", text: $name, keyboard: .default)

            Spacer()
            Spacer()

            pixelButton("Continue") { withAnimation { step = 1 } }
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .padding(.bottom, 44)
        }
        .padding(.horizontal, 28)
    }

    private var ageStep: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                backButton
                Spacer()
            }
            .padding(.top, 60)

            progressDots(current: 1)
                .padding(.top, 14)

            Spacer()

            HStack {
                Spacer()
                BouncingPixelMascot(type: .boy, size: 88)
                Spacer()
            }
            .padding(.bottom, 24)

            Text("how old are you?")
                .font(.system(size: 34, weight: .bold, design: .monospaced))
                .foregroundStyle(.white)
                .padding(.bottom, 40)

            pixelField("Your age", text: $age, keyboard: .numberPad)

            Spacer()
            Spacer()

            pixelButton("Pick your avatar") { withAnimation { step = 2 } }
                .disabled(age.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .padding(.bottom, 44)
        }
        .padding(.horizontal, 28)
    }

    // MARK: - Helpers

    private func progressDots(current: Int) -> some View {
        HStack(spacing: 6) {
            ForEach(0..<3, id: \.self) { i in
                Rectangle()
                    .fill(i <= current ? SyntexPalette.lavender : SyntexPalette.deepPurple)
                    .frame(width: 28, height: 6)
            }
        }
    }

    private var backButton: some View {
        Button {
            withAnimation { step -= 1 }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "chevron.left")
                    .font(.caption.bold())
                Text("Back")
                    .font(.system(.caption, design: .monospaced).bold())
            }
            .foregroundStyle(SyntexPalette.lavender)
        }
        .buttonStyle(.plain)
    }

    private func pixelField(_ label: String, text: Binding<String>, keyboard: UIKeyboardType) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label)
                .font(.system(.callout, design: .monospaced).bold())
                .foregroundStyle(.white.opacity(0.8))
            TextField("", text: text)
                .textFieldStyle(.plain)
                .font(.system(.title3, design: .monospaced))
                .foregroundStyle(.white)
                .keyboardType(keyboard)
                .padding(14)
                .background(SyntexPalette.card)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(SyntexPalette.deepPurple, lineWidth: 2))
        }
    }

    private func pixelButton(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(.headline, design: .monospaced).bold())
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
        }
        .buttonStyle(.borderedProminent)
        .tint(SyntexPalette.lavender)
    }
}

// MARK: - Avatar Builder

struct AvatarBuilderView: View {
    @Binding var avatar: AvatarConfig
    let onDone: () -> Void
    @State private var selectedItem: PhotosPickerItem?
    @State private var previewBounce = false

    private let types: [PixelAvatarType] = [.girl, .boy, .cat, .dog, .dragon, .flower, .photo]

    var body: some View {
        VStack(spacing: 0) {
            Text("choose your avatar")
                .font(.system(.title2, design: .monospaced).bold())
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.top, 32)
                .padding(.bottom, 18)

            ZStack {
                RoundedRectangle(cornerRadius: 20)
                    .fill(SyntexPalette.card)
                    .frame(width: 168, height: 168)
                    .shadow(color: SyntexPalette.lavender.opacity(0.25), radius: 20)
                PixelAvatarView(config: avatar, size: 148)
            }
            .offset(y: previewBounce ? -7 : 0)
            .animation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true), value: previewBounce)
            .onAppear { DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { previewBounce = true } }
            .padding(.bottom, 24)

            ScrollView {
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: 4),
                    spacing: 14
                ) {
                    ForEach(types, id: \.self) { type in
                        if type == .photo {
                            PhotosPicker(selection: $selectedItem, matching: .images) {
                                avatarCell(type: type, selected: avatar.type == .photo)
                            }
                            .buttonStyle(.plain)
                            .onChange(of: selectedItem) { _, newItem in
                                Task {
                                    guard let data = try? await newItem?.loadTransferable(type: Data.self),
                                          let uiImage = UIImage(data: data) else { return }
                                    let size = CGSize(width: 300, height: 300)
                                    let renderer = UIGraphicsImageRenderer(size: size)
                                    let resized = renderer.image { _ in
                                        uiImage.draw(in: CGRect(origin: .zero, size: size))
                                    }
                                    avatar.type = .photo
                                    avatar.photoData = resized.jpegData(compressionQuality: 0.7) ?? data
                                }
                            }
                        } else {
                            avatarCell(type: type, selected: avatar.type == type)
                                .onTapGesture {
                                    avatar.type = type
                                    avatar.photoData = nil
                                }
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
            }

            Button { onDone() } label: {
                Text("Looks great!")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .tint(SyntexPalette.lavender)
            .padding(.horizontal, 24)
            .padding(.top, 8)
            .padding(.bottom, 36)
        }
        .background {
            ZStack {
                SyntexPalette.background
                PixelDriftBackground()
            }
            .ignoresSafeArea()
        }
    }

    private func avatarCell(type: PixelAvatarType, selected: Bool) -> some View {
        VStack(spacing: 6) {
            if type == .photo {
                if let data = avatar.photoData, let ui = UIImage(data: data), avatar.type == .photo {
                    Image(uiImage: ui)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 56, height: 56)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                } else {
                    Image(systemName: "photo.badge.plus")
                        .font(.system(size: 26))
                        .foregroundStyle(SyntexPalette.lavender)
                        .frame(width: 56, height: 56)
                }
            } else {
                PixelAvatarView(config: AvatarConfig(type: type), size: 56)
            }
            Text(type.label)
                .font(.caption2)
                .foregroundStyle(selected ? SyntexPalette.lavender : .white.opacity(0.6))
        }
        .frame(maxWidth: .infinity)
        .padding(8)
        .background(
            selected ? SyntexPalette.lavender.opacity(0.15) : SyntexPalette.card,
            in: RoundedRectangle(cornerRadius: 14)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(selected ? SyntexPalette.lavender : .clear, lineWidth: 1.5)
        )
    }
}

// MARK: - Pixel Avatar View

struct PixelAvatarView: View {
    let config: AvatarConfig
    var size: CGFloat = 120

    var body: some View {
        if config.type == .photo, let data = config.photoData, let ui = UIImage(data: data) {
            Image(uiImage: ui)
                .resizable()
                .scaledToFill()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.15))
        } else {
            let sprite = PixelSprite.sprite(for: config.type)
            Canvas { context, canvasSize in
                let pw = canvasSize.width / 16
                let ph = canvasSize.height / 16
                for (row, line) in sprite.pixels.enumerated() {
                    for (col, ch) in line.enumerated() {
                        guard ch != ".", let color = sprite.palette[ch] else { continue }
                        let rect = CGRect(
                            x: Double(col) * pw,
                            y: Double(row) * ph,
                            width: pw,
                            height: ph
                        )
                        context.fill(Path(rect), with: .color(color))
                    }
                }
            }
            .frame(width: size, height: size)
        }
    }
}

// MARK: - Pixel Sprite Data

struct PixelSprite {
    let pixels: [String]
    let palette: [Character: Color]

    static func sprite(for type: PixelAvatarType) -> PixelSprite {
        switch type {
        case .girl:   return girl
        case .boy:    return boy
        case .cat:    return cat
        case .dog:    return dog
        case .dragon: return dragon
        case .flower: return flower
        case .photo:  return girl
        }
    }

    // Pink strawberry girl with red outfit
    static let girl = PixelSprite(
        pixels: [
            "....HHHHHHHH....",
            "...HHHHHHHHHH...",
            "..HRRHHHHRRHHH..",
            "..HHHHHHHHHHHH..",
            "...HHHHHHHHHH...",
            "....SSSSSSSS....",
            "...SSSSSSSSSS...",
            "...SSESSSESSS...",
            "...SSSSSSSSSS...",
            "....SPSSSSPS....",
            "....SSSSSSSS....",
            "....WWWWWWWW....",
            "...RRWWWWWWRR...",
            "...RRRRRRRRRR...",
            "...OOOOOOOOOO...",
            "....OOOOOOOO...."
        ],
        palette: [
            "H": Color(red: 0.96, green: 0.59, blue: 0.72),
            "R": Color(red: 0.85, green: 0.15, blue: 0.20),
            "S": Color(red: 0.96, green: 0.82, blue: 0.72),
            "E": Color(red: 0.20, green: 0.10, blue: 0.05),
            "P": Color(red: 0.95, green: 0.70, blue: 0.78),
            "W": Color(red: 0.95, green: 0.95, blue: 0.95),
            "O": Color(red: 0.95, green: 0.60, blue: 0.20)
        ]
    )

    // Brown-haired boy with blue outfit
    static let boy = PixelSprite(
        pixels: [
            "................",
            "....BBBBBBBB....",
            "...BBBBBBBBBB...",
            "...BBSSSSSSBB...",
            "...SSSSSSSSSS...",
            "...SSESSSESSS...",
            "...SSSSSSSSSS...",
            "....SSSSSSSS....",
            "....LLLLLLLL....",
            "...LLLLLLLLLL...",
            "..LLLLLLLLLLLL..",
            "...LLLLLLLLLL...",
            "....DDDDDDDD....",
            "....DDDDDDDD....",
            "....DDDDDDDD....",
            "................"
        ],
        palette: [
            "B": Color(red: 0.45, green: 0.28, blue: 0.12),
            "S": Color(red: 0.96, green: 0.82, blue: 0.72),
            "E": Color(red: 0.20, green: 0.10, blue: 0.05),
            "L": Color(red: 0.25, green: 0.50, blue: 0.90),
            "D": Color(red: 0.15, green: 0.25, blue: 0.55)
        ]
    )

    // Orange tabby cat with white chest
    static let cat = PixelSprite(
        pixels: [
            "....OO....OO....",
            "...OOOO..OOOO...",
            "..OPOO....OOPO..",
            "..OOOOOOOOOOOO..",
            "..OOWWWWWWWWOO..",
            "..OOWEWWWWEWOO..",
            "..OOWWWPWWWWOO..",
            "..OOWWWWWWWWOO..",
            "..OOOOOOOOOOOO..",
            "....WWWWWWWW....",
            "...WWWWWWWWWW...",
            "..OOWWWWWWWWOO..",
            "..OOOOOOOOOOOO..",
            "..OOOOOOOOOOOO..",
            "...OOOO..OOOO...",
            "...OOOO..OOOO..."
        ],
        palette: [
            "O": Color(red: 0.88, green: 0.55, blue: 0.20),
            "P": Color(red: 0.95, green: 0.60, blue: 0.70),
            "W": Color(red: 0.95, green: 0.92, blue: 0.85),
            "E": Color(red: 0.15, green: 0.10, blue: 0.05)
        ]
    )

    // Golden retriever dog with floppy ears
    static let dog = PixelSprite(
        pixels: [
            "................",
            "....TTTTTTTT....",
            "DDTTTTTTTTTTTTDD",
            "DDTTTTTTTTTTTTDD",
            "DDTTSSSSSSSSTTDD",
            "DDTTSSESSESSTTDD",
            "DDTTSSSSSSSSTTDD",
            "DDTTSSSNSSSSTTDD",
            "DDTTSSSSSSSSTTDD",
            "DDTTTTTTTTTTTTDD",
            "....TTTTTTTT....",
            "...TTTTTTTTTT...",
            "...TTTTTTTTTT...",
            "....TTTTTTTT....",
            "....TT....TT....",
            "....TT....TT...."
        ],
        palette: [
            "T": Color(red: 0.85, green: 0.68, blue: 0.35),
            "D": Color(red: 0.55, green: 0.35, blue: 0.15),
            "S": Color(red: 0.95, green: 0.88, blue: 0.72),
            "E": Color(red: 0.20, green: 0.12, blue: 0.05),
            "N": Color(red: 0.25, green: 0.12, blue: 0.08)
        ]
    )

    // Green dragon with purple horns and wing spikes
    static let dragon = PixelSprite(
        pixels: [
            "....PP....PP....",
            "...PPGG..GGPP...",
            "..GGGGGGGGGGGG..",
            "..GGGGGGGGGGGG..",
            "..GGEYGGGGYEGG..",
            "..GGGGGGGGGGGG..",
            "..GGGGOOOOGGGG..",
            "PPGGGGGGGGGGGGPP",
            "PPGGGGGGGGGGGGPP",
            "..GGGGGGGGGGGG..",
            "PPGGGGGGGGGGGGPP",
            "..GGGGGGGGGGGG..",
            "...GGGGGGGGGG...",
            "....GGGGGGGG....",
            "....GGGGGGGG....",
            "....GGGGGGGG...."
        ],
        palette: [
            "G": Color(red: 0.25, green: 0.72, blue: 0.42),
            "P": Color(red: 0.58, green: 0.22, blue: 0.82),
            "Y": Color(red: 0.98, green: 0.88, blue: 0.20),
            "E": Color(red: 0.10, green: 0.05, blue: 0.20),
            "O": Color(red: 0.98, green: 0.55, blue: 0.10)
        ]
    )

    // Sunflower with green stem and leaf
    static let flower = PixelSprite(
        pixels: [
            "....YYYY.YYYY...",
            "...YYYYYYYYYY...",
            "..YYBBBBBBBBYY..",
            "YYYYBBBBBBBBYYYY",
            "YYYYBBBBBBBBYYYY",
            "..YYBBBBBBBBYY..",
            "...YYYYYYYYYY...",
            "....YYYY.YYYY...",
            "......GGGG......",
            "......GGGG......",
            "......GGGG......",
            "....GGGGGGGG....",
            "......GGGG......",
            "......GGGG......",
            "......GGGG......",
            "................"
        ],
        palette: [
            "Y": Color(red: 0.98, green: 0.88, blue: 0.10),
            "B": Color(red: 0.65, green: 0.40, blue: 0.15),
            "G": Color(red: 0.25, green: 0.68, blue: 0.28)
        ]
    )
}


// MARK: - Animated Pixel Helpers

struct BurstParticle: Identifiable {
    let id = UUID()
    let color: Color
    let size: CGFloat
    let angle: Double
    let distance: CGFloat
}

struct BouncingAvatarButton: View {
    let config: AvatarConfig
    let action: () -> Void
    @State private var bounce = false

    var body: some View {
        Button(action: action) {
            ZStack {
                RoundedRectangle(cornerRadius: 4)
                    .fill(SyntexPalette.card)
                    .frame(width: 56, height: 56)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(SyntexPalette.deepPurple, lineWidth: 2))
                PixelAvatarView(config: config, size: 48)
            }
        }
        .buttonStyle(.plain)
        .offset(y: bounce ? -4 : 0)
        .onAppear {
            withAnimation(.easeInOut(duration: 0.85).repeatForever(autoreverses: true).delay(0.4)) {
                bounce = true
            }
        }
    }
}

struct PixelDriftBackground: View {
    struct DriftPixel {
        let xFrac: CGFloat
        let startYFrac: CGFloat
        let size: CGFloat
        let color: Color
        let speed: Double
        let phase: Double
    }

    private static let pixels: [DriftPixel] = (0..<30).map { i in
        let fi = Double(i)
        let palette: [Color] = [
            SyntexPalette.lavender.opacity(0.14),
            SyntexPalette.mauve.opacity(0.12),
            SyntexPalette.deepPurple.opacity(0.28),
            SyntexPalette.periwinkle.opacity(0.13),
        ]
        return DriftPixel(
            xFrac: CGFloat((fi * 0.0337 + Double(i % 7) * 0.142).truncatingRemainder(dividingBy: 1)),
            startYFrac: CGFloat((fi * 0.0713).truncatingRemainder(dividingBy: 1)),
            size: [4, 6, 8, 4, 6][i % 5],
            color: palette[i % 4],
            speed: 0.04 + Double(i % 9) * 0.008,
            phase: fi * 0.21
        )
    }

    var body: some View {
        TimelineView(.animation) { ctx in
            Canvas { context, size in
                let t = ctx.date.timeIntervalSinceReferenceDate
                for p in PixelDriftBackground.pixels {
                    var y = p.startYFrac - CGFloat(t * p.speed).truncatingRemainder(dividingBy: 1)
                    if y < -0.02 { y += 1.02 }
                    let x = p.xFrac + CGFloat(sin(t * 0.45 + p.phase * .pi * 2)) * 0.016
                    let rect = CGRect(
                        x: x * size.width, y: y * size.height,
                        width: p.size, height: p.size
                    )
                    context.fill(Path(rect), with: .color(p.color))
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

struct BouncingPixelMascot: View {
    var type: PixelAvatarType = .girl
    var size: CGFloat = 72
    @State private var bounce = false

    var body: some View {
        PixelAvatarView(config: AvatarConfig(type: type), size: size)
            .offset(y: bounce ? -6 : 0)
            .onAppear {
                withAnimation(.easeInOut(duration: 1.0).repeatForever(autoreverses: true)) {
                    bounce = true
                }
            }
    }
}

struct BlinkingPixelCursor: View {
    @State private var visible = true

    var body: some View {
        Rectangle()
            .fill(SyntexPalette.lavender)
            .frame(width: 6, height: 46)
            .opacity(visible ? 1 : 0)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.55).repeatForever(autoreverses: true)) {
                    visible = false
                }
            }
    }
}

// MARK: - Pixel Guide

struct PixelStreakBanner: View {
    @EnvironmentObject private var store: SyntexStore

    private var todayCount: Int {
        let today = Calendar.current.startOfDay(for: Date())
        return store.data.checkIns.filter { $0.timestamp >= today }.count
    }

    var body: some View {
        HStack(spacing: 12) {
            PixelAvatarView(config: AvatarConfig(type: mascotType), size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(titleText)
                    .font(.system(.caption, design: .monospaced).bold())
                    .foregroundStyle(.white)
                Text(subtitleText)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.6))
            }
            Spacer()
            HStack(spacing: 5) {
                ForEach(0..<2, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(i < todayCount ? SyntexPalette.lavender : SyntexPalette.deepPurple)
                        .frame(width: 18, height: 8)
                }
            }
        }
        .padding(12)
        .background(SyntexPalette.card)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(SyntexPalette.deepPurple, lineWidth: 2))
    }

    private var mascotType: PixelAvatarType {
        switch todayCount {
        case 0: return .girl
        case 1: return .boy
        default: return .girl
        }
    }

    private var titleText: String {
        switch todayCount {
        case 0: return "Time to check in!"
        case 1: return "1 / 2 done today."
        default: return "Goal reached!"
        }
    }

    private var subtitleText: String {
        switch todayCount {
        case 0: return "Aim for 2 logs today"
        case 1: return "One more log to go"
        default: return "\(todayCount) logs today — nice work"
        }
    }
}

struct PixelBuddyOverlay: View {
    @EnvironmentObject private var store: SyntexStore
    @State private var showBubble = false
    @State private var bounce = false

    private var todayCount: Int {
        let today = Calendar.current.startOfDay(for: Date())
        return store.data.checkIns.filter { $0.timestamp >= today }.count
    }

    private var hasAlert: Bool {
        let hoursSinceLast: Double = store.data.checkIns.last.map {
            Date().timeIntervalSince($0.timestamp) / 3600
        } ?? 999
        return todayCount == 0 || (todayCount < 2 && hoursSinceLast > 4)
    }

    private var buddyType: PixelAvatarType {
        if store.cognitiveLoad > 70 || store.sensoryLoad > 70 { return .dragon }
        if todayCount >= 2 { return .girl }
        return .boy
    }

    private var bubbleMessage: String {
        let hoursSinceLast: Double = store.data.checkIns.last.map {
            Date().timeIntervalSince($0.timestamp) / 3600
        } ?? 999

        if todayCount == 0 {
            return "Hey! Log your\nload today."
        } else if todayCount == 1 && hoursSinceLast > 4 {
            return "Time for your\nsecond log!"
        } else if todayCount >= 2 {
            return "All logged up\ntoday! Nice."
        } else if store.cognitiveLoad > 70 {
            return "Load looks high!\nLog how you feel."
        } else {
            return "You're tracking\nwell today!"
        }
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            if showBubble {
                Text(bubbleMessage)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.leading)
                    .lineSpacing(2)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(SyntexPalette.card)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(SyntexPalette.lavender, lineWidth: 1.5))
                    .transition(.asymmetric(
                        insertion: .scale(scale: 0.8, anchor: .bottomTrailing).combined(with: .opacity),
                        removal: .scale(scale: 0.8, anchor: .bottomTrailing).combined(with: .opacity)
                    ))
            }

            ZStack(alignment: .topTrailing) {
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.65)) {
                        showBubble.toggle()
                    }
                } label: {
                    ZStack {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(SyntexPalette.card)
                            .frame(width: 54, height: 54)
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(
                                showBubble ? SyntexPalette.lavender : SyntexPalette.deepPurple,
                                lineWidth: 2
                            ))
                        PixelAvatarView(config: AvatarConfig(type: buddyType), size: 46)
                    }
                }
                .buttonStyle(.plain)
                .offset(y: bounce ? -4 : 0)

                if hasAlert {
                    Circle()
                        .fill(Color(red: 0.98, green: 0.88, blue: 0.10))
                        .frame(width: 11, height: 11)
                        .overlay(Circle().stroke(SyntexPalette.background, lineWidth: 1.5))
                        .offset(x: 3, y: -3)
                }
            }
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 1.0).repeatForever(autoreverses: true).delay(0.6)) {
                bounce = true
            }
            if todayCount == 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.7)) {
                        showBubble = true
                    }
                }
            }
        }
    }
}

// MARK: - Avatar Picker Sheet

struct AvatarPickerSheet: View {
    @EnvironmentObject private var store: SyntexStore
    @Environment(\.dismiss) private var dismiss
    @State private var avatar = AvatarConfig()

    var body: some View {
        AvatarBuilderView(avatar: $avatar) {
            store.data.avatar = avatar
            dismiss()
        }
        .onAppear {
            avatar = store.data.avatar ?? AvatarConfig()
        }
    }
}

struct ContentView_Previews: PreviewProvider {
    static var previews: some View {
        ContentView()
            .environmentObject(SyntexStore())
    }
}
