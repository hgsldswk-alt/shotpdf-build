import SwiftUI
import UIKit

struct SettingsScreen: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openURL) private var openURL
    let back: () -> Void
    let layout: () -> Void
    let preset: () -> Void
    let purchases: () -> Void
    let help: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 19) {
                ScreenHeader(title: L.t("settings.title"), id: "settings", back: back) { EmptyView() }
                if !Launch.freePeriod { premium }
                Text(L.t("settings.presets")).font(.headline)
                VStack(spacing: 0) {
                    RowButton(title: L.t("settings.default"), symbol: "square.grid.2x2", id: "settings.layout",
                              value: L.f("settings.grid", model.defaults.effective(pro: model.hasPro,
                                                                                 approved: model.approvedFeatures).grid.rawValue), action: layout)
                    Divider().overlay(Theme.line)
                    RowButton(title: L.t("preset.copy"), symbol: "square.on.square", id: "settings.copy", tone: .amber) {
                        do {
                            UIPasteboard.general.string = try Preset.encode(model.defaults)
                            model.notice = L.t("notice.copied")
                        } catch { model.problem = L.t("error.preset") }
                    }
                    Divider().overlay(Theme.line)
                    RowButton(title: L.t("preset.import"), symbol: "viewfinder", id: "settings.preset", tone: .green, action: preset)
                }.panel()
                VStack(spacing: 0) {
                    if !Launch.freePeriod {
                        RowButton(title: L.t("purchase.restore"), symbol: "arrow.counterclockwise", id: "settings.restore") {
                            Task {
                                await model.purchases.restore(accept: model.accept)
                                model.notice = model.purchases.notice
                                model.problem = model.purchases.problem
                            }
                        }
                        Divider().overlay(Theme.line)
                    }
                    RowButton(title: L.t("settings.clear"), symbol: "trash", id: "settings.clear", tone: .amber) {
                        model.clearDraft()
                    }.disabled(model.draft == nil || model.busy)
                    Divider().overlay(Theme.line)
                    RowButton(title: L.t("settings.help"), symbol: "info.circle", id: "settings.help", tone: .green, action: help)
                    Divider().overlay(Theme.line)
                    RowButton(title: L.t("settings.feedback"), symbol: "envelope", id: "settings.feedback", value: "2522855586@qq.com") {
                        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
                        if let url = URL(string: "mailto:2522855586@qq.com?subject=Screenshot%20PDF%20\(version)%20Feedback") {
                            openURL(url)
                        }
                    }
                }.panel()
            }
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 21)
        }
    }

    private var premium: some View {
        let purchased = model.entitlement?.purchasedPro == true
        return Button(action: purchases) {
            HStack(spacing: 13) {
                IconBox(symbol: purchased ? "checkmark.seal" : "doc.badge.checkmark", tone: .amber)
                VStack(alignment: .leading, spacing: 5) {
                    Text(L.t(purchased ? "purchase.active" : "purchase.title")).font(.headline)
                    Text(model.hasPro && !purchased ? PurchaseCopy.status(model) : L.t("purchase.heroSubtitle"))
                        .font(.caption).foregroundStyle(.white.opacity(0.9))
                }.fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption.bold()).accessibilityHidden(true)
            }.foregroundStyle(.white).padding(17).frame(maxWidth: .infinity, minHeight: 80, alignment: .leading)
                .background(Theme.premiumGradient, in: RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(.plain).accessibilityIdentifier("settings.purchase")
    }
}

@MainActor
private enum PurchaseCopy {
    static func status(_ model: AppModel) -> String {
        if let entitlement = model.entitlement {
            if entitlement.purchasedPro { return L.t("purchase.active") }
            if model.hasPro { return L.f("purchase.days", entitlement.remainingDays(at: model.now)) }
        }
        return L.t("purchase.expired")
    }
}

