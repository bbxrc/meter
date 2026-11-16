import AppKit
import Charts
import Combine
import QuartzCore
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

final class MeterState: ObservableObject {
    @Published var expanded = false
    @Published var snapshots: [Provider: QuotaSnapshot] = [:]
    @Published var refreshing = false
    @Published var managing = false
    @Published var widgetSettings = false
    @Published var overviewContentHeight: CGFloat = 0
    static let collapseDelayRange = 1...600
    @Published var collapseDelay = UserDefaults.standard.object(forKey: "meter.collapseDelay")
        .flatMap { $0 as? Int }.map { min(collapseDelayRange.upperBound, max(collapseDelayRange.lowerBound, $0)) }
        ?? 20 {
        didSet { UserDefaults.standard.set(collapseDelay, forKey: "meter.collapseDelay") }
    }
    @Published var displays: [IslandDisplay] = []
    @Published var anchor = UserDefaults.standard.string(forKey: "meter.anchor")
        .flatMap(IslandAnchor.init(rawValue:)) ?? .top {
        didSet { UserDefaults.standard.set(anchor.rawValue, forKey: "meter.anchor") }
    }
    @Published var orientation = UserDefaults.standard.string(forKey: "meter.orientation")
        .flatMap(PillOrientation.init(rawValue:)) ?? .automatic {
        didSet { UserDefaults.standard.set(orientation.rawValue, forKey: "meter.orientation") }
    }
    @Published var displayID = UserDefaults.standard.string(forKey: "meter.display") ?? "" {
        didSet { UserDefaults.standard.set(displayID, forKey: "meter.display") }
    }

    var verticalPill: Bool {
        orientation == .vertical || (orientation == .automatic && anchor.prefersVertical)
    }
    @Published private(set) var history = UserDefaults.standard.data(forKey: "meter.quotaHistory")
        .flatMap { try? JSONDecoder().decode([String: [QuotaSnapshot]].self, from: $0) } ?? [:]
    @Published private(set) var alerts = Set(UserDefaults.standard.stringArray(forKey: "meter.quotaAlerts") ?? [])
    @Published var alertPermissionDenied = false
    @Published var providers = UserDefaults.standard.data(forKey: "meter.providers")
        .flatMap { try? JSONDecoder().decode([Provider].self, from: $0) }
        ?? [.claude, .codex, .grokBot, .antigravity] {
        didSet {
            if let data = try? JSONEncoder().encode(providers) {
                UserDefaults.standard.set(data, forKey: "meter.providers")
            }
        }
    }

