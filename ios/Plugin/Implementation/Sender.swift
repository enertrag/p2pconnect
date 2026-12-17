//
//  Sender.swift
//  Plugin
//
//  Created by Philipp Anné on 15.02.23.
//  Copyright © 2023 ENERTRAG SE. All rights reserved.
//

import Foundation
import Capacitor
import MultipeerConnectivity
import SwiftUI

enum SenderState {
    
    case none
    case browsing
    case connecting
    case retrying
    case waitingForVersion
    case waitingForTransferId
    case waitingForCount
    case transmitting
    
}

struct ResourceDescriptor {
    
    var id: String
    var uri: URL
    
}


class Sender: NSObject {
    
    
    var state: SenderState = .none
    
    var plugin: CAPPlugin
    
    var callbackId: String?
    var transferId: String?
    var resources: [ResourceDescriptor]?

    private let maximumConnectionAttempts = 3
    private var connectionAttempt = 0
    private var serviceId: String?
    private var peerId: MCPeerID?
    private var retryWorkItem: DispatchWorkItem?
    
    static let NOT_STARTED = -1
    var currentResourceTransferring = NOT_STARTED
    
    var session: MCSession?
    var browser: MCNearbyServiceBrowser?
    
    var progressModel = TransferProgressModel("")
    var progressView: UIViewController?
    
    var progressObservation: NSKeyValueObservation?
    
    init(_ plugin: CAPPlugin) {
        
        self.plugin = plugin
    }

    func start(_ serviceId: String, transferId: String, resources: [ResourceDescriptor], callbackId: String) {
        
        self.state = .none
        self.callbackId = callbackId
        self.transferId = transferId
        self.resources = resources
        self.serviceId = serviceId
        self.peerId = MCPeerID(displayName: UIDevice.current.name)
        self.connectionAttempt = 0
        self.currentResourceTransferring = Sender.NOT_STARTED

        startConnectionAttempt()
    }

    private func startConnectionAttempt() {
        guard connectionAttempt < maximumConnectionAttempts,
              let peerId = peerId,
              let serviceId = serviceId else {
            state = .none
            failCall(withError: "connectionFailed")
            return
        }

        retryWorkItem = nil
        connectionAttempt += 1
        state = .browsing

        let newSession = MCSession(peer: peerId)
        newSession.delegate = self
        session = newSession

        let newBrowser = MCNearbyServiceBrowser(peer: peerId, serviceType: serviceId)
        newBrowser.delegate = self
        browser = newBrowser

        updateProgress(title: "🔗", progress: 0.0, message: attemptMessage("Connecting..."))
        if progressView == nil {
            createProgressView() {}
        }
        newBrowser.startBrowsingForPeers()
    }

    private func attemptMessage(_ status: String, attempt: Int? = nil) -> String {
        let attemptNumber = attempt ?? connectionAttempt
        let ordinal: String
        switch attemptNumber {
        case 1: ordinal = "1st"
        case 2: ordinal = "2nd"
        default: ordinal = "3rd"
        }
        return "\(ordinal) of \(maximumConnectionAttempts) connection attempts: \(status)"
    }

    private func stopConnection() {
        let activeBrowser = browser
        browser = nil
        activeBrowser?.delegate = nil
        activeBrowser?.stopBrowsingForPeers()

        let activeSession = session
        session = nil
        activeSession?.delegate = nil
        activeSession?.disconnect()
    }