struct PurchaseSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var purchases: Purchases
    var onClose: (() -> Void)? = nil

    private var purchased: Bool { model.entitlement?.purchasedPro == true }
    private var displayPrice: String? {
        purchases.product?.displayPrice ?? (Launch.arguments.contains("-paywall") ? "$2.99" : nil)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScreenHeader(title: L.t("purchase.title"), id: "purchase") {
                Button {
                    if let onClose { onClose() } else { dismiss() }
                } label: {
                    Image(systemName: "xmark").font(.subheadline.bold())
                        .frame(width: 44, height: 44).background(Theme.blueWash, in: Circle())
                }
                .buttonStyle(.plain).foregroundStyle(Theme.accent)
                .accessibilityLabel(L.t(onClose == nil ? "action.close" : "purchase.continueFree"))
                .accessibilityIdentifier("purchase.close")
            }.padding(.horizontal, 20).padding(.vertical, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    hero
                    VStack(alignment: .leading, spacing: 12) {
                        benefit("purchase.batch", "purchase.batchDetail", symbol: "square.stack", tone: .blue)
                        benefit("purchase.clean", "purchase.cleanDetail", symbol: "doc.badge.checkmark", tone: .green)
                        benefit("purchase.split", "purchase.splitDetail", symbol: "scissors", tone: .amber)
                        benefit("purchase.layout", "purchase.layoutDetail", symbol: "slider.horizontal.3", tone: .blue)
                        benefit("history.full", "purchase.historyDetail", symbol: "clock.arrow.circlepath", tone: .green)
                    }.padding(14).panel()
                    comparison
                }.padding(.horizontal, 20).padding(.vertical, 8)
            }
            checkout
        }
        .background(Theme.background.ignoresSafeArea()).tint(Theme.accent)
        .task { if !purchased { await purchases.loadProduct() } }
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 6) {
            ContactSheetIllustration(height: 125)
            Text(L.t("purchase.hero")).font(.title2.bold()).foregroundStyle(.white)
            Text(L.t("purchase.heroSubtitle")).font(.subheadline).foregroundStyle(.white.opacity(0.9))
            StatusPill(title: PurchaseCopy.status(model), tone: model.hasPro ? .green : .amber)
                .accessibilityIdentifier(model.hasPro ? "purchase.available" : "purchase.expired")
                .padding(.top, 4)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(17)
            .background(Theme.premiumGradient, in: RoundedRectangle(cornerRadius: 18))
    }

    private func benefit(_ title: String, _ detail: String, symbol: String, tone: Tone) -> some View {
        IconRow(title: L.t(title), symbol: symbol, tone: tone, subtitle: L.t(detail))
            .accessibilityElement(children: .combine)
    }

    private var comparison: some View {
        SwiftUI.Grid(alignment: .leading, horizontalSpacing: 9, verticalSpacing: 10) {
            GridRow {
                Text(L.t("purchase.compare")).bold()
                Text(L.t("purchase.expired")).bold()
                Text(L.t("purchase.locked")).bold().foregroundStyle(Theme.accent)
            }
            Divider().gridCellUnsizedAxes(.horizontal)
            comparisonRow("purchase.images", "purchase.upToFive", "purchase.unlimited")
            comparisonRow("purchase.pdf", "purchase.withMark", "purchase.withoutMark")
            comparisonRow("layout.title", "purchase.basicLayout", "purchase.allLayouts")
            comparisonRow("history.title", "history.recent", "purchase.allHistory")
        }.font(.caption).foregroundStyle(Theme.ink).frame(maxWidth: .infinity, alignment: .leading)
            .padding(14).panel(Theme.blueWash, shadow: false)
    }

    private func comparisonRow(_ item: String, _ free: String, _ premium: String) -> some View {
        GridRow {
            Text(L.t(item)).foregroundStyle(Theme.muted)
            Text(L.t(free))
            Text(L.t(premium)).fontWeight(.semibold).foregroundStyle(Theme.accent)
        }
    }

    private var checkout: some View {
        VStack(spacing: 4) {
            if let problem = purchases.problem { Callout(text: problem) }
            if let notice = purchases.notice { Callout(text: notice, tone: .green) }
            if !purchased {
                if let displayPrice {
                    PrimaryButton(title: L.f("purchase.buyPrice", displayPrice), symbol: "lock.open", id: "purchase.buy",
                                  subtitle: L.t("purchase.oneTime")) {
                        Task { await purchases.buy(accept: model.accept) }
                    }.disabled(purchases.busy)
                } else if purchases.loading {
                    ProgressView(L.t("purchase.loading")).frame(maxWidth: .infinity, minHeight: 52)
                } else {
                    PrimaryButton(title: L.t("purchase.reload"), symbol: "arrow.clockwise", id: "purchase.reload", kind: .secondary) {
                        Task { await purchases.loadProduct() }
                    }
                }
            }
            Text(L.t("purchase.noAds")).font(.caption).foregroundStyle(Theme.muted).padding(.top, 3)
            HStack(spacing: 8) {
                if onClose != nil && !purchased {
                    Button(L.t("purchase.continueFree")) { onClose?() }
                        .accessibilityIdentifier("purchase.continueFree")
                        .frame(minHeight: 44)
                    Spacer(minLength: 4)
                }
                Button(L.t("purchase.restore")) {
                    Task { await purchases.restore(accept: model.accept) }
                }.disabled(purchases.busy)
                    .accessibilityIdentifier("purchase.restore").frame(minHeight: 44)
                if purchases.busy { ProgressView() }
            }.font(.subheadline.weight(.semibold)).multilineTextAlignment(.center)
        }
        .padding(.horizontal, 20).padding(.top, 10)
        .background { Theme.background.shadow(color: Theme.ink.opacity(0.07), radius: 12, y: -4) }
    }
}