    func toggle(_ provider: Provider) {
        if providers.contains(provider) {
            providers.removeAll { $0 == provider }
        } else {
            providers.append(provider)
        }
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
        loadLocalSnapshots()
        guard !refreshing else { return }
        refreshing = true
        let group = DispatchGroup()
        let queue = DispatchQueue.global(qos: .utility)
        let readers: [(Provider, () -> QuotaSnapshot?)] = [(.codex, QuotaSource.codexSnapshot),
                                                          (.claude, QuotaSource.refreshClaude)]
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
            UserDefaults.standard.set(data, forKey: "meter.quotaHistory")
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
            UserDefaults.standard.set(Array(alerts), forKey: "meter.quotaAlerts")
            return
        }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { granted, _ in
            DispatchQueue.main.async {
                self.alertPermissionDenied = !granted
                if granted {
                    self.alerts.insert(provider.id)
                    UserDefaults.standard.set(Array(self.alerts), forKey: "meter.quotaAlerts")
                }
            }
        }
    }

    @Published var pinned = UserDefaults.standard.object(forKey: "meter.pinned") as? Bool ?? true {
        didSet { UserDefaults.standard.set(pinned, forKey: "meter.pinned") }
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let localClock = Timer.publish(every: 5, tolerance: 1, on: .main, in: .common).autoconnect()
    private let refreshClock = Timer.publish(every: 300, tolerance: 15, on: .main, in: .common).autoconnect()

    private var theme: DaylightTheme { DaylightTheme(date: state.now) }
    private let clock = Timer.publish(every: 15, tolerance: 2, on: .main, in: .common).autoconnect()

    private var shell: RoundedRectangle {
        RoundedRectangle(cornerRadius: state.expanded ? 21 : 22)
    }

    var body: some View {
        Group {
            if state.expanded {
                expanded.transition(.opacity)
            } else {
                Button {
                    state.expanded = true
                } label: {
                    let layout = state.verticalPill ? AnyLayout(VStackLayout(spacing: 8))
                                                    : AnyLayout(HStackLayout(spacing: 16))
                    layout {
                        ForEach(Array(state.providers.prefix(4).enumerated()), id: \.element.id) { index, provider in
                            if index > 0 {
                                Rectangle().fill(theme.line)
                                    .frame(width: state.verticalPill ? 23 : 1,
                                           height: state.verticalPill ? 1 : 15)
                            }
                            badge(provider)
                        }
                        if state.providers.isEmpty {
                            Image(systemName: "gauge.with.dots.needle.50percent")
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("Show AI usage")
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: state.expanded)
        .buttonStyle(.plain)
        .foregroundStyle(theme.ink)
        .environment(\.colorScheme, theme.isDark ? .dark : .light)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            theme.sky
                .overlay { if !state.expanded { theme.glass } }
                .clipShape(shell)
                .overlay { shell.strokeBorder(theme.border) }
        }
        .padding(4)
        .onReceive(localClock) { _ in state.loadLocalSnapshots() }
        .onReceive(refreshClock) { _ in state.refresh() }
        .onReceive(clock) { state.now = $0 }
        .onChange(of: state.expanded) { _ in resize() }
        .onChange(of: state.detail) { _ in resize() }
        .onChange(of: state.managing) { _ in resize() }
        .onChange(of: state.widgetSettings) { _ in resize() }
        .onChange(of: state.anchor) { _ in resize() }
        .onChange(of: state.orientation) { _ in resize() }
        .onChange(of: state.displayID) { _ in resize() }
        .onChange(of: state.providers) { _ in resize() }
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
        let active = state.snapshots[provider]?.windows.first {
            $0.label == nil && ($0.reset ?? .distantFuture) > state.now
        } ?? state.snapshots[provider]?.windows.first { ($0.reset ?? .distantFuture) > state.now }
        let percent = active.map { 100 - $0.percent }
        let layout = state.verticalPill ? AnyLayout(VStackLayout(spacing: 2))
                                        : AnyLayout(HStackLayout(spacing: 5))
        return layout {
            logo(provider, size: 17)
            Text(percent.map { "\($0)%" } ?? "—")
                .monospacedDigit()
        }
        .font(.system(size: 13, weight: .semibold))
        .accessibilityLabel(provider.name)
        .accessibilityValue(percent.map { "\($0) percent left" } ?? "No reading")
        .accessibilityElement(children: .ignore)
    }

    private var expanded: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Text(state.widgetSettings ? "Widget settings" :
                     (state.managing ? "Providers" : (state.detail.map(\.name) ?? "AI usage")))
                    .font(.system(size: 15, weight: .bold))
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
                    if state.widgetSettings { state.widgetSettings = false }
                    else if state.managing { state.managing = false; state.refresh() }
                    else if state.detail != nil { state.detail = nil }
                    else { state.expanded = false }
                }
            }
            .padding(.horizontal, 4)

            Group {
                if state.widgetSettings {
                    widgetPreferences
                } else if state.managing {
                    providerSettings
                } else if let provider = state.detail {
                    providerDetail(provider)
                } else {
                    ScrollView {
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
                    .onPreferenceChange(OverviewHeight.self) { height in
                        if height > 0 { state.overviewContentHeight = ceil(height) }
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
        }
        .font(.system(size: 12))
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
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
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(active ? theme.accent : theme.ink)
                .frame(width: 26, height: 24)
                .background(active ? theme.border : theme.control, in: RoundedRectangle(cornerRadius: 7))
        }
        .help(label)
        .accessibilityLabel(label)
    }

    private func card(_ provider: Provider) -> some View {
        Button {
            state.detail = provider
            state.alertPermissionDenied = false
        } label: {
            if let snapshot = state.snapshots[provider] {
                liveCard(provider, snapshot: snapshot, navigable: true)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    providerHeader(provider, plan: nil, navigable: true)
                    Text(emptyStatus(provider)).font(.system(size: 10)).foregroundStyle(theme.muted)
                }
                .padding(10)
                .background(theme.control, in: RoundedRectangle(cornerRadius: 9))
            }
        }
    }

    private func providerHeader(_ provider: Provider, plan: String?, navigable: Bool) -> some View {
        HStack(spacing: 7) {
            logo(provider, size: 19)
            Text(provider.name).font(.system(size: 13, weight: .semibold))
            Spacer()
            if let plan, !plan.isEmpty {
                Text(plan).font(.system(size: 10)).foregroundStyle(theme.muted)
            }
            if navigable { Image(systemName: "chevron.right").font(.system(size: 9)) }
        }
    }

    private func liveCard(_ provider: Provider, snapshot: QuotaSnapshot, navigable: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if navigable { providerHeader(provider, plan: snapshot.plan, navigable: true) }
            ForEach(Array(snapshot.windows.enumerated()), id: \.offset) { _, window in
                let expired = (window.reset ?? .distantFuture) <= state.now
                HStack {
                    Text(window.title)
                    Spacer()
                    if let reset = window.reset, !expired {
                        HStack(spacing: 3) {
                            Image(systemName: "clock.arrow.circlepath").accessibilityHidden(true)
                            Text(reset, style: .relative)
                        }
                        .foregroundStyle(theme.muted)
                        .accessibilityElement(children: .combine)
                        .accessibilityHint("Time until reset")
                    }
                    Text(expired ? "Awaiting update" : "\(100 - window.percent)% left")
                        .monospacedDigit()
                        .foregroundStyle(provider.tint(dark: theme.isDark))
                }
                GeometryReader { geometry in
                    Capsule().fill(theme.line)
                        .overlay(alignment: .leading) {
                            if !expired {
                                Capsule().fill(provider.tint(dark: theme.isDark))
                                    .frame(width: geometry.size.width * CGFloat(100 - window.percent) / 100)
                            }
                        }
                }
                .frame(height: 4)
                .accessibilityHidden(true)
            }
            Text("Updated \(snapshot.captured, style: .relative) ago")
                .foregroundStyle(theme.muted)
        }
        .font(.system(size: 10))
        .padding(10)
        .background(theme.control, in: RoundedRectangle(cornerRadius: 9))
    }

    private func emptyStatus(_ provider: Provider) -> String {
        if provider.automaticSource == nil { return "Automatic connection unavailable" }
        if state.refreshing { return "Checking usage…" }
        return provider == .grokBot ? "Open Grok Bot → Settings → Usage" : "Check your \(provider.name) sign-in"
    }

    private func providerDetail(_ provider: Provider) -> some View {
        let snapshot = state.snapshots[provider]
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
        let content = NSHostingView(rootView: Island(state: state) { [weak self] in
            self?.position()
        })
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
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Meter", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu

        NotificationCenter.default.addObserver(self, selector: #selector(screenChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        screenChanged()
        panel.orderFrontRegardless()
        state.refresh()
    }

    @objc private func showSettings() {
        state.detail = nil
        state.managing = false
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
    }

    @objc private func togglePin() { state.pinned.toggle() }

    @objc private func screenChanged() {
        state.displays = NSScreen.screens.enumerated().map { index, screen in
            IslandDisplay(id: screen.meterDisplayID, name: "\(index + 1) · \(screen.localizedName)")
        }
        position()
    }

    private func position() {
        let screens = NSScreen.screens
        guard let screen = screens.first(where: { $0.meterDisplayID == state.displayID }) ?? screens.first else {
            return
        }

        let count = min(state.providers.count, 4)
        let size: CGSize
        if state.expanded {
            // Outer margins, toolbar, spacing, and card container padding.
            let overviewChrome: CGFloat = 80
            let estimatedContent = max(56, CGFloat(state.providers.count) * 104)
            let contentHeight = state.overviewContentHeight > 0 ? state.overviewContentHeight : estimatedContent
            let height = state.widgetSettings ? 292 : state.detail != nil ? 452 :
                state.managing ? 390 : max(136, overviewChrome + contentHeight)
            size = CGSize(width: 340, height: height)
        } else if state.verticalPill {
            size = CGSize(width: 56, height: max(48, 20 + count * 49))
        } else {
            size = CGSize(width: max(164, count * 77 + 24), height: 48)
        }

        let displayID = screen.meterDisplayID
        let target = state.anchor.frame(size: size, in: screen.visibleFrame)
        let animate = panel.isVisible && positionedDisplayID == displayID &&
            !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        positionedDisplayID = displayID
        guard panel.frame != target else { return }
        if animate {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.24
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                panel.animator().setFrame(target, display: true)
            }
        } else {
            panel.setFrame(target, display: true)
        }
    }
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
