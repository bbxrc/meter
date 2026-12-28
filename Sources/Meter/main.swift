import AppKit
import Charts
import Combine
import Network
import QuartzCore
import ServiceManagement
import SwiftUI
import UserNotifications

struct Provider: Hashable, Codable, Identifiable {
    let id: String
    let name: String

    static let claude = Provider(id: "Claude", name: "Claude")
    static let codex = Provider(id: "Codex", name: "Codex")
    static let grokBot = Provider(id: "GrokBot", name: "Grok Bot")
    static let antigravity = Provider(id: "Antigravity", name: "Gemini Antigravity")
    static let gemini = Provider(id: "Gemini", name: "Gemini")
    static let grok = Provider(id: "Grok", name: "Grok")
    static let cursor = Provider(id: "Cursor", name: "Cursor")
    static let chatGPT = Provider(id: "ChatGPT", name: "ChatGPT")
    static let presets: [Provider] = [.claude, .codex, .grokBot, .antigravity, .gemini, .grok, .cursor, .chatGPT]

    func tint(dark: Bool) -> Color {
        if self == .claude {
            return dark ? Color(red: 1, green: 0.70, blue: 0.53)
                        : Color(red: 0.55, green: 0.24, blue: 0.14)
        }
        if self == .codex {
            return dark ? Color(red: 0.49, green: 0.91, blue: 0.76)
                        : Color(red: 0.09, green: 0.39, blue: 0.31)
        }
        return dark ? Color(red: 0.87, green: 0.79, blue: 1)
                    : Color(red: 0.31, green: 0.18, blue: 0.52)
    }

    var logo: NSImage? {
        Bundle.main.url(forResource: id, withExtension: "png").flatMap(NSImage.init(contentsOf:))
    }

    var automaticSource: String? {
        switch self {
        case .claude: return "Signed-in Claude Code"
        case .codex: return "Signed-in Codex"
        case .grokBot: return "Grok Bot desktop cache"
        case .antigravity: return "Signed-in Antigravity CLI"
        case .gemini: return "Signed-in Gemini CLI"
        case .cursor: return "Signed-in Cursor app"
        case .grok: return "Signed-in Grok CLI"
        default: return nil
        }
    }

    var source: URL? {
        switch self {
        case .claude: return URL(string: "https://claude.ai/settings/usage")
        case .codex: return URL(string: "https://chatgpt.com/codex/settings/usage")
        case .antigravity: return URL(string: "https://www.antigravity.google/docs/cli/commands/usage/")
        case .gemini: return URL(string: "https://gemini.google.com/")
        case .grok: return URL(string: "https://grok.com/")
        case .cursor: return URL(string: "https://cursor.com/dashboard")
        case .chatGPT: return URL(string: "https://chatgpt.com/")
        default: return nil
        }
    }
}

private enum MeterProfile {
    static let smokeTest = CommandLine.arguments.contains("--smoke-test")
    private static let suite = "local.meter.app.smoke." + UUID().uuidString
    static let defaults = smokeTest ? UserDefaults(suiteName: suite)! : .standard

    static func finishSmokeTest() {
        defaults.removePersistentDomain(forName: suite)
    }
}

final class MeterState: ObservableObject {
    private var pendingRefresh = false
    private var automaticRefreshTimer: Timer?
    private var lastAutomaticAttempt = Date.distantPast
    private let connectivity = NWPathMonitor()
    private var wakeObserver: NSObjectProtocol?

