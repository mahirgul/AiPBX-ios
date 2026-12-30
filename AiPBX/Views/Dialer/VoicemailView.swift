import SwiftUI
import AVFoundation

public struct VoicemailView: View {
    @EnvironmentObject private var appState: AppState
    @State private var isLoading: Bool = false
    @State private var errorText: String? = nil
    @State private var playingId: String? = nil
    @State private var audioPlayer: AVAudioPlayer? = nil
    @State private var audioPlaybackDelegate: AudioPlaybackDelegate? = nil
    @State private var messageToDelete: VoicemailMessage? = nil

    public init() {}

    public var body: some View {
        ZStack {
            AppTheme.groupedCanvas
                .ignoresSafeArea()

            if isLoading && appState.voicemailMessages.isEmpty {
                ProgressView()
            } else if appState.voicemailMessages.isEmpty {
                EmptyStateView(
                    icon: "recordingtape",
                    title: L("No voicemail messages")
                )
            } else {
                List {
                    Section {
                        ForEach(appState.voicemailMessages) { msg in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 12) {
                                    AppCircleActionButton(
                                        systemName: playingId == msg.id ? "pause.fill" : "play.fill",
                                        tone: .brand,
                                        size: 38,
                                        iconSize: 15,
                                        accessibilityText: L("Voicemail"),
                                        isDisabled: !msg.hasAudio
                                    ) {
                                        togglePlay(msg)
                                    }

                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Text(callerDisplay(msg))
                                                .font(.system(size: 15, weight: .semibold))
                                                .foregroundColor(.primary)
                                                .lineLimit(1)

                                            if msg.isNew {
                                                Text(L("New"))
                                                    .font(.system(size: 10, weight: .semibold))
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 2)
                                                    .background(AppTheme.brandSoft)
                                                    .foregroundColor(AppTheme.brand)
                                                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                                            }
                                        }

                                        Text(detailsDisplay(msg))
                                            .font(.caption.monospacedDigit())
                                            .foregroundColor(.secondary)
                                    }

                                    Spacer(minLength: 6)

                                    AppCircleActionButton(
                                        systemName: "trash",
                                        tone: .danger,
                                        accessibilityText: L("Delete")
                                    ) {
                                        messageToDelete = msg
                                    }
                                }

                                let text = (msg.summary?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
                                    ?? (msg.transcript?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
                                if let text = text {
                                    Text(text)
                                        .font(.footnote)
                                        .foregroundColor(.secondary)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 8)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(
                                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                                .fill(AppTheme.controlFill)
                                        )
                                }
                            }
                            .padding(.vertical, 4)
                            .listRowInsets(EdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 14))
                            .listRowBackground(AppTheme.cardSurface)
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .background(AppTheme.groupedCanvas)
                .refreshable {
                    await reload()
                }
            }
        }
        .navigationBarTitle(L("Voicemail"), displayMode: .inline)
        .navigationBarItems(trailing: Button(action: {
            Task { await reload() }
        }) {
            Image(systemName: "arrow.clockwise")
                .accessibilityLabel(L("Refresh"))
        })
        .onAppear {
            ChatNotifications.shared.clearDeliveredVoicemail()
            Task { await reload() }
        }
        .onDisappear {
            stopPlayback()
        }
        .alert(L("Voicemail"), isPresented: Binding(
            get: { messageToDelete != nil },
            set: { if !$0 { messageToDelete = nil } }
        ), presenting: messageToDelete) { msg in
            Button(L("Delete"), role: .destructive) { deleteMessage(msg) }
            Button(L("Cancel"), role: .cancel) {}
        } message: { _ in
            Text(L("Delete this voicemail message?"))
        }
        .alert(L("Error"), isPresented: Binding(
            get: { errorText != nil },
            set: { if !$0 { errorText = nil } }
        )) {
            Button(L("OK"), role: .cancel) {}
        } message: {
            Text(errorText ?? "")
        }
    }

    private func callerDisplay(_ msg: VoicemailMessage) -> String {
        let name = (msg.callerName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let num = (msg.callerNumber ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty && !num.isEmpty && name != num {
            return "\(name) (\(num))"
        }
        if !name.isEmpty {
            return name
        }
        if !num.isEmpty && num.lowercased() != "unknown" {
            return num
        }
        return L("Unknown caller")
    }

    private func detailsDisplay(_ msg: VoicemailMessage) -> String {
        let mins = msg.duration / 60
        let secs = msg.duration % 60
        let dur = String(format: "%02d:%02d", mins, secs)
        if let t = msg.time, !t.isEmpty {
            return "\(t) · \(dur)"
        }
        return dur
    }

    private func reload() async {
        guard let token = appState.token else { return }
        await MainActor.run { isLoading = true }
        do {
            let res = try await ApiClient.shared.getVoicemail(baseUrl: appState.baseUrl, token: token)
            await MainActor.run {
                let msgs = res.messages ?? []
                appState.voicemailMessages = msgs
                appState.newVoicemailCount = res.newCount ?? msgs.filter { $0.isNew }.count
                isLoading = false
            }
        } catch {
            await MainActor.run {
                isLoading = false
                errorText = error.localizedDescription
            }
        }
    }

    private func togglePlay(_ msg: VoicemailMessage) {
        if playingId == msg.id {
            stopPlayback()
            return
        }
        stopPlayback()
        guard let token = appState.token else { return }
        playingId = msg.id

        Task {
            do {
                let data = try await ApiClient.shared.downloadVoicemail(baseUrl: appState.baseUrl, token: token, id: msg.id)
                await MainActor.run {
                    guard self.playingId == msg.id else { return }
                    guard AudioSessionManager.shared.beginVoicemailPlayback() else {
                        self.stopPlayback()
                        self.errorText = L("The message could not be played")
                        return
                    }
                    do {
                        let player = try AVAudioPlayer(data: data)
                        let finishDelegate = AudioPlaybackDelegate { [self] in
                            DispatchQueue.main.async {
                                self.stopPlayback()
                            }
                        }
                        player.delegate = finishDelegate
                        self.audioPlaybackDelegate = finishDelegate
                        player.prepareToPlay()
                        player.play()
                        self.audioPlayer = player
                        if msg.isNew {
                            self.markHeard(msg)
                        }
                    } catch {
                        self.stopPlayback()
                        self.errorText = L("The message could not be played")
                    }
                }
            } catch {
                await MainActor.run {
                    self.stopPlayback()
                    self.errorText = L("The message could not be played")
                }
            }
        }
    }

    private func markHeard(_ msg: VoicemailMessage) {
        guard let token = appState.token else { return }
        Task {
            if let res = try? await ApiClient.shared.voicemailAction(baseUrl: appState.baseUrl, token: token, action: "heard", id: msg.id) {
                await MainActor.run {
                    if let idx = appState.voicemailMessages.firstIndex(where: { $0.id == msg.id }) {
                        let newId = res.id ?? msg.id
                        appState.voicemailMessages[idx].id = newId
                        appState.voicemailMessages[idx].isNew = false
                        if playingId == msg.id {
                            playingId = newId
                        }
                        appState.newVoicemailCount = appState.voicemailMessages.filter { $0.isNew }.count
                    }
                }
            }
        }
    }

    private func deleteMessage(_ msg: VoicemailMessage) {
        if playingId == msg.id {
            stopPlayback()
        }
        guard let token = appState.token else { return }
        Task {
            do {
                _ = try await ApiClient.shared.voicemailAction(baseUrl: appState.baseUrl, token: token, action: "delete", id: msg.id)
                await MainActor.run {
                    appState.voicemailMessages.removeAll { $0.id == msg.id }
                    appState.newVoicemailCount = appState.voicemailMessages.filter { $0.isNew }.count
                }
            } catch {
                await MainActor.run {
                    errorText = error.localizedDescription
                }
            }
        }
    }

    private func stopPlayback() {
        audioPlayer?.stop()
        audioPlayer = nil
        audioPlaybackDelegate = nil
        playingId = nil
        AudioSessionManager.shared.endVoicemailPlayback()
    }
}
