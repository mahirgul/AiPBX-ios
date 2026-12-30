import SwiftUI

public struct CallHistoryTabView: View {
    @EnvironmentObject private var appState: AppState
    @State private var selectedFilter: String = "all"
    /// A swiped-away call while its Undo is offered; sent to the server after.
    @State private var pendingRemoval: CallRecord? = nil
    @State private var showClearConfirm: Bool = false
    @State private var actionError: String? = nil

    public let onStatusTap: () -> Void

    /// How long Undo is offered after a call is swiped away.
    private let undoSeconds: UInt64 = 4

    public init(onStatusTap: @escaping () -> Void = {}) {
        self.onStatusTap = onStatusTap
    }

    private var filterOptions: [SegmentedOption] {
        [
            SegmentedOption(id: "all", title: L("All")),
            SegmentedOption(id: "missed", title: L("Missed")),
            SegmentedOption(id: "in", title: L("Incoming")),
            SegmentedOption(id: "out", title: L("Outgoing"))
        ]
    }

    private var filteredCalls: [CallRecord] {
        if selectedFilter == "all" {
            return appState.callHistory
        }
        return appState.callHistory.filter { $0.direction.lowercased() == selectedFilter }
    }

    /// Older servers send no call_key: then calls cannot be removed.
    private var canRemoveCalls: Bool {
        appState.callHistory.contains { !($0.callKey ?? "").isEmpty }
    }

    public var body: some View {
        VStack(spacing: 0) {
            AppTopBar(title: L("History"), onStatusTap: onStatusTap) {
                if canRemoveCalls {
                    TopBarIconButton(
                        systemName: "trash",
                        tint: AppTheme.dangerRed,
                        background: AppTheme.dangerRedSoft,
                        accessibilityText: L("Clear call history")
                    ) {
                        showClearConfirm = true
                    }
                }
            }

            // Clean Pinned Subheader Filter Track
            AppSubheaderBar {
                SegmentedPillBar(options: filterOptions, selection: $selectedFilter)
            }

            // Call List or Empty State
            if filteredCalls.isEmpty {
                EmptyStateView(
                    icon: "clock",
                    title: L("No records found")
                )
                .background(AppTheme.groupedCanvas)
            } else {
                List {
                    Section {
                        ForEach(filteredCalls) { call in
                            Group {
                                if !(call.callKey ?? "").isEmpty {
                                    CallRecordRowView(call: call, onCallBack: {
                                        appState.makeCall(to: call.party, withVideo: false)
                                    }, onVideoCallBack: appState.isVideoCallsEnabled ? {
                                        appState.makeCall(to: call.party, withVideo: true)
                                    } : nil)
                                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                        Button(role: .destructive) {
                                            removeCall(call)
                                        } label: {
                                            Label(L("Delete"), systemImage: "trash")
                                        }
                                    }
                                } else {
                                    CallRecordRowView(call: call, onCallBack: {
                                        appState.makeCall(to: call.party, withVideo: false)
                                    }, onVideoCallBack: appState.isVideoCallsEnabled ? {
                                        appState.makeCall(to: call.party, withVideo: true)
                                    } : nil)
                                }
                            }
                            .listRowInsets(EdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 14))
                            .listRowBackground(AppTheme.cardSurface)
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .background(AppTheme.groupedCanvas)
                .refreshable {
                    await appState.refreshAllData()
                    dropPendingRemoval()
                }
            }
        }
        .background(AppTheme.groupedCanvas)
        .overlay(alignment: .bottom) {
            if pendingRemoval != nil {
                undoBanner
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .alert(L("Clear call history"), isPresented: $showClearConfirm) {
            Button(L("Clear"), role: .destructive) { clearHistory() }
            Button(L("Cancel"), role: .cancel) {}
        } message: {
            Text(L("Remove all calls from your call history? The call records on the server are kept."))
        }
        .alert(L("Error"), isPresented: Binding(
            get: { actionError != nil },
            set: { if !$0 { actionError = nil } }
        )) {
            Button(L("OK"), role: .cancel) {}
        } message: {
            Text(actionError ?? "")
        }
    }

    private var undoBanner: some View {
        HStack {
            Text(L("Call removed from your history"))
                .font(.subheadline)
                .foregroundColor(.white)
            Spacer()
            Button(L("Undo")) { undoRemoval() }
                .font(.subheadline.bold())
                .foregroundColor(.yellow)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color.black.opacity(0.88))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 14)
        .padding(.bottom, 10)
    }

    /// Takes the call off the list at once and offers Undo; the server is
    /// told only when Undo was not used. The call records on the server stay.
    private func removeCall(_ call: CallRecord) {
        if let previous = pendingRemoval {
            commitRemoval(previous)
        }
        withAnimation {
            appState.callHistory.removeAll { $0.id == call.id }
            pendingRemoval = call
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: undoSeconds * 1_000_000_000)
            if pendingRemoval?.id == call.id {
                commitRemoval(call)
            }
        }
    }

    private func undoRemoval() {
        guard let call = pendingRemoval else { return }
        withAnimation {
            pendingRemoval = nil
            if !appState.callHistory.contains(where: { $0.id == call.id }) {
                appState.callHistory.append(call)
                appState.callHistory.sort { $0.calldate > $1.calldate }
            }
        }
    }

    private func commitRemoval(_ call: CallRecord) {
        if pendingRemoval?.id == call.id {
            withAnimation { pendingRemoval = nil }
        }
        guard let key = call.callKey, !key.isEmpty else { return }
        hideOnServer(callKeys: [key])
    }

    private func clearHistory() {
        pendingRemoval = nil
        hideOnServer(callKeys: nil)
    }

    /// callKeys nil clears the whole history.
    private func hideOnServer(callKeys: [String]?) {
        guard let token = appState.token else { return }
        let baseUrl = appState.baseUrl
        Task { @MainActor in
            do {
                try await ApiClient.shared.hideCalls(baseUrl: baseUrl, token: token, callKeys: callKeys)
                if callKeys == nil {
                    appState.callHistory.removeAll()
                }
            } catch {
                actionError = L("Could not remove: %@", error.localizedDescription)
            }
            await appState.refreshCallHistory()
            dropPendingRemoval()
        }
    }

    /// A reload brings back a call whose Undo is still offered: keep it hidden.
    private func dropPendingRemoval() {
        if let pending = pendingRemoval {
            appState.callHistory.removeAll { $0.id == pending.id }
        }
    }
}