struct PresetSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @FocusState private var editing: Bool
    let upgrade: () -> Void

    private var decoded: Layout? { try? Preset.decode(text) }

    var body: some View {
        SheetFrame(title: L.t("preset.import"), id: "preset") {
            Text(L.t("preset.hint")).font(.subheadline).foregroundStyle(Theme.muted)
            TextField(L.t("preset.placeholder"), text: $text, axis: .vertical)
                .textInputAutocapitalization(.never).autocorrectionDisabled().lineLimit(2...4)
                .padding(12).panel(shadow: false).focused($editing).accessibilityIdentifier("preset.code")
            if Launch.isTesting, let sample = ProcessInfo.processInfo.environment["SHOTPDF_TEST_PASTE"] {
                PrimaryButton(title: L.t("preset.paste"), symbol: "clipboard", id: "preset.paste", kind: .secondary) {
                    text = sample
                }
            } else {
                PasteButton(payloadType: String.self) { values in
                    if let value = values.first { text = value; editing = false }
                }
                .buttonBorderShape(.roundedRectangle(radius: 12))
                .accessibilityIdentifier("preset.paste")
            }
            if let value = decoded {
                VStack(alignment: .leading, spacing: 8) {
                    IconRow(title: L.f("settings.grid", value.grid.rawValue), symbol: "square.grid.2x2")
                    Text(L.f("layout.mm", value.margin))
                    Text(L.t(value.numbers ? "preset.numbersOn" : "preset.numbersOff"))
                    Text(L.t(value.date ? "preset.dateOn" : "preset.dateOff"))
                    Text(L.t(value.splitLong ? "preset.splitOn" : "preset.splitOff"))
                }
                .font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
                .padding(14).panel().accessibilityIdentifier("preset.preview")
                if !model.hasPro && !value.advancedFeatures.isSubset(of: model.approvedFeatures) {
                    Callout(text: L.t("preset.locked"))
                    PrimaryButton(title: L.t("purchase.title"), symbol: "lock.open", id: "preset.upgrade",
                                  kind: .secondary, action: upgrade)
                }
            } else if !text.isEmpty {
                Callout(text: L.t("error.preset")).accessibilityIdentifier("preset.invalid")
            }
            PrimaryButton(title: L.t("action.apply"), symbol: "checkmark", id: "preset.apply") {
                guard let value = decoded else { return }
                guard model.updateLayout(value, applyToDraft: false) else { return }
                model.notice = L.t("notice.applied")
                dismiss()
            }.disabled(decoded == nil)
        }
    }
}

