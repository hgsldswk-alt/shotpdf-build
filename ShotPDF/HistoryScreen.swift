import SwiftUI

struct HistoryScreen: View {
    @EnvironmentObject private var model: AppModel
    @State private var deleteCandidate: ArchivedPDF?
    @State private var showingDelete = false
    let showFull: () -> Void

    var body: some View {
        let documents = model.visibleHistory
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ScreenHeader(title: L.t("history.title"), id: "history", back: model.closeHistory) { EmptyView() }
                if documents.isEmpty {
                    VStack(spacing: 6) {
                        ContactSheetIllustration(height: 120)
                        Text(L.t("history.empty")).font(.subheadline).foregroundStyle(Theme.muted)
                    }.frame(maxWidth: .infinity).padding().panel()
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(documents) { entry in
                            HStack(spacing: 0) {
                                Button { model.openPDF(entry) } label: {
                                    IconRow(title: entry.result.url.lastPathComponent, symbol: "doc.text",
                                            tone: .blue, subtitle: L.date(entry.createdAt))
                                        .padding(.horizontal, 12).padding(.vertical, 9).contentShape(Rectangle())
                                }.buttonStyle(.plain)
                                Button {
                                    deleteCandidate = entry
                                    showingDelete = true
                                } label: {
                                    Image(systemName: "trash").frame(width: 44, height: 44)
                                }.buttonStyle(.plain).foregroundStyle(Theme.muted)
                                    .accessibilityLabel(L.t("history.delete"))
                            }
                            if entry.id != documents.last?.id { Divider().overlay(Theme.line) }
                        }
                    }.panel()
                }
                if model.hasOlderPDFs {
                    RowButton(title: L.t("history.full"), symbol: "clock.arrow.circlepath", id: "history.full",
                              tone: .green, value: L.t("purchase.locked"), action: showFull).panel()
                }
            }.padding(.horizontal, 20).padding(.vertical, 12)
        }
        .confirmationDialog(L.t("history.delete"), isPresented: $showingDelete, titleVisibility: .visible,
                            presenting: deleteCandidate) { entry in
            Button(L.t("action.remove"), role: .destructive) { model.removePDF(entry) }
            Button(L.t("action.cancel"), role: .cancel) {}
        } message: { entry in
            Text(entry.result.url.lastPathComponent)
        }
    }
}
