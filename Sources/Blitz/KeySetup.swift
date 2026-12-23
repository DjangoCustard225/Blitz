import SwiftUI
import UniformTypeIdentifiers

/// Signing setup as Settings rows, for setting up again after removing keys.
struct KeySetup: View {
    @Binding var keys: SigningKeys?
    let check: DeviceCheck
    @State private var model = SetupModel()
    @State private var picking = false
    @Environment(\.sharedFiles) private var sharedFiles

    var body: some View {
        @Bindable var model = model
        Section {
            TextField("Issuer ID", text: $model.issuer)
            TextField("Key ID", text: $model.keyID)
            Button { picking = true } label: {
                LabeledContent("Private Key (.p8)", value: model.p8.isEmpty ? "Choose…" : model.p8Name)
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: [UTType(filenameExtension: "p8") ?? .data, .data]) {
                model.readKey($0)
            }
            .onChange(of: sharedFiles) { picking = false }
            LinkRow(title: "Open App Store Connect API Keys", symbol: "safari", url: Links.apiKeys)
        } header: {
            Text("App Store Connect API Key")
        } footer: {
            Text("Needs a paid Apple Developer account. Make a Team Key with the Admin role and download its .p8 file.")
        }
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()

        Section {
            TextField("UDID", text: $model.udid)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button(check.waiting ? "Waiting for iOS…" : "Get UDID from This iPhone", systemImage: "iphone.gen3") {
                Task { await check.readUDID { model.udid = $0 } }
            }
            Button("Choose from Your Account", systemImage: "person.crop.circle") { Task { await model.verify() } }
                .disabled(!model.hasAPIKey || model.busy)
            ForEach(model.devices, id: \.udid) { device in
                Button { model.udid = device.udid } label: {
                    LabeledContent(device.name) {
                        if model.udid == device.udid { Image(systemName: "checkmark") }
                    }
                }
                .foregroundStyle(.primary)
            }
        } header: {
            Text("This iPhone")
        } footer: {
            if let problem = check.error {
                Text(problem).foregroundStyle(.red)
            } else {
                Text(check.waiting ? "Tap Allow, then open Settings → Profile Downloaded → Install, and come back here." : "Get UDID downloads a small profile for you to install in Settings. Trust the certificate first.")
            }
        }

        Section {
            Button {
                Task { if let ready = await model.finish() { keys = ready } }
            } label: {
                HStack {
                    Text("Set Up Signing")
                    if model.busy { Spacer(); ProgressView() }
                }
            }
            .disabled(!model.hasAPIKey || model.udid.trimmed.isEmpty || model.busy)
        } footer: {
            if let error = model.error {
                Text(error).foregroundStyle(.red)
                if error.hasPrefix("Apple already has") {
                    Link("Open Certificates", destination: Links.certificates)
                }
            } else {
                Text("Uses this iPhone's certificate, or creates one on your Apple account. The keys stay in the Keychain.")
            }
        }
    }
}