struct MarginSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let applyToDraft: Bool
    @State private var text = ""
    private var value: Layout { applyToDraft ? model.layout : model.defaults }
    private var number: Int? { Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) }

    var body: some View {
        SheetFrame(title: L.t("layout.margin"), id: "margin") {
            VStack(spacing: 0) {
                choice("margin.narrow", mm: 6)
                Divider().overlay(Theme.line)
                choice("margin.standard", mm: 10)
                Divider().overlay(Theme.line)
                choice("margin.wide", mm: 16)
            }.panel()
            Text(L.t("margin.custom")).font(.subheadline.weight(.semibold))
            TextField(L.t("margin.range"), text: $text).keyboardType(.numberPad)
                .padding(12).panel(shadow: false).accessibilityIdentifier("margin.custom")
            PrimaryButton(title: L.t("action.apply"), symbol: "checkmark", id: "margin.apply") {
                if let number { apply(number) }
            }.disabled(number.map { !(5...25).contains($0) } ?? true)
        }.onAppear { text = String(value.margin) }
    }

    private func choice(_ key: String, mm: Int) -> some View {
        RowButton(title: L.t(key), symbol: "viewfinder", id: key, value: L.f("layout.mm", mm)) { apply(mm) }
    }

    private func apply(_ mm: Int) {
        guard model.allows(.margins) else { dismiss(); return }
        var layout = value
        layout.margin = mm
        if model.updateLayout(layout, applyToDraft: applyToDraft) { dismiss() }
    }
}

struct RenameSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State var filename: String

    var body: some View {
        SheetFrame(title: L.t("finished.rename"), id: "rename") {
            TextField(L.t("rename.placeholder"), text: $filename)
                .padding(12).panel(shadow: false).accessibilityIdentifier("rename.name")
            if let problem = model.problem { Callout(text: problem) }
            PrimaryButton(title: L.t("action.apply"), symbol: "checkmark", id: "rename.apply") {
                if model.rename(filename) { dismiss() }
            }.disabled(PDFExport.name(filename) == nil)
        }
    }
}

struct HelpSheet: View {
    var body: some View {
        SheetFrame(title: L.t("settings.help"), id: "help") {
            Callout(text: L.t("help.steps"), tone: .blue)
            Callout(text: L.t("help.privacy"), tone: .green, icon: "checkmark.shield")
            Callout(text: L.t("help.files"), tone: .blue, icon: "folder")
        }
    }
}

struct ExamplePicker: View {
    let single: Bool
    let complete: ([Int]) -> Void
    @State private var chosen: [Int] = []

    var body: some View {
        SheetFrame(title: L.t("seed.title"), id: "examples") {
            if !single {
                PrimaryButton(title: L.t("seed.all"), symbol: "checkmark.rectangle", id: "examples.all", kind: .secondary) {
                    chosen = Array(1...24)
                }
            }
            PrimaryButton(title: L.t("seed.add"), symbol: "plus", id: "examples.add") { complete(chosen) }
                .disabled(chosen.isEmpty)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 58))], spacing: 8) {
                ForEach(1...24, id: \.self) { index in
                    Button {
                        if single { chosen = [index] }
                        else if chosen.contains(index) { chosen.removeAll { $0 == index } }
                        else { chosen.append(index) }
                    } label: {
                        Label("\(index)", systemImage: index == 24 ? "doc.text" : "photo")
                            .font(.caption.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 52)
                            .foregroundStyle(Theme.accent).panel(chosen.contains(index) ? Theme.blueWash : .white, shadow: false)
                    }
                    .buttonStyle(.plain).accessibilityIdentifier("examples.item.\(index)")
                    .accessibilityAddTraits(chosen.contains(index) ? .isSelected : [])
                }
            }
        }
    }
}

struct SheetFrame<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let id: String
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ScreenHeader(title: title, id: id) {
                    Button { dismiss() } label: {
                        Text(L.t("action.close")).font(.subheadline.weight(.semibold))
                            .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    }
                    .accessibilityIdentifier(id + ".close")
                }
                content
            }
            .foregroundStyle(Theme.ink).padding(20)
        }
        .background(Theme.background.ignoresSafeArea()).tint(Theme.accent)
    }
}
