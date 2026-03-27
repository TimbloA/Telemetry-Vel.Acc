//
//  PeerManager.swift
//  Telemetry Vel.Acc
//
//  Created by Adi Timblo on 26/03/2026.
//

import MultipeerConnectivity
import SwiftUI

@Observable
class PeerManager: NSObject {
    // MARK: - Published State

    private(set) var isConnected: Bool = false
    private(set) var connectedPeerName: String?

    // Coach-side received data
    private(set) var receivedStrokePoints: [StrokeDataPoint] = []
    private(set) var receivedLastStroke: StrokeRecord?
    private(set) var receivedStrokes: [StrokeRecord] = []
    private(set) var receivedStrokeCount: Int = 0

    // MARK: - Private State

    private static let serviceType = "rowing-telem"
    private let myPeerID: MCPeerID
    private var session: MCSession?
    private var advertiser: MCNearbyServiceAdvertiser?
    private var browser: MCNearbyServiceBrowser?
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    // MARK: - Init

    override init() {
        #if os(iOS)
        myPeerID = MCPeerID(displayName: UIDevice.current.name)
        #else
        myPeerID = MCPeerID(displayName: ProcessInfo.processInfo.hostName)
        #endif
        encoder.dateEncodingStrategy = .iso8601
        decoder.dateDecodingStrategy = .iso8601
        super.init()
    }

    // MARK: - Rower (Advertise + Send)

    func startAsRower() {
        stopAll()

        let session = MCSession(
            peer: myPeerID,
            securityIdentity: nil,
            encryptionPreference: .none
        )
        session.delegate = self
        self.session = session

        let advertiser = MCNearbyServiceAdvertiser(
            peer: myPeerID,
            discoveryInfo: nil,
            serviceType: Self.serviceType
        )
        advertiser.delegate = self
        advertiser.startAdvertisingPeer()
        self.advertiser = advertiser
    }

    func sendLivePoints(_ points: [StrokeDataPoint], strokeCount: Int) {
        guard let session, !session.connectedPeers.isEmpty else { return }
        let message = PeerMessage(
            livePoints: points,
            completedStroke: nil,
            strokeCount: strokeCount
        )
        guard let data = try? encoder.encode(message) else { return }
        try? session.send(data, toPeers: session.connectedPeers, with: .unreliable)
    }

    func sendCompletedStroke(_ record: StrokeRecord, strokeCount: Int) {
        guard let session, !session.connectedPeers.isEmpty else { return }
        let message = PeerMessage(
            livePoints: nil,
            completedStroke: record,
            strokeCount: strokeCount
        )
        guard let data = try? encoder.encode(message) else { return }
        try? session.send(data, toPeers: session.connectedPeers, with: .reliable)
    }

    // MARK: - Coach (Browse + Receive)

    func startAsCoach() {
        stopAll()
        receivedStrokePoints = []
        receivedLastStroke = nil
        receivedStrokes = []
        receivedStrokeCount = 0

        let session = MCSession(
            peer: myPeerID,
            securityIdentity: nil,
            encryptionPreference: .none
        )
        session.delegate = self
        self.session = session

        let browser = MCNearbyServiceBrowser(
            peer: myPeerID,
            serviceType: Self.serviceType
        )
        browser.delegate = self
        browser.startBrowsingForPeers()
        self.browser = browser
    }

    // MARK: - Stop

    func stopAll() {
        advertiser?.stopAdvertisingPeer()
        advertiser = nil
        browser?.stopBrowsingForPeers()
        browser = nil
        session?.disconnect()
        session = nil
        isConnected = false
        connectedPeerName = nil
    }

    // MARK: - Handle Received Data

    private func handleReceived(_ data: Data) {
        guard let message = try? decoder.decode(PeerMessage.self, from: data) else { return }

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.receivedStrokeCount = message.strokeCount

            if let points = message.livePoints {
                self.receivedStrokePoints = points
            }

            if let stroke = message.completedStroke {
                self.receivedStrokePoints = []
                self.receivedLastStroke = stroke
                self.receivedStrokes.append(stroke)
            }
        }
    }
}

// MARK: - MCSessionDelegate

extension PeerManager: MCSessionDelegate {
    func session(
        _ session: MCSession,
        peer peerID: MCPeerID,
        didChange state: MCSessionState
    ) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            switch state {
            case .connected:
                self.isConnected = true
                self.connectedPeerName = peerID.displayName
            case .notConnected:
                self.isConnected = false
                self.connectedPeerName = nil
            case .connecting:
                break
            @unknown default:
                break
            }
        }
    }

    func session(
        _ session: MCSession,
        didReceive data: Data,
        fromPeer peerID: MCPeerID
    ) {
        handleReceived(data)
    }

    // Unused but required by protocol
    func session(
        _ session: MCSession,
        didReceive stream: InputStream,
        withName streamName: String,
        fromPeer peerID: MCPeerID
    ) {}

    func session(
        _ session: MCSession,
        didStartReceivingResourceWithName resourceName: String,
        fromPeer peerID: MCPeerID,
        with progress: Progress
    ) {}

    func session(
        _ session: MCSession,
        didFinishReceivingResourceWithName resourceName: String,
        fromPeer peerID: MCPeerID,
        at localURL: URL?,
        withError error: Error?
    ) {}
}

// MARK: - MCNearbyServiceAdvertiserDelegate

extension PeerManager: MCNearbyServiceAdvertiserDelegate {
    func advertiser(
        _ advertiser: MCNearbyServiceAdvertiser,
        didReceiveInvitationFromPeer peerID: MCPeerID,
        withContext context: Data?,
        invitationHandler: @escaping (Bool, MCSession?) -> Void
    ) {
        // Auto-accept — only two users
        invitationHandler(true, session)
    }
}

// MARK: - MCNearbyServiceBrowserDelegate

extension PeerManager: MCNearbyServiceBrowserDelegate {
    func browser(
        _ browser: MCNearbyServiceBrowser,
        foundPeer peerID: MCPeerID,
        withDiscoveryInfo info: [String: String]?
    ) {
        // Auto-invite — only two users
        guard let session else { return }
        browser.invitePeer(peerID, to: session, withContext: nil, timeout: 10)
    }

    func browser(
        _ browser: MCNearbyServiceBrowser,
        lostPeer peerID: MCPeerID
    ) {}
}
