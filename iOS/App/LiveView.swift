import AVFAudio
import SwiftUI
import UIKit

/// A single owner-initiated path from local setup to live sharing. Opening a
/// sheet, closing Safari or returning from Settings never starts a session.
struct LiveView: View {
    @ObservedObject var model: FlightLive
    @ObservedObject var setup: FlightModel
    @ObservedObject private var muse = GhostLink.shared
    @ObservedObject private var language = AppLanguageStore.shared
    @StateObject private var speech = GhostSpeechRecognizer()
    @Environment(\.scenePhase) private var scene
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var sheet: Panel?
    @State private var page: AuthorizationPage?
    @State private var afterSheet: SettingsStep?
    @State private var showTest = false
    @AppStorage("flight.completedSetup") private var completedSetup = false
    @AppStorage(SpeechChoice.speaks) private var speaks = false
    @State private var pendingCheck = false
    @State private var draft = ""
    /// Whole spins of the ghost emblem, one for each tap.
    @State private var turns = 0.0
    @FocusState private var writing: Bool
    @State private var micDenied = AVAudioApplication.shared.recordPermission == .denied

    private enum Panel: Identifiable {
        case settings, help, muse, mind
        var id: Self { self }
    }

    private var idle: Bool {
        model.phase == .idle && !model.signingIn && !setup.busy && !setup.pairing
    }
    private var shouldCheck: Bool {
        setup.paired && !model.signedIn && !model.readyForLogin
    }
    private var guided: Bool {
        guard !live else { return false }
        if model.supportStep != .idle { return true }
        guard model.phase == .idle || model.checking else { return false }
        return !completedSetup || !setup.paired || !model.signedIn || model.needsPairing || setup.repairSuggested
    }
    private var live: Bool { model.phase == .live }
    private var interrupted: Bool { idle && model.fault != nil }
    private var level: Double {
        model.level.isFinite ? max(0, min(1, Double(model.level))) : 0
    }
    private var paused: Bool { sheet != nil || page != nil || showTest || scene != .active }
    private var answer: String? {
        guard idle, setup.paired, model.signedIn, !interrupted, !micDenied,
            let text = model.lastAnswer, !text.isEmpty
        else { return nil }
        return text
    }
    /// What Muse said last while the session is open.
    private var said: String? {
        guard live, model.ask == nil, let text = model.lastAnswer, !text.isEmpty else { return nil }
        return text
    }
    private func send() {
        sendText(draft)
    }
    private func sendText(_ raw: String) {
        let words = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        draft = ""
        writing = false
        speech.clearError()
        if muse.paired {
            Task { await muse.sendChat(words) }
        } else {
            _ = model.reply(words)
        }
    }
    private func toggleVoice() {
        writing = false
        speech.toggle(
            attachLivePCM: live ? { listener in model.attachSpeechPCM(listener) } : nil,
            onTranscript: { transcript in
                sendText(transcript)
            }
        )
    }
    private var showingChat: Bool {
        !sharing && !interrupted && model.ask == nil && !muse.chatMessages.isEmpty
    }
    /// Set up, between sessions, with nothing to fix.
    private var settled: Bool {
        idle && !interrupted && setup.paired && model.signedIn && !micDenied
    }
    private var elapsed: String {
        String(format: "%d:%02d", model.activeSeconds / 60, model.activeSeconds % 60)
    }

    // In three parts, so that the compiler names a mistake instead of giving up.
    var body: some View {
        following
            .onChange(of: CallRequest.shared.asked != nil && scene == .active, initial: true) { _, waiting in
                if waiting, let action = CallRequest.shared.take() { Task { await pressed(action) } }
            }
            .onChange(of: PhoneMind.shared.state) { model.mindChanged() }
            .onReceive(GhostLink.shared.$paired) { _ in model.mindChanged() }
            .onChange(of: model.supportStep) { _, step in
                if step == .offer { completedSetup = false }
            }
            .onChange(of: scene, initial: true) { _, phase in
                if phase == .active { micDenied = AVAudioApplication.shared.recordPermission == .denied }
                muse.setChatForeground(phase == .active)
                if phase != .active { speech.cancel() }
                if model.brain == .phone, idle {
                    if phase == .active { PhoneMind.shared.wake() } else if phase == .background { PhoneMind.shared.sleep() }
                }
            }
            .onChange(of: model.ask != nil) { _, hasAsk in
                if hasAsk { speech.cancel() }
            }
            .onChange(of: model.phase) { _, phase in
                if phase == .sharing || phase == .stopping { speech.cancel() }
            }
            .onChange(of: model.account.browserURL) { _, url in
                page = url.map { AuthorizationPage(url: $0) }
            }
            .sheet(
                item: $page,
                onDismiss: {
                    if model.account.browserURL != nil { model.cancelSignIn() }
                }
            ) { login in
                LoginSheet(url: login.url).ignoresSafeArea()
            }
    }

