import SwiftUI

struct PhonesView: View {
    @Environment(AppModel.self) private var model
    @Environment(NearbyPhones.self) private var nearby
    @State private var connecting: Task<Void, Never>?
    @State private var problem: String?
    @State private var askingIsOpen = false
    /// Allowed, and waiting for the asking sheet to close before the picker can open.
    @State private var ready: PhoneTarget?

    var body: some View {
        @Bindable var model = model
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Button { model.receiving = true } label: {
                        HStack(spacing: 14) {
                            Image(systemName: "square.and.arrow.down.fill").font(.title2).frame(width: 36)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Receive on this iPhone").font(.headline)
                                Text("Makes it show up on your other iPhone").font(.subheadline).opacity(0.9)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.footnote.bold()).opacity(0.7)
                        }
                        .foregroundStyle(.white)
                        .padding(18)
                        .background(Color(red: 0.04, green: 0.45, blue: 0.33).gradient, in: .rect(cornerRadius: 24, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("receive")

                    Text("Send to").font(.title3.bold()).padding(.top, 10)
                    if nearby.phones.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 10) {
                                ProgressView()
                                Text("Looking for iPhones").font(.headline)
                            }
                            Text("On the other iPhone, open PC Upload and tap Receive. Both need to be on the same Wi-Fi.")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        .card()
                    }
                    ForEach(nearby.phones) { phone in
                        Button { connect(phone) } label: {
                            HStack(spacing: 14) {
                                PhoneBadge()
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(phone.name).font(.headline)
                                    Text("Ready to receive").font(.subheadline).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "plus.circle.fill").font(.title2).foregroundStyle(.tint)
                            }
                            .card()
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("phone-\(phone.name)")
                    }
                }
                .padding(16)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("iPhones")
        }
        .fullScreenCover(isPresented: $model.receiving) { ReceiveView() }
        .sheet(item: Binding(get: { nearby.asking }, set: { if $0 == nil { stop() } }), onDismiss: {
            askingIsOpen = false
            openPicker()
        }) { candidate in
            AskingView(candidate: candidate, cancel: stop).presentationDetents([.medium, .large])
                .onAppear { askingIsOpen = true }
        }
        .alert("Couldn't connect", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") {}
        } message: { Text(problem ?? "") }
    }

    private func connect(_ phone: PhoneTarget) {
        guard connecting == nil else { return }
        connecting = Task {
            defer { connecting = nil }
            do {
                try await nearby.connect(to: phone.id)
                ready = phone
                if !askingIsOpen { openPicker() }
            } catch PCError.offline {
                problem = "\(phone.name) stopped answering. Check that Receive is still open on it."
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
            }
        }
    }

    private func openPicker() {
        guard let phone = ready else { return }
        ready = nil
        model.picking = PickTarget(path: "", phone: phone)
    }

    private func stop() {
        guard nearby.asking != nil else { return } // Closed because it was allowed.
        connecting?.cancel()
    }
}

struct PhoneBadge: View {
    var body: some View {
        Image(systemName: "iphone")
            .font(.system(size: 20, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 40, height: 40)
            .background(Color(red: 0.13, green: 0.55, blue: 0.73).gradient, in: .rect(cornerRadius: 11, style: .continuous))
            .accessibilityHidden(true)
    }
}

struct ReceiveView: View {
    @Environment(PhoneReceiver.self) private var receiver
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL
    @State private var name = AppConfig.deviceName

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 1)) { time in
                content(busy: receiver.lastArrival.map { time.date.timeIntervalSince($0) < 3 } ?? false)
            }
            .navigationTitle("Receive")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Stop") { dismiss() } } }
        }
        .task {
            receiver.resetCount()
            await receiver.start()
        }
        .alert("Allow \(receiver.question?.peer.name ?? "iPhone")?", isPresented: Binding(get: { receiver.question != nil }, set: { _ in })) {
            Button("Don't allow", role: .cancel) { receiver.answer(false) }
            Button("Allow") { receiver.answer(true) }
        } message: {
            Text("Check that the other iPhone shows \(receiver.question?.code ?? ""). You only need to do this once.")
        }
        .onAppear { ScreenAwake.set("receive", true) }
        .onDisappear {
            ScreenAwake.set("receive", false)
            receiver.stop()
        }
        .onChange(of: phase) { _, phase in
            if phase == .active { Task { await receiver.restart() } }
        }
    }

    private func content(busy: Bool) -> some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: receiver.saved > 0 && !busy ? "checkmark.circle.fill" : "iphone.radiowaves.left.and.right")
                .font(.system(size: 72)).foregroundStyle(.tint)
                .symbolEffect(.variableColor.iterative, isActive: receiver.state == .ready && (busy || receiver.saved == 0))
                .contentTransition(.symbolEffect(.replace))
            Text(title(busy: busy)).font(.title.bold()).accessibilityIdentifier("receiveStatus")
            Text(detail).foregroundStyle(.secondary)
            if receiver.state == .noPhotoAccess {
                Button("Open iPhone Settings") { openURL(URL(string: UIApplication.openSettingsURLString)!) }.mainAction()
            }
            Spacer()
            HStack {
                Text("Shown as").foregroundStyle(.secondary)
                TextField("Name", text: $name)
                    .multilineTextAlignment(.trailing).fontWeight(.medium)
                    .onSubmit {
                        AppConfig.deviceName = name
                        name = AppConfig.deviceName
                        Task { await receiver.restart() }
                    }
            }
            .card()
        }
        .multilineTextAlignment(.center)
        .padding(20)
        .frame(maxWidth: .infinity)
        .background(Color(.systemGroupedBackground))
    }

    private func title(busy: Bool) -> String {
        switch receiver.state {
        case .off, .starting: "Getting ready"
        case .failed, .noPhotoAccess: "Can't receive"
        case .ready:
            if busy { "Receiving" } else { receiver.saved > 0 ? "\(receiver.saved) saved" : "Ready to receive" }
        }
    }

    private var detail: String {
        switch receiver.state {
        case .failed(let why): why
        case .noPhotoAccess: "Allow access to Photos so what you receive can be saved there."
        case .ready where receiver.bytes > 0: "\(receiver.saved) in your Photos app, \(receiver.bytes.fileSize) received. Keep this screen open."
        default: "Keep this screen open. On the other iPhone, go to the iPhones tab and choose this one."
        }
    }
}
