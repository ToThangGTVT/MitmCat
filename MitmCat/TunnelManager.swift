import Combine
import Foundation
import NetworkExtension

@MainActor
final class TunnelManager: ObservableObject {
    static let providerBundleIdentifier = Bundle.main.bundleIdentifier! + ".tunnel"

    @Published private(set) var status: NEVPNStatus = .invalid
    @Published private(set) var lastError: String?

    private var manager: NETunnelProviderManager?
    private var statusObserver: NSObjectProtocol?

    init() {
        statusObserver = NotificationCenter.default.addObserver(
            forName: .NEVPNStatusDidChange,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self else { return }
            let connection = notification.object as? NEVPNConnection
            Task { @MainActor in
                if let connection {
                    self.status = connection.status
                } else {
                    await self.reload()
                }
            }
        }
        Task { await reload() }
    }

    deinit {
        if let statusObserver {
            NotificationCenter.default.removeObserver(statusObserver)
        }
    }

    var isConnectedOrConnecting: Bool {
        switch status {
        case .connected, .connecting, .reasserting:
            return true
        default:
            return false
        }
    }

    var isTransitioning: Bool {
        switch status {
        case .connecting, .disconnecting, .reasserting:
            return true
        default:
            return false
        }
    }

    var statusText: String {
        switch status {
        case .connected: return "Capture Active"
        case .connecting: return "Connecting…"
        case .disconnecting: return "Disconnecting…"
        case .reasserting: return "Reconnecting…"
        case .disconnected: return "Disconnected"
        case .invalid: return "Ready to Capture"
        @unknown default: return "Unknown"
        }
    }

    func clearError() {
        lastError = nil
    }

    func reload() async {
        do {
            let managers = try await NETunnelProviderManager.loadAllFromPreferences()
            if let manager = managers.first(where: {
                ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier
                    == Self.providerBundleIdentifier
            }) {
                self.manager = manager
                self.status = manager.connection.status
            }
            self.lastError = nil
        } catch {
            self.lastError = error.localizedDescription
        }
    }

    func connect() async {
        do {
            let manager = try await loadOrCreateManager()
            let proto = NETunnelProviderProtocol()
            proto.providerBundleIdentifier = Self.providerBundleIdentifier
            proto.serverAddress = "mitmcat"
            proto.username = "mitmcat"
            manager.protocolConfiguration = proto
            manager.localizedDescription = "MitmCat"
            manager.isEnabled = true
            manager.isOnDemandEnabled = false
            try await manager.saveToPreferences()
            try await manager.loadFromPreferences()
            self.manager = manager
            self.status = manager.connection.status
            try manager.connection.startVPNTunnel()
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    func disconnect() {
        manager?.connection.stopVPNTunnel()
    }

    func sendMessage(_ message: String) async -> Data? {
        guard let session = manager?.connection as? NETunnelProviderSession else {
            return nil
        }
        return await withCheckedContinuation { continuation in
            do {
                try session.sendProviderMessage(Data(message.utf8)) { response in
                    continuation.resume(returning: response)
                }
            } catch {
                Task { @MainActor [weak self] in
                    self?.lastError = error.localizedDescription
                }
                continuation.resume(returning: nil)
            }
        }
    }

    private func loadOrCreateManager() async throws -> NETunnelProviderManager {
        let managers = try await NETunnelProviderManager.loadAllFromPreferences()
        if let manager = managers.first(where: {
            ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier
                == Self.providerBundleIdentifier
        }) {
            return manager
        }
        return NETunnelProviderManager()
    }
}