    func startAutomaticRefresh() {
        guard automaticRefreshTimer == nil, !MeterProfile.smokeTest else { return }
        // Keep polling independent of whether SwiftUI is displaying the expanded island.
        let timer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            self?.refreshAutomatically()
        }
        automaticRefreshTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.refreshAutomatically(force: true) }
        connectivity.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            DispatchQueue.main.async { self?.refreshAutomatically(force: true) }
        }
        connectivity.start(queue: DispatchQueue(label: "local.meter.connectivity"))
        refreshAutomatically(force: true)
    }

    func refreshAutomatically(force: Bool = false) {
        guard !MeterProfile.smokeTest, !refreshing else { return }
        let stale = providers.contains { provider in
            guard provider.automaticSource != nil else { return false }
            guard let snapshot = snapshots[provider] else { return true }
            return Date().timeIntervalSince(snapshot.captured) >= 300
        }
        // Retry missing/stale readings every minute; successful readings every five minutes.
        let interval: TimeInterval = stale ? 60 : 300
        guard Date().timeIntervalSince(lastAutomaticAttempt) >= (force ? 10 : interval) else { return }
        refresh()
    }
    private let loginConfiguredKey = "meter.loginItemConfigured"
    private let loginItem = SMAppService.mainApp
    let loginItemAvailable: Bool = {
        let folder = Bundle.main.bundleURL.resolvingSymlinksInPath().deletingLastPathComponent().path
        let userApplications = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications").resolvingSymlinksInPath().path
        return !MeterProfile.smokeTest && (folder == "/Applications" || folder == userApplications)
    }()
    @Published private(set) var launchesAtLogin = false
    @Published private(set) var loginItemMessage: String?

    func configureLoginItem() {
        guard loginItemAvailable else { return }
        if !MeterProfile.defaults.bool(forKey: loginConfiguredKey) && loginItem.status == .notRegistered {
            setLaunchAtLogin(true)
        } else {
            refreshLoginItemStatus()
            if launchesAtLogin { MeterProfile.defaults.set(true, forKey: loginConfiguredKey) }
        }
    }

    func refreshLoginItemStatus() {
        guard loginItemAvailable else { return }
        let status = loginItem.status
        launchesAtLogin = status == .enabled || status == .requiresApproval
        loginItemMessage = status == .requiresApproval
            ? "Allow Meter in System Settings → General → Login Items."
            : nil
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        guard loginItemAvailable else { return }
        do {
            if enabled { try loginItem.register() }
            else { try loginItem.unregister() }
            MeterProfile.defaults.set(true, forKey: loginConfiguredKey)
            refreshLoginItemStatus()
        } catch {
            refreshLoginItemStatus()
            if loginItemMessage == nil {
                loginItemMessage = "Couldn’t change the login item. Check System Settings → General → Login Items."
            }
        }
    }

    @Published var expanded = false
    @Published var snapshots: [Provider: QuotaSnapshot] = [:]
    @Published var refreshing = false
    @Published private(set) var claudeError: String?
    @Published private(set) var antigravityError: String?
    @Published private(set) var geminiError: String?
    @Published private(set) var accountErrors: [Provider: String] = [:]
    @Published var managing = false
    @Published var widgetSettings = false
    @Published var arrangingProviders = false
    @Published private(set) var pillIDs: [String] = [] {
        didSet { MeterProfile.defaults.set(pillIDs, forKey: "meter.pillProviders") }
    }

    var pillProviders: [Provider] {
        pillIDs.prefix(4).compactMap { id in providers.first { $0.id == id } }
    }
    @Published var overviewContentHeight: CGFloat = 0
    static let collapseDelayRange = 1...600
    @Published var collapseDelay = MeterProfile.defaults.object(forKey: "meter.collapseDelay")
        .flatMap { $0 as? Int }.map { min(collapseDelayRange.upperBound, max(collapseDelayRange.lowerBound, $0)) }
        ?? 20 {
        didSet { MeterProfile.defaults.set(collapseDelay, forKey: "meter.collapseDelay") }
    }
    @Published var displays: [IslandDisplay] = []
    @Published var anchor = MeterProfile.defaults.string(forKey: "meter.anchor")
        .flatMap(IslandAnchor.init(rawValue:)) ?? .top {
        didSet { MeterProfile.defaults.set(anchor.rawValue, forKey: "meter.anchor") }
    }
    @Published var orientation = MeterProfile.defaults.string(forKey: "meter.orientation")
        .flatMap(PillOrientation.init(rawValue:)) ?? .automatic {
        didSet { MeterProfile.defaults.set(orientation.rawValue, forKey: "meter.orientation") }
    }
    @Published var displayID = MeterProfile.defaults.string(forKey: "meter.display") ?? "" {
        didSet { MeterProfile.defaults.set(displayID, forKey: "meter.display") }
    }

    var verticalPill: Bool {
        orientation == .vertical || (orientation == .automatic && anchor.prefersVertical)
    }
    @Published private(set) var history = MeterProfile.defaults.data(forKey: "meter.quotaHistory")
        .flatMap { try? JSONDecoder().decode([String: [QuotaSnapshot]].self, from: $0) } ?? [:]
    @Published private(set) var alerts = Set(MeterProfile.defaults.stringArray(forKey: "meter.quotaAlerts") ?? [])
    @Published var alertPermissionDenied = false
    @Published var providers = MeterProfile.defaults.data(forKey: "meter.providers")
        .flatMap { try? JSONDecoder().decode([Provider].self, from: $0) }
        ?? [.claude, .codex, .grokBot, .antigravity] {
        didSet {
            if let data = try? JSONEncoder().encode(providers) {
                MeterProfile.defaults.set(data, forKey: "meter.providers")
            }
        }
    }

    init() {
        let saved = MeterProfile.defaults.stringArray(forKey: "meter.pillProviders")
        let requested = saved ?? Array(providers.prefix(4)).map(\.id)
        var seen = Set<String>()
        pillIDs = Array(requested.filter { id in
            providers.contains { $0.id == id } && seen.insert(id).inserted
        }.prefix(4))
        if saved != pillIDs {
            MeterProfile.defaults.set(pillIDs, forKey: "meter.pillProviders")
        }
    }

    func toggle(_ provider: Provider) {
        var seen = Set(MeterProfile.defaults.stringArray(forKey: "meter.detectedProviders") ?? [])
        seen.insert(provider.id)
        MeterProfile.defaults.set(Array(seen), forKey: "meter.detectedProviders")
        if providers.contains(provider) {
            providers.removeAll { $0 == provider }
            pillIDs.removeAll { $0 == provider.id }
        } else {
            providers.append(provider)
            if pillIDs.count < 4 { pillIDs.append(provider.id) }
        }
    }

    func togglePill(_ provider: Provider) {
        if pillIDs.contains(provider.id) {
            pillIDs.removeAll { $0 == provider.id }
        } else if pillIDs.count < 4, providers.contains(provider) {
            pillIDs.append(provider.id)
        }
    }

    func move(_ provider: Provider, by offset: Int, inPill: Bool) {
        let order = inPill ? pillProviders : providers
        guard let index = order.firstIndex(of: provider), order.indices.contains(index + offset) else { return }
        if inPill {
            pillIDs.swapAt(index, index + offset)
        } else {
            providers.swapAt(index, index + offset)
        }
    }

    func lastReading(_ provider: Provider) -> QuotaSnapshot? {
        snapshots[provider] ?? history[provider.id]?.last
    }

    func isStale(_ provider: Provider, snapshot: QuotaSnapshot) -> Bool {
        let maximumAge: TimeInterval = provider == .grokBot ? 30 * 60 : 15 * 60
        return snapshots[provider] == nil || now.timeIntervalSince(snapshot.captured) >= maximumAge
    }

    private func discoverProviders() {
        let detected = ProviderDiscovery.availableIDs()
        var seen = Set(MeterProfile.defaults.stringArray(forKey: "meter.detectedProviders") ?? [])
        for id in ProviderDiscovery.newlyDetected(detected, seen: seen) {
            if let provider = Provider.presets.first(where: { $0.id == id }), !providers.contains(provider) {
                providers.append(provider)
                if pillIDs.count < 4 { pillIDs.append(id) }
            }
            seen.insert(id)
        }
        MeterProfile.defaults.set(Array(seen), forKey: "meter.detectedProviders")
    }

    func loadLocalSnapshots() {
        if providers.contains(.claude), let snapshot = QuotaSource.claudeSnapshot() {
            accept(snapshot, for: .claude)
        }
        if providers.contains(.grokBot) {
            if let snapshot = QuotaSource.grokBotSnapshot() {
                accept(snapshot, for: .grokBot)
            } else if snapshots[.grokBot] != nil {
                snapshots.removeValue(forKey: .grokBot)
            }
        }
    }

    func refresh(_ only: Provider? = nil) {
        discoverProviders()
        loadLocalSnapshots()
        guard !refreshing else {
            pendingRefresh = true
            return
        }
        lastAutomaticAttempt = Date()
        refreshing = true
        let group = DispatchGroup()
        let queue = DispatchQueue.global(qos: .utility)
        if providers.contains(.claude) && (only == nil || only == .claude) {
            queue.async(group: group) {
                let result = QuotaSource.claudeUsage()
                DispatchQueue.main.async {
                    self.claudeError = result.message
                    if let snapshot = result.snapshot { self.accept(snapshot, for: .claude) }
                }
            }
        }
        if providers.contains(.antigravity) && (only == nil || only == .antigravity) {
            queue.async(group: group) {
                let result = QuotaSource.antigravityUsage()
                DispatchQueue.main.async {
                    self.antigravityError = result.message
                    if let snapshot = result.snapshot { self.accept(snapshot, for: .antigravity) }
                }
            }
        }
        if providers.contains(.gemini) && (only == nil || only == .gemini) {
            queue.async(group: group) {
                let result = QuotaSource.geminiUsage()
                DispatchQueue.main.async {
                    self.geminiError = result.message
                    if let snapshot = result.snapshot { self.accept(snapshot, for: .gemini) }
                }
            }
        }
        let accounts: [(Provider, () -> QuotaSource.ClaudeResult)] = [
            (.cursor, QuotaSource.cursorUsage), (.grok, QuotaSource.grokUsage)
        ]
        for (provider, read) in accounts where providers.contains(provider) && (only == nil || only == provider) {
            queue.async(group: group) {
                let result = read()
                DispatchQueue.main.async {
                    self.accountErrors[provider] = result.message
                    if let snapshot = result.snapshot { self.accept(snapshot, for: provider) }
                }
            }
        }
        let readers: [(Provider, () -> QuotaSnapshot?)] = [(.codex, QuotaSource.codexSnapshot)]
        for (provider, read) in readers where providers.contains(provider) && (only == nil || only == provider) {
            queue.async(group: group) {
                if let snapshot = read() {
                    DispatchQueue.main.async { self.accept(snapshot, for: provider) }
                }
            }
        }
        group.notify(queue: .main) {
            self.now = Date()
            self.refreshing = false
            if self.pendingRefresh {
                self.pendingRefresh = false
                self.refresh()
            }
        }
    }

    private func accept(_ snapshot: QuotaSnapshot, for provider: Provider) {
        let previous = snapshots[provider] ?? history[provider.id]?.last
        guard (snapshots[provider]?.captured ?? .distantPast) < snapshot.captured else { return }
        snapshots[provider] = snapshot
        guard providers.contains(provider), (previous?.captured ?? .distantPast) < snapshot.captured else { return }
        let cutoff = Date().addingTimeInterval(-7 * 86400)
        history[provider.id] = Array(((history[provider.id] ?? []) + [snapshot])
            .filter { $0.captured >= cutoff }.suffix(2200))
        if let data = try? JSONEncoder().encode(history) {
            MeterProfile.defaults.set(data, forKey: "meter.quotaHistory")
        }
        if alerts.contains(provider.id), let previous,
           let window = snapshot.windows.first(where: { window in
               window.percent >= 90 && previous.windows.contains {
                   $0.title == window.title && $0.percent < 90 && $0.resetsAt == window.resetsAt
               }
           }) {
            let content = UNMutableNotificationContent()
            content.title = "\(provider.name) quota is low"
            content.body = "\(window.title) has \(100 - window.percent)% left."
            UNUserNotificationCenter.current().add(UNNotificationRequest(
                identifier: "\(provider.id)-\(window.title)-\(window.resetsAt ?? 0)",
                content: content, trigger: nil
            ))
        }
    }

    func setAlerts(_ enabled: Bool, for provider: Provider) {
        if !enabled {
            alerts.remove(provider.id)
            MeterProfile.defaults.set(Array(alerts), forKey: "meter.quotaAlerts")
            return
        }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { granted, _ in
            DispatchQueue.main.async {
                self.alertPermissionDenied = !granted
                if granted {
                    self.alerts.insert(provider.id)
                    MeterProfile.defaults.set(Array(self.alerts), forKey: "meter.quotaAlerts")
                }
            }
        }
    }

    @Published var pinned = MeterProfile.defaults.object(forKey: "meter.pinned") as? Bool ?? true {
        didSet { MeterProfile.defaults.set(pinned, forKey: "meter.pinned") }
    }
    @Published var now = Date()
    @Published var detail: Provider?

}

