import Combine
import Foundation
import NetworkExtension
import UIKit

enum CaptureFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case errors = "Errors"
    case json = "JSON"
    case https = "HTTPS"
    case get = "GET"
    case post = "POST"

    var id: String { rawValue }

    func matches(_ capture: Capture) -> Bool {
        switch self {
        case .all:
            return true
        case .errors:
            return capture.hasError
        case .json:
            return capture.isJSONResponse || capture.isJSONRequest
        case .https:
            return capture.isHTTPS
        case .get:
            return capture.method.uppercased() == "GET"
        case .post:
            return capture.method.uppercased() == "POST"
        }
    }
}

/// User-defined domains to focus on, applied on top of `CaptureFilter` and search.
struct DomainFilter: Codable, Equatable {
    private(set) var domains: [String] = []
    /// `nil` shows every domain.
    private(set) var selected: String?

    var title: String {
        domains.isEmpty ? "Add domain" : (selected ?? "All domains")
    }

    /// All domains -> each saved domain in order -> all domains.
    mutating func selectNext() {
        guard let selected, let index = domains.firstIndex(of: selected) else {
            selected = domains.first
            return
        }
        self.selected = index + 1 < domains.count ? domains[index + 1] : nil
    }

    mutating func selectAll() {
        selected = nil
    }

    /// Adds a domain, or replaces `old`. Returns false if it is invalid or already saved.
    mutating func save(_ input: String, replacing old: String? = nil) -> Bool {
        guard let domain = Self.normalize(input) else { return false }
        if domain == old { return true }
        guard !domains.contains(domain) else { return false }
        if let old, let index = domains.firstIndex(of: old) {
            domains[index] = domain
            if selected == old { selected = domain }
        } else {
            domains.append(domain)
        }
        return true
    }

    mutating func remove(_ domain: String) {
        domains.removeAll { $0 == domain }
        if selected == domain { selected = nil }
    }

    /// Plain suffix match (no dot boundary) so `api.example.com`, `abc-example.com`
    /// and `abcexample.com` all match `example.com`. Any `:port` is ignored.
    func matches(host: String) -> Bool {
        guard let selected else { return true }
        let name = host.lowercased().split(separator: ":").first ?? ""
        return name.hasSuffix(selected)
    }

    /// Reduces a pasted URL or `*.example.com` to `example.com`; nil if it is not a domain.
    static func normalize(_ input: String) -> String? {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let scheme = text.range(of: "://") {
            text = String(text[scheme.upperBound...])
        }
        text = String(text.prefix { !"/?#:".contains($0) })
        text = String(text.drop { "*.".contains($0) })
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789-.")
        guard text.contains("."), !text.hasSuffix("."), text.allSatisfy(allowed.contains) else {
            return nil
        }
        return text
    }
}

@MainActor
final class CaptureStore: ObservableObject {
    let tunnel = TunnelManager()

    @Published private(set) var captures: [Capture] = []
    @Published private(set) var sessions: [CaptureSession] = []
    @Published private(set) var favorites: [FavoriteCapture] = []
    @Published private(set) var activeSessionID: UUID?

    @Published var searchText: String = ""
    @Published var selectedFilter: CaptureFilter = .all
    @Published var domainFilter = CaptureStore.loadDomainFilter() {
        didSet {
            UserDefaults.standard.set(try? JSONEncoder().encode(domainFilter), forKey: Self.domainFilterKey)
        }
    }
    @Published private(set) var isStartingVPN: Bool = false
    @Published private(set) var proxyLog: String = ""
    @Published private(set) var isLoadingLog: Bool = false

    private var refreshTimer: Timer?
    private var cancellables: Set<AnyCancellable> = []
    private var shouldStartFreshSession: Bool = false
    private var isRefreshingCaptures: Bool = false
    private var favoriteIDs: Set<String> = []

    private static let domainFilterKey = "domainFilter"

    private static func loadDomainFilter() -> DomainFilter {
        UserDefaults.standard.data(forKey: domainFilterKey)
            .flatMap { try? JSONDecoder().decode(DomainFilter.self, from: $0) } ?? DomainFilter()
    }

