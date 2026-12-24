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
                VStack(spacing: 0) {
                    LiveChrome(place: .phones, busy: connecting != nil).frame(height: 270)
                    ScreenTitle(title: "iPhones", detail: nearby.phones.isEmpty ? "Looking for iPhones" : "\(nearby.phones.count) nearby")
                        .padding(.bottom, 24)
                    if nearby.phones.isEmpty {
                        Text("On the other iPhone, open PC Upload and tap Receive. Both need to be on the same Wi-Fi.")
                            .font(.subheadline).foregroundStyle(Theme.quiet).multilineTextAlignment(.center).padding(.horizontal, 12)
                    }
                    ForEach(nearby.phones) { phone in
                        Button { connect(phone) } label: {
                            HStack(spacing: 15) {
                                SymbolTile(symbol: "iphone")
                                Text(phone.name).font(.title3.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                                Spacer()
                                Text("Ready").font(.subheadline).foregroundStyle(Theme.quiet)
                            }
                            .frame(minHeight: 74)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("phone-\(phone.name)")
                    }
                }
                .padding(.horizontal, 24).padding(.bottom, 20)
            }
            .safeAreaInset(edge: .bottom) {
                Button { model.receiving = true } label: { Text("Receive on this iPhone").frame(maxWidth: .infinity) }
                    .quietAction()
                    .accessibilityIdentifier("receive")
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.black)
            }
            .mainScreen(title: "iPhones")
        }
        .fullScreenCover(isPresented: $model.receiving) { ReceiveView().appStyle() }
        .sheet(item: Binding(get: { nearby.asking }, set: { if $0 == nil { stop() } }), onDismiss: {
            askingIsOpen = false
            openPicker()
        }) { candidate in
            AskingView(candidate: candidate, cancel: stop).appStyle().presentationDetents([.medium, .large])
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
            LiveChrome(place: .receiving, busy: busy).frame(height: 270).padding(.horizontal, -20)
            Text(title(busy: busy)).font(.title.bold()).accessibilityIdentifier("receiveStatus")
            Text(detail).foregroundStyle(Theme.quiet)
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
        .background(.black)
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