    private func retryConnection(withError error: String) {
        guard state != .none, state != .retrying else {
            return
        }

        state = .retrying
        progressObservation?.invalidate()
        progressObservation = nil
        stopConnection()

        guard connectionAttempt < maximumConnectionAttempts else {
            state = .none
            failCall(withError: error)
            return
        }

        let nextAttempt = connectionAttempt + 1
        updateProgress(
            title: "🔗",
            progress: 0.0,
            message: attemptMessage("Retrying after connection loss...", attempt: nextAttempt)
        )

        let workItem = DispatchWorkItem { [weak self] in
            guard let self = self, self.state == .retrying else {
                return
            }
            self.startConnectionAttempt()
        }
        retryWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: workItem)
    }
    
    func cleanUp() {
        
        CAPLog.print("🐇  CleanUp is called")

        state = .none
        retryWorkItem?.cancel()
        retryWorkItem = nil
        progressObservation?.invalidate()
        progressObservation = nil
        stopConnection()
        
        DispatchQueue.main.async {
            
            CAPLog.print("🐇  Dismissing progress view")
            
            self.progressView?.dismiss(animated: true) {
                CAPLog.print("🐇  Dismissing progress view completed")
            }
            self.progressView = nil
        }
    }
    
    func resolveCall() {
        
        CAPLog.print("🐇  Resolving call")
        
        cleanUp()
        
        state = .none
        
        let call = self.plugin.bridge?.savedCall(withID: callbackId!)
        call?.resolve(["success": true])
        
        self.plugin.bridge?.releaseCall(call!)
    }
    
    func failCall(withError error: String) {
        
        CAPLog.print("🐇  Failing call")
        
        cleanUp()
        
        let call = self.plugin.bridge?.savedCall(withID: callbackId!)
        call?.resolve(["success": false, "error": error])
        
        self.plugin.bridge?.releaseCall(call!)
    }
    
    
    func createProgressView(withCompletionHandler onCompletion: @escaping () -> Void) {
        
        progressModel.progress = 0.0
        progressModel.title = "🔗"
        
        DispatchQueue.main.async {
            
            CAPLog.print("🐇  Creating progress view")
            
            self.progressView = UIHostingController(rootView: TransferProgressView(viewModel: self.progressModel))
            
            self.progressView!.modalPresentationStyle = UIModalPresentationStyle.overCurrentContext
            self.progressView!.modalTransitionStyle = UIModalTransitionStyle.crossDissolve //crossDissolve
            self.progressView!.view?.backgroundColor = .clear
            
            if let plugin = self.plugin as? P2pConnectPlugin {
                plugin.present(self.progressView!, animated: true) {
                    CAPLog.print("🐇  Created progress view")
                    
                    onCompletion()
                }
            } else {
                self.plugin.bridge?.viewController?.present(self.progressView!, animated: true) {
                    CAPLog.print("🐇  Created progress view")
                    
                    onCompletion()
                }
            }
        }
    }
    
    func updateProgress(title: String? = nil, progress: Double, message: String? = nil) {
        
        CAPLog.print("🐇  updateProgress \(title ?? "nil") -> \(progress)")
        
        DispatchQueue.main.async {
            
            if let title = title {
                self.progressModel.title = title
            }
            if let message = message {
                self.progressModel.message = message
            }
            
            self.progressModel.progress = progress
        }
    }
    
    func sendString(_ value: String) {

        CAPLog.print("🐇  sendString = \(value)")

        guard let data = value.data(using: .utf8),
              let activeSession = session,
              !activeSession.connectedPeers.isEmpty else {
            CAPLog.print("🐙  session has no connected peers")
            retryConnection(withError: "connectionFailed")
            return
        }

        do {
            try activeSession.send(data, toPeers: activeSession.connectedPeers, with: .reliable)
        } catch let error {
            CAPLog.print("🐙  session send failed: \(error.localizedDescription)")
            retryConnection(withError: "connectionFailed")
        }
    }
    
    
    func sendTransferId() {
        state = .waitingForTransferId
        updateProgress(progress: 0.5)
        sendString("tid.\(transferId!)")
    }
    
    func sendVersion() {

        state = .waitingForVersion
        updateProgress(title: "🤝", progress: 0.25, message: attemptMessage("Synchronizing..."))
        sendString("ver.1")
    }
    
    func sendFileCount() {
        state = .waitingForCount
        updateProgress(progress: 0.75)
        sendString("cnt.\(resources!.count)")
    }
    
    func cancelSend(withError error: String) {
        
        state = .none

        failCall(withError: error)
    }
    
    func sendNextResource() {
        
        CAPLog.print("🐇  sendNextRessource (\(currentResourceTransferring))")

        guard let resources = resources, !resources.isEmpty else {
            cancelSend(withError: "internalError")
            return
        }
        
        if currentResourceTransferring == Sender.NOT_STARTED {
            currentResourceTransferring = 0
        } else if currentResourceTransferring < resources.count - 1 {
            currentResourceTransferring += 1
        } else {
            
            
            resolveCall()
            return
        }
        
        guard let activeSession = session,
              let peer = activeSession.connectedPeers.first else {
            retryConnection(withError: "connectionFailed")
            return
        }

        updateProgress(title: "📂 \(currentResourceTransferring + 1)/\(resources.count)", progress: 0.0, message: attemptMessage("Transferring..."))

        let resource = resources[currentResourceTransferring]
        let attempt = connectionAttempt
        guard let progress = activeSession.sendResource(at: resource.uri, withName: resource.id, toPeer: peer, withCompletionHandler: { error in
            guard self.connectionAttempt == attempt, self.state == .transmitting else {
                return
            }
            
            self.progressObservation?.invalidate()
            self.progressObservation = nil
            
            if error != nil {
                self.retryConnection(withError: "transferInterrupted")
                return
            }
            
            self.sendNextResource()
        }) else {
            retryConnection(withError: "transferInterrupted")
            return
        }

        progressObservation = progress.observe(\.fractionCompleted) { progress, _ in
          
            self.updateProgress(progress: progress.fractionCompleted)
        }
    }
}