private struct OverviewHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

struct Island: View {
    @ObservedObject var state: MeterState
    var resize: () -> Void
    var checkForUpdates: () -> Void = {}
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let localClock = Timer.publish(every: 5, tolerance: 1, on: .main, in: .common).autoconnect()

    private var theme: DaylightTheme { DaylightTheme(date: state.now) }
    private let clock = Timer.publish(every: 15, tolerance: 2, on: .main, in: .common).autoconnect()

    private var contentTransition: AnyTransition {
        guard !reduceMotion else { return .identity }
        return .asymmetric(
            insertion: .opacity.animation(.easeOut(duration: 0.20).delay(0.07)),
            removal: .opacity.animation(.easeIn(duration: 0.12))
        )
    }

    private var shell: RoundedRectangle {
        RoundedRectangle(cornerRadius: state.expanded ? 21 : 22)
    }

    var body: some View {
        Group {
            if state.expanded {
                expanded.transition(contentTransition)
            } else {
                Button {
                    state.expanded = true
                } label: {
                    let layout = state.verticalPill ? AnyLayout(VStackLayout(spacing: 8))
                                                    : AnyLayout(HStackLayout(spacing: 16))
                    layout {
                        ForEach(Array(state.pillProviders.enumerated()), id: \.element.id) { index, provider in
                            if index > 0 {
                                Rectangle().fill(theme.line)
                                    .frame(width: state.verticalPill ? 23 : 1,
                                           height: state.verticalPill ? 1 : 15)
                            }
                            badge(provider)
                        }
                        if state.pillProviders.isEmpty {
                            Image(systemName: "gauge.with.dots.needle.50percent")
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("Show Meter")
                .buttonStyle(UsagePressStyle())
                .transition(contentTransition)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.32), value: state.expanded)
        .buttonStyle(.plain)
        .foregroundStyle(theme.ink)
        .environment(\.colorScheme, theme.isDark ? .dark : .light)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(shell)
        .overlay {
            if !state.expanded {
                overviewCards
                    .frame(width: 296)
                    .fixedSize(horizontal: false, vertical: true)
                    .hidden()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .onPreferenceChange(OverviewHeight.self) { height in
            let measured = ceil(height)
            if measured > 0, measured != state.overviewContentHeight {
                state.overviewContentHeight = measured
            }
        }
        .background {
            theme.sky
                .overlay { if !state.expanded { theme.glass } }
                .clipShape(shell)
                .overlay { shell.strokeBorder(theme.border) }
        }
        .padding(4)
        .onReceive(localClock) { _ in if !MeterProfile.smokeTest { state.loadLocalSnapshots() } }
        .onReceive(clock) { state.now = $0 }
        .onChange(of: state.expanded) { _ in resize() }
        .onChange(of: state.detail) { _ in resize() }
        .onChange(of: state.managing) { _ in resize() }
        .onChange(of: state.widgetSettings) { _ in resize() }
        .onChange(of: state.anchor) { _ in resize() }
        .onChange(of: state.orientation) { _ in resize() }
        .onChange(of: state.displayID) { _ in resize() }
        .onChange(of: state.providers) { _ in resize() }
        .onChange(of: state.pillIDs) { _ in resize() }
        .onChange(of: state.arrangingProviders) { _ in resize() }
        .onChange(of: state.overviewContentHeight) { _ in resize() }
    }

    private func logo(_ provider: Provider, size: CGFloat) -> some View {
        Group {
            if let icon = provider.logo {
                Image(nsImage: icon).resizable().scaledToFit()
            } else {
                Text(provider.name.prefix(1).uppercased())
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(provider.tint(dark: theme.isDark))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(theme.control, in: RoundedRectangle(cornerRadius: 4))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private func badge(_ provider: Provider) -> some View {
        let snapshot = state.lastReading(provider)
        let stale = snapshot.map { state.isStale(provider, snapshot: $0) } ?? false
        let tightest = snapshot?.tightestWindow(at: state.now)
        let percent = stale ? nil : tightest.map { 100 - $0.percent }
        let description: String
        if let percent, let tightest {
            let reset = tightest.reset.map { " · Resets " + $0.formatted(date: .abbreviated, time: .shortened) } ?? ""
            description = "\(tightest.title) · \(percent)% left" + reset
        } else if stale {
            description = "Stale reading"
        } else if snapshot != nil {
            description = "Awaiting refresh"
        } else {
            description = emptyStatus(provider)
        }
        let layout = state.verticalPill ? AnyLayout(VStackLayout(spacing: 2))
                                        : AnyLayout(HStackLayout(spacing: 4))
        return layout {
            ZStack {
                QuotaRing(remaining: percent, tint: quotaTint(provider, remaining: percent),
                          track: theme.line, lineWidth: 1.7)
                logo(provider, size: 14)
            }
            .frame(width: 22, height: 22)
            QuotaNumber(value: percent)
                .foregroundStyle(percent == nil ? theme.muted : theme.ink)
        }
        .font(.system(size: 13, weight: .semibold))
        .help("\(provider.name) · \(description)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(provider.name)
        .accessibilityValue(description)
    }

    private var expanded: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                if state.detail == nil && !state.managing && !state.widgetSettings {
                    Image(nsImage: NSApplication.shared.applicationIconImage)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 24, height: 24)
                        .accessibilityHidden(true)
                }
                Text(state.arrangingProviders ? "Provider layout" : state.widgetSettings ? "Widget settings" :
                     (state.managing ? "Providers" : (state.detail.map(\.name) ?? "Meter")))
                    .font(.system(size: 17, weight: .bold, design: .rounded))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if state.detail == nil && !state.managing && !state.widgetSettings {
                    toolbarButton("gearshape", label: "Widget settings") { state.widgetSettings = true }
                    toolbarButton("plus", label: "Add providers") { state.managing = true }
                    toolbarButton("arrow.clockwise", label: "Refresh usage") { state.refresh() }
                        .disabled(state.refreshing)
                    toolbarButton(state.pinned ? "pin.fill" : "pin",
                                  label: state.pinned ? "Turn off Always on Top" : "Turn on Always on Top",
                                  active: state.pinned) { state.pinned.toggle() }
                }
                if let provider = state.detail, provider.automaticSource != nil {
                    toolbarButton("arrow.clockwise", label: "Refresh \(provider.name)") { state.refresh(provider) }
                        .disabled(state.refreshing)
                }
                let goBack = state.widgetSettings || state.managing || state.detail != nil
                toolbarButton(goBack ? "chevron.left" : "chevron.up",
                              label: goBack ? "Back" : "Collapse") {
                    if state.arrangingProviders { state.arrangingProviders = false }
                    else if state.widgetSettings { state.widgetSettings = false }
                    else if state.managing { state.managing = false; state.refresh() }
                    else if state.detail != nil { state.detail = nil }
                    else { state.expanded = false }
                }
            }
            .padding(.horizontal, 4)

            Group {
                if state.arrangingProviders {
                    providerLayout
                } else if state.widgetSettings {
                    widgetPreferences
                } else if state.managing {
                    providerSettings
                } else if let provider = state.detail {
                    providerDetail(provider)
                } else {
                    ScrollView {
                        overviewCards
                    }
                }
            }
            .padding(8)
            .background(theme.glass, in: RoundedRectangle(cornerRadius: 14))
            .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(theme.border) }
            .frame(maxHeight: .infinity)
        }
        .padding(10)
    }

    private var overviewCards: some View {
        VStack(spacing: 7) {
            ForEach(state.providers) { card($0) }
            if state.providers.isEmpty {
                Button("Add a provider") { state.managing = true }.padding(12)
            }
        }
        .background {
            GeometryReader { geometry in
                Color.clear.preference(key: OverviewHeight.self, value: geometry.size.height)
            }
        }
    }

    private var widgetPreferences: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("Monitor", selection: $state.displayID) {
                Text("Primary display").tag("")
                ForEach(state.displays) { display in
                    Text(display.name).tag(display.id)
                }
                if !state.displayID.isEmpty && !state.displays.contains(where: { $0.id == state.displayID }) {
                    Text("Disconnected display").tag(state.displayID)
                }
            }
            .pickerStyle(.menu)

            Picker("Position", selection: $state.anchor) {
                ForEach(IslandAnchor.allCases) { anchor in
                    Text(anchor.rawValue).tag(anchor)
                }
            }
            .pickerStyle(.menu)

            Picker("Pill orientation", selection: $state.orientation) {
                ForEach(PillOrientation.allCases) { orientation in
                    Text(orientation.rawValue).tag(orientation)
                }
            }
            .pickerStyle(.menu)

            HStack {
                Text("Collapse after")
                Spacer()
                TextField("Seconds", value: Binding(
                    get: { state.collapseDelay },
                    set: {
                        state.collapseDelay = min(MeterState.collapseDelayRange.upperBound,
                                                  max(MeterState.collapseDelayRange.lowerBound, $0))
                    }
                ), format: .number.grouping(.never))
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .frame(width: 52)
                .accessibilityLabel("Collapse delay in seconds")
                Text("seconds")
                Stepper("Collapse delay", value: $state.collapseDelay, in: MeterState.collapseDelayRange)
                    .labelsHidden()
            }

            Toggle("Always on top", isOn: $state.pinned)
            Toggle("Launch at Login", isOn: Binding(
                get: { state.loginItemAvailable ? state.launchesAtLogin : true },
                set: { state.setLaunchAtLogin($0) }
            ))
            .disabled(!state.loginItemAvailable)
            if let message = state.loginItemMessage ?? (state.loginItemAvailable ? nil : "Install Meter in Applications to launch it at login.") {
                Text(message).foregroundStyle(theme.muted).fixedSize(horizontal: false, vertical: true)
            }
            Button("Check for Updates…", action: checkForUpdates)
                .foregroundStyle(theme.accent)
            Button {
                state.arrangingProviders = true
            } label: {
                HStack {
                    Text("Provider layout")
                    Spacer()
                    Image(systemName: "chevron.right")
                }
                .padding(7)
                .background(theme.control, in: RoundedRectangle(cornerRadius: 7))
            }
        }
        .font(.system(size: 12))
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { state.refreshLoginItemStatus() }
    }

    private var providerLayout: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                detailSection("Pill · \(state.pillProviders.count) of 4") {
                    if state.pillProviders.isEmpty {
                        Text("Choose providers below.").foregroundStyle(theme.muted)
                    }
                    ForEach(Array(state.pillProviders.enumerated()), id: \.element.id) { index, provider in
                        HStack(spacing: 6) {
                            logo(provider, size: 18)
                            Text(provider.name)
                            Spacer()
                            orderControls(provider, index: index, count: state.pillProviders.count, inPill: true)
                        }
                    }
                }
                detailSection("Cards") {
                    ForEach(Array(state.providers.enumerated()), id: \.element.id) { index, provider in
                        let pinned = state.pillIDs.contains(provider.id)
                        HStack(spacing: 6) {
                            logo(provider, size: 18)
                            Text(provider.name)
                            Spacer()
                            toolbarButton(pinned ? "pin.fill" : "pin",
                                          label: pinned ? "Remove \(provider.name) from pill" : "Show \(provider.name) in pill",
                                          active: pinned) { state.togglePill(provider) }
                                .disabled(!pinned && state.pillProviders.count >= 4)
                            orderControls(provider, index: index, count: state.providers.count, inPill: false)
                        }
                    }
                }
            }
            .padding(3)
        }
        .font(.system(size: 12))
    }

    private func orderControls(_ provider: Provider, index: Int, count: Int, inPill: Bool) -> some View {
        HStack(spacing: 4) {
            toolbarButton("chevron.up", label: "Move \(provider.name) earlier") {
                state.move(provider, by: -1, inPill: inPill)
            }
            .disabled(index == 0)
            toolbarButton("chevron.down", label: "Move \(provider.name) later") {
                state.move(provider, by: 1, inPill: inPill)
            }
            .disabled(index + 1 >= count)
        }
    }

    private var providerSettings: some View {
        ScrollView {
            VStack(spacing: 5) {
                ForEach(Provider.presets + state.providers.filter { !Provider.presets.contains($0) }) { provider in
                    let enabled = state.providers.contains(provider)
                    Button {
                        state.toggle(provider)
                    } label: {
                        HStack {
                            logo(provider, size: 20)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(provider.name).fontWeight(.semibold)
                                Text(provider.automaticSource ?? "Automatic connection unavailable")
                                    .font(.system(size: 10)).foregroundStyle(theme.muted)
                            }
                            Spacer()
                            Image(systemName: enabled ? "checkmark.circle.fill" : "plus.circle")
                        }
                        .padding(7)
                        .contentShape(Rectangle())
                    }
                    .disabled(!enabled && provider.automaticSource == nil)
                    .accessibilityLabel(provider.name)
                    .accessibilityValue(enabled ? "Enabled" : "Disabled")
                }
            }
        }
        .font(.system(size: 12))
    }

    private func toolbarButton(_ symbol: String, label: String, active: Bool = false,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if symbol == "arrow.clockwise" {
                    RefreshGlyph(active: state.refreshing)
                } else {
                    Image(systemName: symbol)
                }
            }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(active ? theme.accent : theme.ink)
                .frame(width: 26, height: 24)
                .background(active ? theme.border : theme.control, in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(UsagePressStyle())
        .help(label)
        .accessibilityLabel(label)
    }

    private func card(_ provider: Provider) -> some View {
        Button {
            state.detail = provider
            state.alertPermissionDenied = false
            state.refreshAutomatically(force: true)
        } label: {
            if let snapshot = state.lastReading(provider), !state.isStale(provider, snapshot: snapshot) {
                liveCard(provider, snapshot: snapshot, navigable: true)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    providerHeader(provider, plan: nil, navigable: true)
                    Text(state.lastReading(provider) == nil ? emptyStatus(provider) : "Stale reading · Open for last value")
                        .font(.system(size: 10)).foregroundStyle(theme.muted)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(cardSurface(provider))
            }
        }
        .buttonStyle(UsagePressStyle())
    }

    private func providerHeader(_ provider: Provider, plan: String?, navigable: Bool) -> some View {
        HStack(spacing: 7) {
            logo(provider, size: 22)
            Text(provider.name).font(.system(size: 14, weight: .semibold))
            Spacer()
            if let plan, !plan.isEmpty {
                Text(plan).font(.system(size: 10)).foregroundStyle(theme.muted)
            }
            if navigable { Image(systemName: "chevron.right").font(.system(size: 9)) }
        }
    }

    private func quotaTint(_ provider: Provider, remaining: Int?) -> Color {
        if let remaining, remaining <= 10 {
            return theme.isDark ? Color(red: 1, green: 0.58, blue: 0.62)
                                : Color(red: 0.64, green: 0.16, blue: 0.24)
        }
        return provider.tint(dark: theme.isDark)
    }

    private func cardSurface(_ provider: Provider) -> some View {
        let shape = RoundedRectangle(cornerRadius: 15)
        return shape.fill(theme.control)
            .overlay {
                shape.fill(LinearGradient(
                    colors: [provider.tint(dark: theme.isDark).opacity(theme.isDark ? 0.14 : 0.08), .clear],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                ))
            }
            .overlay { shape.strokeBorder(theme.border.opacity(0.6)) }
    }

    private func liveCard(_ provider: Provider, snapshot: QuotaSnapshot, navigable: Bool = false) -> some View {
        let stale = state.isStale(provider, snapshot: snapshot)
        let primary = stale ? nil : snapshot.tightestWindow(at: state.now)
        return VStack(alignment: .leading, spacing: 9) {
            if navigable {
                providerHeader(provider, plan: snapshot.plan, navigable: true)
                if let primary {
                    quotaHero(provider, window: primary)
                        .transition(.opacity)
                }
            }

            ForEach(Array(snapshot.windows.enumerated()), id: \.offset) { _, window in
                if !navigable || window.title != primary?.title || window.resetsAt != primary?.resetsAt {
                    quotaRow(provider, window: window, stale: stale, showLastValue: !navigable)
                }
                if !navigable, !stale, (window.reset ?? .distantFuture) > state.now,
                   let usage = snapshot.recentUsage(for: window, history: state.history[provider.id] ?? []) {
                    Text("\(usage.points) percentage points used in \(usage.minutes) min")
                        .foregroundStyle(theme.muted)
                }
            }

            Text("Updated \(snapshot.captured, style: .relative) ago")
                .font(.system(size: 10))
                .foregroundStyle(theme.muted)
        }
        .font(.system(size: 11))
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardSurface(provider))
    }

    private func quotaHero(_ provider: Provider, window: QuotaWindow) -> some View {
        let remaining = 100 - window.percent
        return HStack(spacing: 14) {
            ZStack {
                QuotaRing(remaining: remaining, tint: quotaTint(provider, remaining: remaining),
                          track: theme.line, lineWidth: 4)
                QuotaNumber(value: remaining)
                    .font(.system(size: 18, weight: .semibold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                    .padding(7)
            }
            .frame(width: 61, height: 61)
            .accessibilityLabel("\(remaining) percent left")

            VStack(alignment: .leading, spacing: 4) {
                Text(window.title).font(.system(size: 15, weight: .semibold, design: .rounded))
                Text(remaining <= 10 ? "Low quota" : "Remaining quota")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(remaining <= 10 ? quotaTint(provider, remaining: remaining) : theme.muted)
                if let reset = window.reset {
                    resetLabel(reset)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func quotaRow(_ provider: Provider, window: QuotaWindow, stale: Bool, showLastValue: Bool) -> some View {
        let expired = (window.reset ?? .distantFuture) <= state.now
        let remaining = 100 - window.percent
        let status = expired || stale ? (state.refreshing ? "Reconnecting…" : "Last reading · auto-retry") : nil
        let active = status == nil
        let tint = quotaTint(provider, remaining: remaining)
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(window.title).fontWeight(.medium)
                Spacer()
                if let reset = window.reset, active { resetLabel(reset) }
                if let status {
                    Text(showLastValue ? "\(remaining)% left · \(status)" : status)
                        .foregroundStyle(theme.muted)
                } else {
                    HStack(spacing: 3) {
                        QuotaNumber(value: remaining)
                        Text("left")
                    }
                    .fontWeight(.semibold)
                    .foregroundStyle(tint)
                }
            }
            GeometryReader { geometry in
                Capsule().fill(theme.line)
                    .overlay(alignment: .leading) {
                        Capsule().fill(tint.gradient)
                            .frame(width: active ? geometry.size.width * CGFloat(remaining) / 100 : 0)
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.6), value: remaining)
                    }
            }
            .frame(height: 5)
            .accessibilityHidden(true)
        }
    }

    private func resetLabel(_ reset: Date) -> some View {
        Label {
            Text(reset, style: .relative)
        } icon: {
            Image(systemName: "clock.arrow.circlepath")
        }
        .font(.system(size: 10))
        .foregroundStyle(theme.muted)
        .accessibilityHint("Time until reset")
    }

    private func emptyStatus(_ provider: Provider) -> String {
        if provider.automaticSource == nil { return "Automatic connection unavailable" }
        if state.refreshing { return "Checking usage…" }
        if provider == .claude, let error = state.claudeError { return error }
        if provider == .antigravity, let error = state.antigravityError { return error }
        if provider == .gemini, let error = state.geminiError { return error }
        if let error = state.accountErrors[provider] { return error }
        return provider == .grokBot ? "Open Grok Bot → Settings → Usage" : "Check your \(provider.name) sign-in"
    }

    private func providerDetail(_ provider: Provider) -> some View {
        let snapshot = state.lastReading(provider)
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                detailSection("Account") {
                    Text(provider.automaticSource ?? "Automatic connection unavailable")
                    if let plan = snapshot?.plan, !plan.isEmpty { Text(plan).foregroundStyle(theme.muted) }
                    providerLink(provider)
                }

                detailSection("Rate limits") {
                    if let snapshot { liveCard(provider, snapshot: snapshot) }
                    else { Text(emptyStatus(provider)).foregroundStyle(theme.muted) }
                    if snapshot != nil {
                        let error = provider == .claude ? state.claudeError :
                            provider == .gemini ? state.geminiError :
                            provider == .antigravity ? state.antigravityError : state.accountErrors[provider]
                        if let error { Text(error).foregroundStyle(theme.muted) }
                    }
                    if provider == .grokBot {
                        Text("Updates when Grok Bot saves a fresh reading. Open Settings → Usage in Grok Bot to check it.")
                            .foregroundStyle(theme.muted)
                    }
                }

                if provider.automaticSource != nil {
                    detailSection("History · Last 7 days") {
                        quotaHistory(provider)
                    }
                    detailSection("Notifications") {
                        Toggle("Notify when 10% is left", isOn: Binding(
                            get: { state.alerts.contains(provider.id) },
                            set: { state.setAlerts($0, for: provider) }
                        ))
                        if state.alertPermissionDenied {
                            Text("Allow Meter notifications in System Settings.").foregroundStyle(theme.muted)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(3)
        }
        .font(.system(size: 12))
    }

    private func detailSection<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).fontWeight(.semibold).foregroundStyle(theme.muted)
            VStack(alignment: .leading, spacing: 7, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(theme.control, in: RoundedRectangle(cornerRadius: 9))
        }
    }

    @ViewBuilder
    private func quotaHistory(_ provider: Provider) -> some View {
        let cutoff = state.now.addingTimeInterval(-7 * 86400)
        let snapshots = (state.history[provider.id] ?? []).filter { $0.captured >= cutoff }
        if snapshots.count < 2 {
            Text("History appears after two readings.").foregroundStyle(theme.muted)
        } else {
            Chart {
                ForEach(snapshots, id: \.captured) { snapshot in
                    ForEach(snapshot.windows, id: \.title) { window in
                        LineMark(x: .value("Updated", snapshot.captured),
                                 y: .value("Remaining", 100 - window.percent))
                            .foregroundStyle(by: .value("Limit", window.title))
                    }
                }
            }
            .chartYScale(domain: 0...100)
            .chartYAxis {
                AxisMarks(position: .trailing, values: [0, 50, 100]) { value in
                    AxisGridLine()
                    AxisValueLabel { if let percent = value.as(Int.self) { Text("\(percent)%") } }
                }
            }
            .frame(height: 116)
            .accessibilityLabel("Quota remaining over time")
        }
    }

    @ViewBuilder
    private func providerLink(_ provider: Provider) -> some View {
        if let source = provider.source {
            Link("Open \(provider.name) ↗", destination: source).foregroundStyle(theme.accent)
        } else if provider == .grokBot {
            Button("Open Grok Bot ↗") {
                if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.anysphere.sand") {
                    NSWorkspace.shared.openApplication(at: url, configuration: .init())
                }
            }
            .foregroundStyle(theme.accent)
        }
    }

}