    init() {
        sessions = HistoryPersistence.loadSessions()
        favorites = HistoryPersistence.loadFavorites()
        favoriteIDs = Set(favorites.map(\.id))

        tunnel.objectWillChange
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        tunnel.$status
            .removeDuplicates()
            .sink { [weak self] status in
                guard let self else { return }
                Task { @MainActor in
                    await self.handleStatusChange(status)
                }
            }
            .store(in: &cancellables)

        startTimer()
    }

    deinit {
        refreshTimer?.invalidate()
    }

    var isEffectivelyConnected: Bool {
        tunnel.status == .connected
    }

    var filteredCaptures: [Capture] {
        captures.filter { capture in
            domainFilter.matches(host: capture.host) && selectedFilter.matches(capture) && capture.matches(query: searchText)
        }
    }

    var errorCount: Int {
        captures.reduce(0) { $0 + ($1.hasError ? 1 : 0) }
    }

    var totalBytes: Int64 {
        captures.reduce(0) { $0 + $1.reqSize + $1.respSize }
    }

    var isFiltered: Bool {
        domainFilter.selected != nil || selectedFilter != .all || !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func count(for filter: CaptureFilter) -> Int {
        captures.reduce(0) { $0 + (domainFilter.matches(host: $1.host) && filter.matches($1) ? 1 : 0) }
    }

    func resetFilters() {
        domainFilter.selectAll()
        selectedFilter = .all
        searchText = ""
    }

    // MARK: - VPN Control

    func setVPNEnabled(_ enabled: Bool) {
        let currentlyActive = isEffectivelyConnected || tunnel.isConnectedOrConnecting
        guard enabled != currentlyActive else { return }
        Haptics.impact(.medium)
        if !enabled {
            shouldStartFreshSession = false
            tunnel.disconnect()
            return
        }
        shouldStartFreshSession = true
        isStartingVPN = true
        Task { @MainActor in
            await tunnel.connect()
            isStartingVPN = false
        }
    }

    private func handleStatusChange(_ status: NEVPNStatus) async {
        switch status {
        case .connected:
            if shouldStartFreshSession {
                shouldStartFreshSession = false
                _ = await tunnel.sendMessage("__clear_captures__")
                captures = []
                beginSession(startedAt: Date(), initialCaptures: [])
            }
            await refreshCaptures()
        case .disconnected, .invalid:
            finalizeActiveSession()
        default:
            break
        }
    }

    // MARK: - Captures & Sessions

    func refreshCaptures() async {
        guard tunnel.status == .connected, !isRefreshingCaptures else { return }
        isRefreshingCaptures = true
        defer { isRefreshingCaptures = false }

        let lastID = captures.first?.id ?? 0
        guard let data = await tunnel.sendMessage("__captures_since__:\(lastID)") else { return }
        guard let decoded = try? JSONDecoder().decode([Capture].self, from: data), !decoded.isEmpty else {
            return
        }
        let existingIDs = Set(captures.map(\.id))
        let fresh = decoded.filter { !existingIDs.contains($0.id) }
        guard !fresh.isEmpty else { return }

        var merged = fresh + captures
        if merged.count > 500 {
            merged.removeSubrange(500...)
        }
        captures = merged
        syncCapturesToActiveSession(merged)
    }

    private func beginSession(startedAt: Date, initialCaptures: [Capture]) {
        finalizeActiveSession()
        let session = CaptureSession(
            id: UUID(),
            startedAt: startedAt,
            endedAt: nil,
            captures: initialCaptures
        )
        activeSessionID = session.id
        sessions.insert(session, at: 0)
        HistoryPersistence.saveSessions(sessions)
    }

    private func syncCapturesToActiveSession(_ decoded: [Capture]) {
        if let activeID = activeSessionID,
           let idx = sessions.firstIndex(where: { $0.id == activeID }) {
            sessions[idx].captures = decoded
            HistoryPersistence.saveSessions(sessions)
        } else if !decoded.isEmpty {
            let inferredStart = decoded.last?.parsedDate ?? Date()
            beginSession(startedAt: inferredStart, initialCaptures: decoded)
        }
    }

    private func finalizeActiveSession() {
        guard let activeID = activeSessionID else { return }
        activeSessionID = nil
        if let idx = sessions.firstIndex(where: { $0.id == activeID }) {
            if sessions[idx].captures.isEmpty {
                sessions.remove(at: idx)
            } else {
                sessions[idx].endedAt = Date()
            }
            HistoryPersistence.saveSessions(sessions)
        }
    }

    func deleteSession(_ session: CaptureSession) async {
        Haptics.impact(.light)
        let isDeletingActive = (session.id == activeSessionID)
        sessions.removeAll { $0.id == session.id }
        if isDeletingActive {
            activeSessionID = nil
            captures = []
            if tunnel.status == .connected {
                _ = await tunnel.sendMessage("__clear_captures__")
            }
        }
        HistoryPersistence.saveSessions(sessions)
    }

    func deleteSessions(at offsets: IndexSet) {
        let targets = offsets.compactMap { index -> CaptureSession? in
            guard sessions.indices.contains(index) else { return nil }
            return sessions[index]
        }
        Task {
            for target in targets {
                await deleteSession(target)
            }
        }
    }

    func clearAllSessions() async {
        Haptics.impact(.light)
        sessions = []
        activeSessionID = nil
        captures = []
        if tunnel.status == .connected {
            _ = await tunnel.sendMessage("__clear_captures__")
        }
        HistoryPersistence.saveSessions(sessions)
    }

    // MARK: - Favorites

    func isFavorite(_ capture: Capture) -> Bool {
        favoriteIDs.contains(capture.fingerprint)
    }

    @discardableResult
    func toggleFavorite(_ capture: Capture) -> Bool {
        let key = capture.fingerprint
        Haptics.selection()
        if favoriteIDs.contains(key) {
            favoriteIDs.remove(key)
            favorites.removeAll { $0.id == key }
            HistoryPersistence.saveFavorites(favorites)
            return false
        } else {
            favoriteIDs.insert(key)
            let entry = FavoriteCapture(capture: capture, savedAt: Date())
            favorites.insert(entry, at: 0)
            HistoryPersistence.saveFavorites(favorites)
            return true
        }
    }

    func removeFavorite(_ favorite: FavoriteCapture) {
        Haptics.impact(.light)
        favoriteIDs.remove(favorite.id)
        favorites.removeAll { $0.id == favorite.id }
        HistoryPersistence.saveFavorites(favorites)
    }

    func removeFavorites(at offsets: IndexSet) {
        Haptics.impact(.light)
        let removedIDs = offsets.compactMap { index -> String? in
            guard favorites.indices.contains(index) else { return nil }
            return favorites[index].id
        }
        for id in removedIDs {
            favoriteIDs.remove(id)
        }
        favorites.remove(atOffsets: offsets)
        HistoryPersistence.saveFavorites(favorites)
    }

    func clearAllFavorites() {
        Haptics.impact(.light)
        favoriteIDs.removeAll()
        favorites = []
        HistoryPersistence.saveFavorites(favorites)
    }

    // MARK: - Proxy Logs

    func fetchProxyLog() async {
        guard tunnel.status == .connected else {
            proxyLog = ""
            return
        }
        isLoadingLog = true
        defer { isLoadingLog = false }
        if let data = await tunnel.sendMessage("__log__") {
            proxyLog = String(decoding: data, as: UTF8.self)
        }
    }

    func clearProxyLog() async {
        Haptics.impact(.light)
        guard tunnel.status == .connected else { return }
        _ = await tunnel.sendMessage("__clear_log__")
        proxyLog = ""
    }

    private func startTimer() {
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                await self?.refreshCaptures()
            }
        }
    }
}

enum Haptics {
    static func impact(_ style: UIImpactFeedbackGenerator.FeedbackStyle = .light) {
        let generator = UIImpactFeedbackGenerator(style: style)
        generator.impactOccurred()
    }

    static func selection() {
        let generator = UISelectionFeedbackGenerator()
        generator.selectionChanged()
    }

    static func success() {
        let generator = UINotificationFeedbackGenerator()
        generator.notificationOccurred(.success)
    }
}