extension Sender: MCNearbyServiceBrowserDelegate {
    
    func browser(_ browser: MCNearbyServiceBrowser,
                  foundPeer peerID: MCPeerID,
                  withDiscoveryInfo info: [String: String]?) {
        
        CAPLog.print("🐇  found peer \(peerID.displayName)")

        guard browser === self.browser,
              self.state == .browsing,
              let activeSession = session else {
            return
        }

        self.state = .connecting
        browser.invitePeer(peerID, to: activeSession, withContext: nil, timeout: 30)
    }
    
    func browser(_ browser: MCNearbyServiceBrowser,
                  lostPeer peerID: MCPeerID) {
        
        CAPLog.print("🐇  lost peer \(peerID.displayName)")
    }
    
    func browser(_ browser: MCNearbyServiceBrowser,
                  didNotStartBrowsingForPeers error: Error) {
        
        CAPLog.print("🐇  browser failed: \(error.localizedDescription)")
        guard browser === self.browser else {
            return
        }
        retryConnection(withError: "browserFailed")
    }
}

extension Sender: MCSessionDelegate {
    
    func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        CAPLog.print("🐇  \(peerID.displayName) didChange state \(state)")

        guard session === self.session else {
            return
        }

        if state == .connected && self.state == .connecting {
            sendVersion()
        } else if state == .notConnected {
            retryConnection(withError: "connectionFailed")
        }
        
    }
    
    func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {

        guard session === self.session else {
            return
        }
        
        let command = String(decoding: data, as: UTF8.self)
        CAPLog.print("🐇  didReceive from \(peerID.displayName) data = \(command)")

        switch state {
            
        case .waitingForVersion:
                
            if command == "ver.accept" {
        
                sendTransferId()
                
            } else { // == "ver.deny"
                
                cancelSend(withError: "versionMismatch")

            }
        case .waitingForTransferId:
            
            if command == "tid.accept" {
                
                sendFileCount()
                
            } else { // == "tid.deny"
                
                cancelSend(withError: "transferDenied")
            }
            
        case .waitingForCount:
            
            if command == "cnt.accept" {
                
                state = .transmitting
                currentResourceTransferring = Sender.NOT_STARTED
                
                sendNextResource()
                
            } else { // should never happen
                
                cancelSend(withError: "internalError")
            }
            
        default:
            CAPLog.print("invalid state") // received data while not waiting for it
            
            cancelSend(withError: "internalError")
        }
        
        
    }
    
    func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {
        
    }
    
    func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {
        
    }
    
    func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {
        
    }
    
    
    
    
    
}
