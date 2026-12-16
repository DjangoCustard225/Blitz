import SwiftUI
import UIKit

/// Apple's web pages that setup needs. (iOS has no working links into the Settings app.)
enum Links {
    static let apiKeys = URL(string: "https://appstoreconnect.apple.com/access/integrations/api")!
    static let devices = URL(string: "https://developer.apple.com/account/resources/devices/list")!
    static let certificates = URL(string: "https://developer.apple.com/account/resources/certificates/list")!
}

struct LinkRow: View {
    let title: String
    let symbol: String
    let url: URL

    var body: some View {
        Button { UIApplication.shared.open(url) } label: {
            HStack {
                Label(title, systemImage: symbol)
                Spacer()
                Image(systemName: "arrow.up.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(.rect)
        }
        .foregroundStyle(.primary)
    }
}
