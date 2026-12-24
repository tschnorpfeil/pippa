import AppKit
import PippaCore
import SwiftUI

/// The question field with files, also in narrow windows.
extension SnapshotArea {
    static let composer = SnapshotArea("composer") {
        let chat = ChatModel.shared, files = [Snapshots.fixture("Rechnung-Oktober.pdf"), Snapshots.fixture("IMG-2041.png")]
        return [
            .chat("attachments") {
                chat.showSample(Snapshots.sampleConversations(), current: nil, answering: false)
                chat.attachments = files
            },
            .chat("attachments-narrow-640", width: 640, height: 520, modes: [.light]) { chat.attachments = files },
            .chat("attachments-narrow-860", width: 860, height: 520, modes: [.light]) { chat.attachments = files },
        ]
    }
}