    private var home: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header.padding(.leading, 22).padding(.trailing, 12).padding(.top, 6)
                if guided {
                    FlightGuide(
                        model: model, device: setup,
                        finish: {
                            pendingCheck = false
                            model.dismissError()
                            completedSetup = true
                        }, test: { showTest = true }, pairMuse: { sheet = .muse })
                } else {
                    if showingChat {
                        conversationStage
                            .frame(maxWidth: 520, maxHeight: .infinity)
                    } else {
                        // Without the room, the same page scrolls.
                        ViewThatFits(in: .vertical) {
                            stage(airy: true)
                            ScrollView { stage(airy: false) }
                                .scrollBounceBehavior(.basedOnSize).defaultScrollAnchor(sharing ? .top : .bottom, for: .alignment).fadesBelow()
                        }
                        .frame(maxWidth: 520, maxHeight: .infinity)
                    }
                    VStack(spacing: 12) {
                        action
                        if !typeSize.isAccessibilitySize && !showingChat { disclosure }
                    }
                    .frame(maxWidth: 480)
                    .padding(.horizontal, 22).padding(.top, 10).padding(.bottom, 14)
                }
            }
            .foregroundStyle(FlightPalette.ink)
            .background { FlightPalette.ground.ignoresSafeArea() }
            .animation(reduced ? nil : .smooth(duration: 0.32), value: model.phase)
            .toolbar(.hidden, for: .navigationBar)
            // The touch probe requires its window's root controller to be free
            // of presented controllers. Push it only after the sheet is gone.
            .navigationDestination(isPresented: $showTest) {
                FlightView(model: setup)
                    .navigationTitle(GhostL10n.tr("Test one tap"))
                    .navigationBarTitleDisplayMode(.inline)
                    .navigationBarBackButtonHidden(setup.busy || setup.pairing)
                    .toolbar(.visible, for: .navigationBar)
            }
        }
        .preferredColorScheme(.light)
        .tint(FlightPalette.ink)
        .sheet(item: $sheet, onDismiss: finishSheet) { panel in
            Group {
                switch panel {
                case .settings:
                    SettingsPage(
                        paired: setup.paired, signedIn: model.signedIn, canSignIn: setup.paired && (model.readyForLogin || model.brain.own),
                        brain: model.brain, use: model.use,
                        go: { step in
                            afterSheet = step
                            sheet = nil
                        }, signOut: model.signOut, close: { sheet = nil })
                case .help: HelpPage { sheet = nil }
                case .muse: GhostPairingSheet(link: GhostLink.shared) { sheet = nil }
                case .mind: OnPhonePage { sheet = nil }
                }
            }
        }
    }

    /// The pairing and the check after it.
    private var following: some View {
        home
            .onChange(of: setup.paired) { _, paired in
                model.pairingChanged()
                pendingCheck = paired
                completedSetup = false
            }
            .onAppear {
                // Setup often ends in a restart. Pick it up where it stopped.
                if setup.paired && !completedSetup { pendingCheck = true }
            }
            .onChange(of: setup.pairingRevision) { _, _ in
                // A successful replacement keeps paired == true. It must still
                // invalidate the previous session and verify the new trust.
                model.pairingChanged()
                completedSetup = false
                pendingCheck = true
            }
            .onChange(of: model.needsPairing) { _, needed in
                if needed { completedSetup = false }
            }
            .task(id: pendingCheck && scene == .active && idle && sheet == nil && !showTest) {
                guard pendingCheck, setup.paired, scene == .active, idle, sheet == nil, !showTest else { return }
                // Returning from Settings can produce more than one activation.
                do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
                guard pendingCheck, setup.paired, scene == .active, idle, sheet == nil, !showTest,
                    UIApplication.shared.isProtectedDataAvailable
                else { return }
                pendingCheck = false
                model.checkConnection()
            }
    }

    private var header: some View {
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                Image("GhostArt")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 24, height: 24)
                    .accessibilityHidden(true)
                Text("MuseGhost").font(.headline).tracking(-0.3)
                    .lineLimit(1).minimumScaleFactor(0.72).accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 8)
            if live {
                HStack(spacing: 7) {
                    Circle().fill(FlightPalette.stop).frame(width: 8, height: 8).accessibilityHidden(true)
                    Text(elapsed).font(.subheadline.weight(.medium)).monospacedDigit()
                }
                .padding(.trailing, 10).accessibilityElement(children: .combine).accessibilityLabel(GhostL10n.format("Session time %@", elapsed))
            }
            if idle {
                ShareLink(item: MuseInfo.repo) { Image(systemName: "square.and.arrow.up") }
                    .buttonStyle(FlightIconButton()).accessibilityLabel(GhostL10n.tr("Share MuseGhost")).accessibilityIdentifier("flight.share")
                tool(GhostL10n.tr("Help"), "questionmark", id: "flight.help") { sheet = .help }
                tool(GhostL10n.tr("Settings"), "gearshape", id: "flight.settings") { sheet = .settings }
                if canSkip {
                    tool(GhostL10n.tr("Close setup"), "xmark", id: "flight.skip") {
                        pendingCheck = false
                        model.dismissError()
                        completedSetup = true
                    }
                }
            }
        }
        .frame(minHeight: 44).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
    /// Setup was finished before, and only opened again.
    private var canSkip: Bool {
        guided && setup.paired && model.signedIn && model.supportStep != .offer && !model.needsPairing && !setup.repairSuggested
    }
    private func tool(_ name: String, _ icon: String, id: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) { Image(systemName: icon) }
            .buttonStyle(FlightIconButton()).accessibilityLabel(name).accessibilityIdentifier(id)
    }

    /// The panel covers the lower part of the screen, so its steps go on top.
    private var sharing: Bool { model.phase == .sharing || !model.todo.isEmpty }

    @ViewBuilder private func stage(airy: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if sharing {
                FlightTitle(title: headline).padding(.bottom, 28)
                FlightSteps(steps: model.todo.isEmpty ? SharePanel.localizedSteps : model.todo.map { GhostL10n.tr($0) }, now: model.todo.isEmpty ? 0 : model.todoNow)
                if airy { Spacer(minLength: 0) }
            } else {
                if airy { Spacer(minLength: 8) }
                if !typeSize.isAccessibilitySize || live { orb.frame(maxWidth: .infinity) }
                if airy { Spacer(minLength: 8) }
                message.padding(.top, airy ? 0 : 28)
                if typeSize.isAccessibilitySize { disclosure.padding(.top, 20) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 24).padding(.top, sharing ? 28 : 12).padding(.bottom, 12)
    }

    private var orb: some View {
        let size: CGFloat = typeSize.isAccessibilitySize ? 96 : answer != nil || said != nil || model.ask != nil ? 132 : interrupted ? 0 : settled ? 164 : 216
        return FlightCloud(level: level, live: live, moving: !idle, paused: paused)
            .frame(width: size, height: size).opacity(size == 0 ? 0 : 1)
            .contentShape(Circle())
            .rotationEffect(.degrees(turns * 360))
            .onTapGesture {
                reset()
                withAnimation(reduced ? nil : .spring(duration: 0.7, bounce: 0.32)) { turns += 1 }
            }
            .sensoryFeedback(.impact(weight: .light), trigger: turns)
            .modifier(FlightBob(on: idle && !interrupted && !paused))
    }
    /// Put away the last answer, error or check and return to "Ready when you are".
    private func reset() {
        guard idle else { return }
        withAnimation(reduced ? nil : .smooth(duration: 0.32)) { model.clear() }
    }

    private var headline: String {
        if setup.pairing || setup.busy { return GhostL10n.tr(setup.title) }
        if model.signingIn { return GhostL10n.tr("Finish pairing") }
        switch model.phase {
        case .idle:
            if interrupted, let fault = model.fault { return fault.localizedTitle }
            if micDenied { return GhostL10n.tr("Turn on the microphone") }
            if model.checked { return GhostL10n.tr("Connection works") }
            return GhostL10n.tr("Ready when you are")
        case .waking, .connecting: return GhostL10n.tr(model.checking ? "Checking your iPhone" : "Getting ready")
        case .sharing: return GhostL10n.tr("Share your screen")
        case .live: return GhostL10n.tr(model.ask == nil ? "Waiting for Muse" : "Allow this step?")
        case .testing: return GhostL10n.tr("Checking your iPhone")
        case .stopping: return GhostL10n.tr(model.status.isEmpty ? "Stopping session" : "Getting ready")
        }
    }
    private var detail: String {
        if setup.pairing || setup.busy { return GhostL10n.tr(setup.info) }
        if model.signingIn { return GhostL10n.tr("Finish connecting, then come back here.") }
        if interrupted { return model.fault?.localizedMessage ?? "" }
        if !model.status.isEmpty && model.phase != .idle { return GhostL10n.tr(model.status) }
        switch model.phase {
        case .idle: return micDenied ? GhostL10n.tr("MuseGhost needs microphone permission to share your screen.") : model.checked ? GhostL10n.tr("Muse can control this iPhone.") : ""
        case .live: return GhostL10n.tr("Use any app. Come back here to answer prompts or stop.")
        case .waking, .connecting, .testing: return GhostL10n.tr("Keep MuseGhost open.")
        case .sharing, .stopping: return ""
        }
    }
    @ViewBuilder private var message: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let answer {
                spoken(answer).accessibilityAction(named: GhostL10n.tr("Clear answer"), reset).accessibilityIdentifier("flight.answer")
            } else if let ask = model.ask, live {
                FlightTitle(title: headline)
                Text(verbatim: ask.text).font(.title3).lineSpacing(3).privacySensitive()
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("flight.ask")
            } else if let said {
                spoken(said).accessibilityIdentifier("flight.said")
            } else {
                FlightTitle(title: headline, words: detail)
                if settled && !model.checked { Prompts() }
                if interrupted, let fault = model.fault {
                    FaultSteps(fault: fault).padding(.top, 14)
                    HStack(spacing: 18) {
                        FaultDetailsButton(fault: fault, report: model.report)
                        Button(GhostL10n.tr("Dismiss"), action: model.dismissError)
                            .buttonStyle(FlightTextButton()).accessibilityIdentifier("flight.dismiss")
                    }
                    .padding(.leading, -6).padding(.top, 6)
                }
            }
        }
    }
    /// Short answers are big. Long ones are for reading.
    private func spoken(_ words: String) -> some View {
        Text(verbatim: words)
            .font(words.count > 160 ? .body : words.count > 60 ? .title2.weight(.semibold) : .largeTitle.weight(.semibold))
            .tracking(words.count > 160 ? 0 : -0.6).lineSpacing(words.count > 160 ? 4 : 1)
            .textSelection(.enabled).privacySensitive()
            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
    }

    private var conversationStage: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Circle()
                    .fill(muse.connected ? FlightPalette.good : FlightPalette.detail.opacity(0.45))
                    .frame(width: 7, height: 7)
                    .accessibilityHidden(true)
                Text(verbatim: muse.status)
                    .font(.caption)
                    .foregroundStyle(FlightPalette.detail)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if idle {
                    Button(GhostL10n.tr("Clear")) {
                        muse.clearChat()
                        model.clear()
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(FlightPalette.detail)
                    .accessibilityIdentifier("flight.chat.clear")
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 6)

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(muse.chatMessages) { msg in
                            chatBubble(msg)
                        }
                        if muse.chatBusy || muse.chatActivity != nil {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .controlSize(.small)
                                Text(verbatim: muse.chatActivity ?? GhostL10n.tr("Muse is working…"))
                                    .font(.footnote)
                                    .foregroundStyle(FlightPalette.detail)
                            }
                            .padding(.horizontal, 4)
                            .padding(.top, 2)
                        }
                        Color.clear
                            .frame(height: 1)
                            .id("chat.bottom")
                    }
                    .padding(.horizontal, 22)
                    .padding(.top, 6)
                    .padding(.bottom, 12)
                }
                .scrollDismissesKeyboard(.interactively)
                .onAppear {
                    proxy.scrollTo("chat.bottom", anchor: .bottom)
                }
                .onChange(of: muse.chatMessages) { _, _ in
                    withAnimation(reduced ? nil : .easeOut(duration: 0.18)) {
                        proxy.scrollTo("chat.bottom", anchor: .bottom)
                    }
                }
                .onChange(of: muse.chatBusy) { _, _ in
                    proxy.scrollTo("chat.bottom", anchor: .bottom)
                }
            }
        }
    }

    @ViewBuilder private func chatBubble(_ msg: GhostChatMessage) -> some View {
        if msg.role == .user {
            HStack {
                Spacer(minLength: 44)
                VStack(alignment: .trailing, spacing: 4) {
                    Text(verbatim: msg.text)
                        .font(.body)
                        .foregroundStyle(FlightPalette.ground)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(
                            msg.failed ? FlightPalette.stop : FlightPalette.ink,
                            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
                        )
                        .textSelection(.enabled)
                    if msg.failed, let note = msg.errorNote, !note.isEmpty {
                        Text(verbatim: note)
                            .font(.caption2)
                            .foregroundStyle(FlightPalette.stop)
                    }
                }
            }
        } else {
            HStack {
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: msg.text)
                        .font(.body)
                        .foregroundStyle(FlightPalette.ink)
                        .lineSpacing(2)
                        .textSelection(.enabled)
                        .privacySensitive()
                        .fixedSize(horizontal: false, vertical: true)
                    if msg.streaming {
                        HStack(spacing: 5) {
                            ProgressView()
                                .controlSize(.mini)
                            Text(verbatim: GhostL10n.tr("Replying…"))
                                .font(.caption2)
                                .foregroundStyle(FlightPalette.detail)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(
                    FlightPalette.surface,
                    in: RoundedRectangle(cornerRadius: 20, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(FlightPalette.line, lineWidth: 1)
                )
                Spacer(minLength: 28)
            }
        }
    }

    @ViewBuilder private var chatErrorNotice: some View {
        if let note = speech.error ?? muse.chatError, !note.isEmpty {
            Text(verbatim: note)
                .font(.footnote)
                .foregroundStyle(FlightPalette.stop)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 6)
        }
    }

    private var answering: some View {
        let empty = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return Group {
            if speech.isRecording {
                HStack(alignment: .center, spacing: 10) {
                    Circle()
                        .fill(FlightPalette.stop)
                        .frame(width: 10, height: 10)
                        .scaleEffect(reduced ? 1 : 1 + CGFloat(speech.level) * 0.45)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: speech.state == .finishing ? GhostL10n.tr("Sending…") : GhostL10n.tr("Listening…"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(FlightPalette.stop)
                        if !speech.transcript.isEmpty {
                            Text(verbatim: speech.transcript)
                                .font(.body)
                                .foregroundStyle(FlightPalette.ink)
                                .lineLimit(3)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 10)

                    Button(action: speech.cancel) {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(FlightPalette.ink)
                            .frame(width: 36, height: 36)
                            .background(FlightPalette.soft, in: Circle())
                    }
                    .accessibilityLabel(GhostL10n.tr("Cancel voice input"))
                    .accessibilityIdentifier("flight.mic.cancel")

                    Button(action: speech.stopAndSend) {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 38, height: 38)
                            .background(FlightPalette.stop, in: Circle())
                    }
                    .disabled(speech.state == .finishing)
                    .accessibilityLabel(GhostL10n.tr("Stop and send"))
                    .accessibilityIdentifier("flight.mic.stop")
                }
                .padding(.leading, 18)
                .padding(.trailing, 10)
                .frame(minHeight: 56)
            } else {
                HStack(alignment: .bottom, spacing: 6) {
                    TextField(GhostL10n.format("Reply to %@", model.brain.name), text: $draft, axis: .vertical).lineLimit(1...4)
                        .focused($writing).submitLabel(.send)
                        .onChange(of: draft) { _, text in
                            if text.hasSuffix("\n") { send() }
                        }
                        .padding(.leading, 18).padding(.vertical, 16)
                        .accessibilityIdentifier("flight.reply")

                    Button(action: toggleVoice) {
                        Image(systemName: "mic.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(FlightPalette.ink)
                            .frame(width: 38, height: 38)
                            .background(FlightPalette.soft, in: Circle())
                            .frame(width: 44, height: 54).contentShape(Rectangle())
                    }
                    .accessibilityLabel(GhostL10n.tr("Voice input"))
                    .accessibilityIdentifier("flight.mic")

                    Button(action: send) {
                        Image(systemName: "arrow.up").font(.system(size: 16, weight: .bold))
                            .foregroundStyle(empty ? FlightPalette.detail : FlightPalette.ground)
                            .frame(width: 38, height: 38).background(empty ? FlightPalette.soft : FlightPalette.ink, in: Circle())
                            .frame(width: 48, height: 54).contentShape(Rectangle())
                    }
                    .disabled(empty)
                    .accessibilityLabel(GhostL10n.tr("Send")).accessibilityIdentifier("flight.send")
                }
                .padding(.trailing, 6)
            }
        }
        .flightCard(radius: 29)
    }

    @ViewBuilder private var action: some View {
        if live, model.ask != nil {
            HStack(spacing: 10) {
                Button(GhostL10n.tr("Don’t Allow")) { model.allow(false) }.buttonStyle(FlightButton(.quiet)).accessibilityIdentifier("flight.deny")
                Button(GhostL10n.tr("Allow")) { model.allow(true) }.buttonStyle(FlightButton()).accessibilityIdentifier("flight.allow")
            }
            Button(GhostL10n.format("Stop %@", model.brain.name), action: model.stop).buttonStyle(FlightTextButton(color: FlightPalette.stop))
                .accessibilityIdentifier("flight.stop")
        } else if live {
            chatErrorNotice
            answering
            primary(GhostL10n.format("Stop %@", model.brain.name), id: "stop", tone: .stop, perform: model.stop)
        } else if !idle {
            primary(GhostL10n.tr("Cancel"), id: "stop", tone: .quiet) {
                if setup.pairing || setup.busy {
                    setup.stop()
                } else if model.signingIn {
                    model.cancelSignIn()
                } else {
                    model.stop()
                }
            }.disabled(model.phase == .stopping || model.supportStep == .installing)
        } else if interrupted, let fault = model.fault, fault.fix == .appSettings {
            primary(GhostL10n.tr("Open Settings"), id: "settings.open", perform: AppSettings.open)
        } else if interrupted, let fault = model.fault, fault.fix == .pair {
            primary(GhostL10n.tr("Pair again"), id: "repair", perform: setup.pair)
        } else if !model.signedIn {
            primary(GhostL10n.tr(model.brain.missing), id: "connect") {
                if model.brain == .phone { sheet = .mind }
                else { sheet = .muse }
            }
        } else if micDenied {
            primary(GhostL10n.tr("Open Settings"), id: "microphone", perform: AppSettings.open)
        } else {
            if !interrupted {
                chatErrorNotice
                answering
            }
            HStack(spacing: 10) {
                primary(GhostL10n.tr(interrupted ? "Try again" : "Start MuseGhost"), id: "start", perform: model.start)
                if !interrupted { SpeakButton() }
            }
        }
    }
    private func primary(_ name: String, id: String, tone: FlightButton.Tone = .primary, perform: @escaping () -> Void) -> some View {
        Button(name, action: perform).buttonStyle(FlightButton(tone)).accessibilityIdentifier("flight." + id)
    }
    @ViewBuilder private var disclosure: some View {
        if settled {
            Text(verbatim: voiceNote ?? who)
                .font(.footnote).foregroundStyle(FlightPalette.detail).lineSpacing(2).multilineTextAlignment(typeSize.isAccessibilitySize ? .leading : .center)
                .frame(maxWidth: .infinity, alignment: typeSize.isAccessibilitySize ? .leading : .center)
        }
    }
    /// Who gets the screen while MuseGhost is waiting.
    private var who: String {
        switch model.brain {
        case .phone: GhostL10n.tr("The on-device executor runs locally on this iPhone.")
        case .ghost, .skydive, .mix: GhostL10n.tr("Your Muse sees your screen while MuseGhost is active.")
        }
    }
    /// Only while the voice for spoken replies is on its way.
    private var voiceNote: String? {
        if speaks, case .loading = BetterVoice.shared.state { return GhostL10n.format("Getting the voice ready… %d%%", BetterVoice.shared.percent) }
        return nil
    }

    /// Control Center, the Action button or Siri. Unfinished setup just stays on screen.
    private func pressed(_ action: CallRequest.Action) async {
        if live {
            if action == .toggle { model.stop() }
            return
        }
        guard model.phase == .idle else { return }
        afterSheet = nil
        sheet = nil
        // A page may be closing, or the last session.
        for _ in 0..<50 where !(model.phase == .idle && UIApplication.shared.applicationState == .active) {
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
        }
        guard !guided, idle, page == nil, !showTest else { return }
        model.start()
    }

    private func finishSheet() {
        let action = afterSheet
        afterSheet = nil
        guard scene == .active, UIApplication.shared.isProtectedDataAvailable,
            idle, !showTest, page == nil
        else { return }
        switch action {
        case .signIn:
            if model.brain == .phone {
                if !model.readyForLogin { sheet = .mind }
            } else {
                sheet = .muse
            }
        case .pair: setup.pair()
        case .guide:
            model.pairingChanged()
            completedSetup = false
        case .check: model.checkConnection()
        case .test: showTest = true
        case .forget: setup.forget()
        case nil: break
        }
    }
}

/// The steps in iOS's own sharing panel.
enum SharePanel {
    static let steps = ["Turn on **Microphone**.", "Choose **Share Entire Screen**.", "Tap outside the panel to close it."]
    static var localizedSteps: [String] { steps.map { GhostL10n.tr($0) } }
}

/// Something to ask Muse, one idea at a time.
private struct Prompts: View {
    @State private var index = 0
    @ObservedObject private var language = AppLanguageStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        Text(verbatim: GhostL10n.format("Try “%@”", GhostL10n.tr(Suggestion.all[index].words))).font(.title3).foregroundStyle(FlightPalette.detail).lineSpacing(2)
            .id(index).transition(.opacity)
            // Room for the longest, so nothing jumps.
            .frame(maxWidth: .infinity, minHeight: 56, alignment: .topLeading).fixedSize(horizontal: false, vertical: true)
            .task {
                guard !reduced else { return }
                while (try? await Task.sleep(for: .seconds(4))) != nil {
                    withAnimation(.easeInOut(duration: 0.5)) { index = (index + 1) % Suggestion.all.count }
                }
            }
    }
}

/// Replies out loud, beside the button that starts a session.
private struct SpeakButton: View {
    @AppStorage(SpeechChoice.speaks) private var speaks = false
    @ObservedObject private var language = AppLanguageStore.shared
    var body: some View {
        Button { speaks.toggle() } label: {
            Image(systemName: speaks ? "speaker.wave.2.fill" : "speaker.slash").contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(FlightIconButton(filled: true, size: 58))
        .sensoryFeedback(.selection, trigger: speaks)
        .task(id: speaks) { if speaks { BetterVoice.shared.get() } }
        .accessibilityLabel(GhostL10n.tr("Speak replies")).accessibilityValue(GhostL10n.tr(speaks ? "On" : "Off")).accessibilityAddTraits(.isToggle)
        .accessibilityIdentifier("flight.speak")
    }
}

enum MuseInfo {
    static let repo = URL(string: "https://github.com/ke-1t/muse-ghost")!
    static let upstream = URL(string: "https://github.com/PallavAg/mobile-dive")!
    static let license = URL(string: "https://github.com/ke-1t/muse-ghost/blob/main/LICENSE")!
}
