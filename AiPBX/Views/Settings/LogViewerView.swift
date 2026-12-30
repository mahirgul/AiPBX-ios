import SwiftUI

public struct LogViewerView: View {
    @ObservedObject private var logManager = AppLogManager.shared
    @State private var filterLevel: String = "ALL"
    @State private var searchText: String = ""
    @State private var isSharePresented: Bool = false

    private let levels = ["ALL", "DEBUG", "INFO", "WARN", "ERROR"]

    public init() {}

    private var filteredLogs: [AppLogManager.LogEntry] {
        return logManager.logs.filter { entry in
            let matchesLevel = (filterLevel == "ALL") || (entry.level.rawValue == filterLevel)
            let matchesSearch = searchText.isEmpty ||
                entry.message.localizedCaseInsensitiveContains(searchText) ||
                entry.tag.localizedCaseInsensitiveContains(searchText)
            return matchesLevel && matchesSearch
        }
    }

    private var levelOptions: [SegmentedOption] {
        levels.map { SegmentedOption(id: $0, title: $0) }
    }

    public var body: some View {
        VStack(spacing: 0) {
            AppSubheaderBar {
                SegmentedPillBar(options: levelOptions, selection: $filterLevel)
                SearchBarView(text: $searchText, placeholder: L("Search logs..."))
            }

            // Logs List
            if filteredLogs.isEmpty {
                EmptyStateView(
                    icon: "text.alignleft",
                    title: L("No entries")
                )
                .background(AppTheme.groupedCanvas)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            ForEach(filteredLogs) { item in
                                HStack(alignment: .top, spacing: 8) {
                                    Text(item.level.rawValue)
                                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                                        .foregroundColor(levelColor(item.level))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 3)
                                        .background(levelColor(item.level).opacity(0.12))
                                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))

                                    VStack(alignment: .leading, spacing: 3) {
                                        Text("[\(item.tag)]")
                                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                            .foregroundColor(.secondary)

                                        Text(item.message)
                                            .font(.system(size: 11.5, design: .monospaced))
                                            .foregroundColor(.primary)
                                    }

                                    Spacer(minLength: 0)
                                }
                                .padding(10)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(AppTheme.cardSurface)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .stroke(AppTheme.cardBorder, lineWidth: 0.5)
                                        )
                                )
                                .id(item.id)
                            }
                        }
                        .padding(.horizontal, AppTheme.horizontalPadding)
                        .padding(.vertical, 12)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .background(AppTheme.groupedCanvas)
                }
            }
        }
        .background(AppTheme.groupedCanvas)
        .navigationBarTitle(L("System Logs"), displayMode: .inline)
        .navigationBarItems(
            trailing: HStack(spacing: 16) {
                Button(action: { logManager.clear() }) {
                    Image(systemName: "trash")
                        .foregroundColor(.red)
                }

                Button(action: { isSharePresented = true }) {
                    Image(systemName: "square.and.arrow.up")
                }
            }
        )
        .sheet(isPresented: $isSharePresented) {
            ShareSheet(activityItems: [logManager.exportLogsAsText()])
        }
    }

    private func levelColor(_ level: AppLogManager.LogEntry.Level) -> Color {
        switch level {
        case .debug: return .gray
        case .info: return .blue
        case .warn: return .orange
        case .error: return .red
        }
    }
}

public struct ShareSheet: UIViewControllerRepresentable {
    public let activityItems: [Any]

    public func makeUIViewController(context: Context) -> UIActivityViewController {
        return UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
    }

    public func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