final class MeterPanel: NSPanel {
    var onInteraction: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown, .leftMouseUp, .leftMouseDragged,
             .rightMouseDown, .rightMouseUp, .rightMouseDragged,
             .otherMouseDown, .otherMouseUp, .otherMouseDragged,
             .mouseMoved, .scrollWheel, .keyDown, .keyUp:
            onInteraction?()
        default:
            break
        }
        super.sendEvent(event)
    }
}

final class MeterApp: NSObject, NSApplicationDelegate {
    private let state = MeterState()
    private var panel: MeterPanel!
    private var item: NSStatusItem!
    private var pinItem: NSMenuItem!
    private var pinObserver: AnyCancellable?
    private var expansionObserver: AnyCancellable?
    private var collapseDelayObserver: AnyCancellable?
    private var idleTimer: Timer?
    private var positionedDisplayID: String?
    private var targetFrame: NSRect?
    private var positionScheduled = false
    private var checkUpdateItem: NSMenuItem!
    private var availableRelease: MeterRelease?
    private var updateInProgress = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        panel = MeterPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                           backing: .buffered, defer: false)
        panel.level = state.pinned ? .floating : .normal
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.acceptsMouseMovedEvents = true
        panel.onInteraction = { [weak self] in
            guard let self, self.state.expanded else { return }
            self.restartIdleTimer()
        }
        expansionObserver = state.$expanded.removeDuplicates().sink { [weak self] expanded in
            if expanded { self?.restartIdleTimer() }
            else { self?.idleTimer?.invalidate() }
        }
        collapseDelayObserver = state.$collapseDelay.removeDuplicates().dropFirst().sink { [weak self] seconds in
            guard let self, self.state.expanded else { return }
            self.restartIdleTimer(after: seconds)
        }
        let content = NSHostingView(rootView: Island(state: state, resize: { [weak self] in
            self?.schedulePosition()
        }, checkForUpdates: { [weak self] in
            self?.checkForUpdates()
        }))
        content.sizingOptions = []
        panel.contentView = content

        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "gauge.with.dots.needle.50percent",
                                     accessibilityDescription: "Meter")
        let menu = NSMenu()
        let show = NSMenuItem(title: "Show Meter", action: #selector(showIsland), keyEquivalent: "")
        show.target = self
        menu.addItem(show)
        let hide = NSMenuItem(title: "Hide Meter", action: #selector(hideIsland), keyEquivalent: "")
        hide.target = self
        menu.addItem(hide)
        pinItem = NSMenuItem(title: "Always on Top", action: #selector(togglePin), keyEquivalent: "")
        pinItem.target = self
        menu.addItem(pinItem)
        pinObserver = state.$pinned.sink { [weak self] pinned in
            self?.panel.level = pinned ? .floating : .normal
            self?.pinItem.state = pinned ? .on : .off
        }
        let settings = NSMenuItem(title: "Widget Settings…", action: #selector(showSettings), keyEquivalent: "")
        settings.target = self
        menu.addItem(settings)
        let refresh = NSMenuItem(title: "Refresh Usage", action: #selector(refreshUsage), keyEquivalent: "")
        refresh.target = self
        menu.addItem(refresh)
        checkUpdateItem = NSMenuItem(title: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "")
        checkUpdateItem.target = self
        menu.addItem(checkUpdateItem)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Meter", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu

        NotificationCenter.default.addObserver(self, selector: #selector(screenChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        screenChanged()
        panel.orderFrontRegardless()
        if MeterProfile.smokeTest {
            state.expanded = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [self] in
                let expanded = panel.isVisible && state.expanded && panel.frame.height > 48
                collapseIsland()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [self] in
                    let collapsed = panel.isVisible && !state.expanded && panel.frame == targetFrame
                    MeterProfile.finishSmokeTest()
                    if expanded && collapsed { print("Meter launched, expanded, and collapsed with isolated preferences.") }
                    exit(expanded && collapsed ? 0 : 1)
                }
            }
            return
        }
        state.configureLoginItem()
        state.startAutomaticRefresh()
        checkAutomatically()
        Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            self?.checkAutomatically()
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        state.refreshAutomatically()
        if state.widgetSettings { state.refreshLoginItemStatus() }
    }

    private func checkAutomatically() {
        let last = MeterProfile.defaults.object(forKey: "meter.lastUpdateCheck") as? Date ?? .distantPast
        guard Date().timeIntervalSince(last) >= 24 * 3600 else { return }
        queryUpdates(showResult: false)
    }

    @objc private func checkForUpdates() {
        if let release = availableRelease { offerUpdate(release) }
        else { queryUpdates(showResult: true) }
    }

    private func queryUpdates(showResult: Bool) {
        guard !updateInProgress else { return }
        updateInProgress = true
        checkUpdateItem.title = "Checking for Updates…"
        MeterProfile.defaults.set(Date(), forKey: "meter.lastUpdateCheck")
        DispatchQueue.global(qos: .utility).async {
            let result = Result { try CloudUpdates.check() }
            DispatchQueue.main.async {
                self.updateInProgress = false
                self.checkUpdateItem.title = "Check for Updates…"
                switch result {
                case .success(let release?):
                    self.availableRelease = release
                    self.checkUpdateItem.title = "Install Meter \(release.version)…"
                    if showResult { self.offerUpdate(release) }
                case .success(nil):
                    self.availableRelease = nil
                    if showResult { self.updateMessage("Meter is up to date", "Installed version \(CloudUpdates.installedVersion).") }
                case .failure(let error):
                    if showResult { self.updateMessage("Couldn’t check for updates", error.localizedDescription) }
                }
            }
        }
    }

    private func offerUpdate(_ release: MeterRelease) {
        let alert = NSAlert()
        alert.messageText = "Update Meter to \(release.version)?"
        alert.informativeText = "Meter will download the verified GitHub release and restart after installation."
        alert.addButton(withTitle: "Install and Restart")
        alert.addButton(withTitle: "Later")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn, !updateInProgress else { return }

        updateInProgress = true
        checkUpdateItem.title = "Installing Update…"
        DispatchQueue.global(qos: .utility).async {
            let result = Result { try CloudUpdates.install(release) }
            DispatchQueue.main.async {
                switch result {
                case .success:
                    NSApp.terminate(nil)
                case .failure(let error):
                    self.updateInProgress = false
                    self.checkUpdateItem.title = "Install Meter \(release.version)…"
                    self.updateMessage("Couldn’t install the update", error.localizedDescription)
                }
            }
        }
    }

    private func updateMessage(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    @objc private func showSettings() {
        state.detail = nil
        state.managing = false
        state.arrangingProviders = false
        state.widgetSettings = true
        state.expanded = true
        showIsland()
        restartIdleTimer()
    }

    @objc private func refreshUsage() { state.refresh() }

    @objc private func showIsland() {
        position()
        panel.orderFrontRegardless()
    }

    @objc private func hideIsland() {
        panel.orderOut(nil)
        collapseIsland()
    }

    private func restartIdleTimer(after seconds: Int? = nil) {
        idleTimer?.invalidate()
        let timer = Timer(timeInterval: TimeInterval(seconds ?? state.collapseDelay), repeats: false) { [weak self] _ in
            self?.collapseIsland()
        }
        idleTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func collapseIsland() {
        state.expanded = false
        state.detail = nil
        state.managing = false
        state.widgetSettings = false
        state.arrangingProviders = false
    }

    @objc private func togglePin() { state.pinned.toggle() }

    @objc private func screenChanged() {
        state.displays = NSScreen.screens.enumerated().map { index, screen in
            IslandDisplay(id: screen.meterDisplayID, name: "\(index + 1) · \(screen.localizedName)")
        }
        position()
    }

    private func schedulePosition() {
        guard !positionScheduled else { return }
        positionScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.positionScheduled = false
            self.position()
        }
    }

    private func position() {
        let screens = NSScreen.screens
        guard let screen = screens.first(where: { $0.meterDisplayID == state.displayID }) ?? screens.first else {
            return
        }

        let count = state.pillProviders.count
        let size: CGSize
        if state.expanded {
            // Outer margins, toolbar, spacing, and card container padding.
            let overviewChrome: CGFloat = 80
            let estimatedContent = max(56, CGFloat(state.providers.count) * 145)
            let contentHeight = state.overviewContentHeight > 0 ? state.overviewContentHeight : estimatedContent
            let height = state.arrangingProviders ? 430 : state.widgetSettings ? 410 : state.detail != nil ? 452 :
                state.managing ? 390 : max(136, overviewChrome + contentHeight)
            size = CGSize(width: 340, height: height)
        } else if state.verticalPill {
            size = CGSize(width: 56, height: max(48, 20 + count * 54))
        } else {
            size = CGSize(width: max(164, count * 85 + 24), height: 48)
        }

        let displayID = screen.meterDisplayID
        let target = state.anchor.frame(size: size, in: screen.visibleFrame)
        let animate = panel.isVisible && positionedDisplayID == displayID &&
            !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if animate && targetFrame == target { return }
        positionedDisplayID = displayID
        targetFrame = target
        if animate {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = state.expanded ? 0.34 : 0.29
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.25, 0.75, 0.25, 1)
                panel.animator().setFrame(target, display: true)
            }
        } else if panel.frame != target {
            panel.setFrame(target, display: true)
        }
    }
}

if CommandLine.arguments.dropFirst().first == "--check-provider", CommandLine.arguments.count == 3 {
    let result: QuotaSource.ClaudeResult
    switch CommandLine.arguments[2] {
    case "gemini": result = QuotaSource.geminiUsage()
    case "antigravity": result = QuotaSource.antigravityUsage()
    case "cursor": result = QuotaSource.cursorUsage()
    case "grok": result = QuotaSource.grokUsage()
    default: print("Unknown provider"); exit(2)
    }
    if let snapshot = result.snapshot {
        for window in snapshot.windows { print("\(window.title): \(window.percent)% used") }
    } else {
        print(result.message ?? "Provider unavailable")
        exit(1)
    }
    exit(0)
}

if CommandLine.arguments.dropFirst().first == "--claude-status" {
    QuotaSource.captureClaude()
    exit(0)
}
if CommandLine.arguments.dropFirst().first == "--check-grok-bot" {
    guard let snapshot = QuotaSource.grokBotSnapshot(), let window = snapshot.windows.first else { exit(1) }
    print("Grok Bot weekly: \(window.percent)% used; reset \(window.reset?.ISO8601Format() ?? "unavailable")")
    exit(0)
}
if CommandLine.arguments.dropFirst().first == "--check-claude" {
    guard let snapshot = QuotaSource.refreshClaude() else { exit(1) }
    print(snapshot.windows.map { "\($0.title): \($0.percent)% · reset \($0.reset?.ISO8601Format() ?? "unavailable")" }.joined(separator: "\n"))
    exit(0)
}
if CommandLine.arguments.dropFirst().first == "--check-codex" {
    guard let snapshot = QuotaSource.codexSnapshot() else { exit(1) }
    print(snapshot.windows.map(\.title).joined(separator: ", "))
    exit(0)
}

let app = NSApplication.shared
let delegate = MeterApp()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
