import Foundation
import MultipeerConnectivity
import SwiftUI

/// 局域网点对点同步（无需 iCloud 账号）：定期交换全量快照，接收端按 modifiedAt 合并。
final class LANSyncEngine: NSObject, ObservableObject {
    @Published private(set) var statusText: String = "未连接"
    @Published private(set) var peerCount: Int = 0
    @Published private(set) var lastSyncAt: Date?

    // Discovery and invitations can arrive on separate framework queues. Access to
    // peer state, the timer, and UI callbacks is serialized on the main thread.
    private static let serviceType = "easytodo-sync"
    private static let instance = UUID().uuidString
    private static let inviteTimeout: TimeInterval = 20
    private static let retryDelay: TimeInterval = 6
    private var nearby: [MCPeerID: String] = [:]
    private var retryAfter: [MCPeerID: TimeInterval] = [:]
    private let session: MCSession
    private let advertiser: MCNearbyServiceAdvertiser
    private let browser: MCNearbyServiceBrowser
    private var timer: Timer?

    var snapshotProvider: (() -> Data?)?
    var snapshotHandler: ((Data) -> Void)?

    override init() {
        let peerID = MCPeerID(displayName: SnapshotCodec.deviceName)
        session = MCSession(peer: peerID, securityIdentity: nil, encryptionPreference: .required)
        advertiser = MCNearbyServiceAdvertiser(peer: peerID, discoveryInfo: ["instance": Self.instance],
                                             serviceType: Self.serviceType)
        browser = MCNearbyServiceBrowser(peer: peerID, serviceType: Self.serviceType)
        super.init()
        session.delegate = self
        advertiser.delegate = self
        browser.delegate = self
    }

    func start() {
        guard timer == nil else { return }
        advertiser.startAdvertisingPeer()
        browser.startBrowsingForPeers()
        onMain { self.statusText = "正在搜索附近的设备…" }
        timer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            self?.inviteAvailablePeers()
            self?.pushSnapshotIfPossible()
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        nearby.removeAll()
        retryAfter.removeAll()
        advertiser.stopAdvertisingPeer()
        browser.stopBrowsingForPeers()
        session.disconnect()
        onMain { self.statusText = "已停止"; self.peerCount = 0 }
    }

    func pushSnapshotIfPossible() {
        guard !session.connectedPeers.isEmpty else { return }
        guard let data = snapshotProvider?() else { return }
        try? session.send(data, toPeers: session.connectedPeers, with: .reliable)
    }

    private func onMain(_ block: @escaping () -> Void) {
        if Thread.isMainThread { block() } else { DispatchQueue.main.async(execute: block) }
    }

    private func inviteAvailablePeers() {
        let now = ProcessInfo.processInfo.systemUptime
        for (peer, instance) in nearby {
            // Both current peers discover one another. Exactly one initiates even
            // when both devices have the same display name.
            guard instance.isEmpty || Self.instance < instance else { continue }
            guard !session.connectedPeers.contains(peer), now >= (retryAfter[peer] ?? 0) else { continue }
            retryAfter[peer] = now + Self.inviteTimeout + Self.retryDelay
            browser.invitePeer(peer, to: session, withContext: nil, timeout: Self.inviteTimeout)
        }
    }

    private func refreshStatus() {
        let peers = session.connectedPeers.map { $0.displayName }
        peerCount = peers.count
        if !peers.isEmpty { statusText = "已连接：" + peers.joined(separator: "、") }
        else { statusText = nearby.isEmpty ? "正在搜索附近的设备…" : "已发现附近设备，正在连接…" }
    }
}

extension LANSyncEngine: MCSessionDelegate {
    func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        onMain {
            guard self.timer != nil else { return }
            let now = ProcessInfo.processInfo.systemUptime
            switch state {
            case .connecting:
                self.retryAfter[peerID] = now + Self.inviteTimeout + Self.retryDelay
            case .notConnected:
                if self.nearby[peerID] != nil {
                    self.retryAfter[peerID] = max(self.retryAfter[peerID] ?? 0, now + Self.retryDelay)
                } else {
                    self.retryAfter.removeValue(forKey: peerID)
                }
            case .connected:
                self.retryAfter.removeValue(forKey: peerID)
                self.pushSnapshotIfPossible()
            @unknown default: break
            }
            self.refreshStatus()
        }
    }

    func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        onMain {
            guard self.timer != nil else { return }
            self.snapshotHandler?(data)
            self.lastSyncAt = Date()
            self.refreshStatus()
        }
    }

    func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {}
    func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {}
    func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {}
}

extension LANSyncEngine: MCNearbyServiceAdvertiserDelegate {
    func advertiser(_ advertiser: MCNearbyServiceAdvertiser,
                    didReceiveInvitationFromPeer peerID: MCPeerID,
                    withContext context: Data?,
                    invitationHandler: @escaping (Bool, MCSession?) -> Void) {
        onMain {
            guard self.timer != nil, !self.session.connectedPeers.contains(peerID) else {
                invitationHandler(false, nil)
                return
            }
            self.retryAfter[peerID] = ProcessInfo.processInfo.systemUptime + Self.inviteTimeout + Self.retryDelay
            invitationHandler(true, self.session)
        }
    }
}

extension LANSyncEngine: MCNearbyServiceBrowserDelegate {
    func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID, withDiscoveryInfo info: [String: String]?) {
        onMain {
            guard self.timer != nil else { return }
            let instance = info?["instance"] ?? ""
            guard instance != Self.instance else { return }
            let newDiscovery = self.nearby.updateValue(instance, forKey: peerID) == nil
            if newDiscovery && instance.isEmpty {
                // Old builds always invite on discovery. Give that invitation time
                // to arrive before we try the old wire protocol ourselves.
                let earliest = ProcessInfo.processInfo.systemUptime + Self.retryDelay
                self.retryAfter[peerID] = max(self.retryAfter[peerID] ?? 0, earliest)
            }
            self.inviteAvailablePeers()
            self.refreshStatus()
        }
    }

    func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {
        onMain {
            guard self.timer != nil else { return }
            self.nearby.removeValue(forKey: peerID)
            self.retryAfter.removeValue(forKey: peerID)
            self.refreshStatus()
        }
    }
}
