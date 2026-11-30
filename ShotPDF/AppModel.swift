import Foundation
import StoreKit
import SwiftUI

enum Screen: Equatable { case home, batch, layout, preview, split, finished, settings, history }
enum PickMode: Equatable { case new, append, replace(UUID) }

struct ArchivedPDF: Identifiable, Codable {
    var result: PDFResult
    let createdAt: Date
    var keepsLegacyAccess: Bool? = nil
    var id: URL { result.url.deletingLastPathComponent() }
}

struct History: Codable {
    static let freeDays = 30
    var progress = ReviewProgress()
    var milestonePending = false
    var documents: [ArchivedPDF] = []
    var usedFeatures: Set<PremiumFeature> = []
    private(set) var recent: PDFResult?

    private enum CodingKeys: String, CodingKey { case progress, milestonePending, documents, usedFeatures, recent }

    init() {}

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        progress = try values.decodeIfPresent(ReviewProgress.self, forKey: .progress) ?? ReviewProgress()
        milestonePending = try values.decodeIfPresent(Bool.self, forKey: .milestonePending) ?? false
        documents = try values.decodeIfPresent([ArchivedPDF].self, forKey: .documents) ?? []
        usedFeatures = try values.decodeIfPresent(Set<PremiumFeature>.self, forKey: .usedFeatures) ?? []
        recent = try values.decodeIfPresent(PDFResult.self, forKey: .recent)
    }

    mutating func resolveFiles(in workspace: Workspace, now: Date) {
        if let recent, documents.isEmpty {
            documents = [ArchivedPDF(result: recent, createdAt: .distantPast, keepsLegacyAccess: true)]
        }
        recent = nil
        documents = documents.compactMap { entry in
            var result = entry.result
            let directory = result.url.deletingLastPathComponent().lastPathComponent
            guard UUID(uuidString: directory) != nil else { return nil }
            result.url = workspace.output.appendingPathComponent(directory).appendingPathComponent(result.url.lastPathComponent)
            guard FileManager.default.fileExists(atPath: result.url.path) else { return nil }
            let date = entry.createdAt == .distantPast
                ? (try? result.url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? now
                : entry.createdAt
            return ArchivedPDF(result: result, createdAt: date, keepsLegacyAccess: entry.keepsLegacyAccess)
        }
    }

    func visibleDocuments(at now: Date, full: Bool) -> [ArchivedPDF] {
        guard !full else { return documents }
        let cutoff = Calendar.current.date(byAdding: .day, value: -Self.freeDays, to: now) ?? now
        return documents.filter { $0.keepsLegacyAccess == true || $0.createdAt >= cutoff }
    }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var screen: Screen = .home
    @Published private(set) var draft: Draft?
    @Published private(set) var defaults = Layout()
    @Published private(set) var preview: PDFResult?
    @Published private(set) var finished: PDFResult?
    @Published private(set) var history = History()
    @Published private(set) var importing = false
    @Published private(set) var rendering = false
    @Published private(set) var entitlement: Entitlement?
    @Published private(set) var now = Date()
    @Published private(set) var firstFreeImages = false
    @Published private(set) var approvedFeatures: Set<PremiumFeature> = []
    @Published private(set) var viewingFullHistory = false
    @Published private(set) var readingArchive = false
    private(set) var archiveOrigin: Screen = .history
    @Published var upgradeForImageLimit = false
    @Published var page = 1
    @Published var problem: String?
    @Published var notice: String?

    let workspace: Workspace
    let purchases = Purchases()
    private let keychain = PurchaseDisk()
    private let clock: () -> Date
    private var cachedRequest: RenderRequest?
    private var renderTask: Task<PDFResult, Error>?
    private var retryRender: (preview: Bool, firstFreeImages: Bool, cleanPDF: Bool)?
    private var failedSources: [UUID: ImportSource] = [:]
    private var pendingNew: [(Shot, ImportSource)] = []
    private var undoDraft: Draft?
    private var expiryTask: Task<Void, Never>?
    private var reviewCandidate = false
    private var workspaceReady = false

    init(workspace supplied: Workspace? = nil, clock: @escaping () -> Date = Date.init,
         loadEntitlement: (() throws -> Entitlement)? = nil) {
        self.clock = clock
        let files = FileManager.default
        let base = files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let name = Launch.isTesting || Launch.hostedTests ? "ShotPDF-Testing" : "ShotPDF"
        workspace = supplied ?? Workspace(root: base.appendingPathComponent(name, isDirectory: true))
        do {
            if supplied == nil && Launch.isTesting && Launch.arguments.contains("-reset") &&
                files.fileExists(atPath: workspace.root.path) {
                try files.removeItem(at: workspace.root)
            }
            try workspace.prepare()
            workspaceReady = true
            draft = try workspace.loadDraft()
            let preferences = workspace.root.appendingPathComponent("layout.json")
            if let data = try? Data(contentsOf: preferences),
               let layout = try? JSONDecoder().decode(Layout.self, from: data), layout.isValid {
                defaults = layout
            }
            if files.fileExists(atPath: workspace.progressURL.path) {
                history = try JSONDecoder().decode(History.self, from: Data(contentsOf: workspace.progressURL))
                history.resolveFiles(in: workspace, now: clock())
                finished = history.documents.first?.result
            }
            workspace.pruneImages(keeping: Set(draft?.shots.map(\.id) ?? []))
            pruneOutput()
            cleanTransferFiles()
        } catch {
            problem = ShotError.disk(error).localizedDescription
        }
        do {
            if let loadEntitlement {
                entitlement = try loadEntitlement()
            } else if Launch.isTesting || Launch.hostedTests {
                let start = clock()
                let old = Launch.arguments.contains("-legacy-entitlement")
                entitlement = Entitlement(firstOpen: start, purchasedPro: Launch.arguments.contains("-ui-pro"),
                                          trialDays: old ? Entitlement.legacyTrialDays : 0)
            } else {
                entitlement = try keychain.load(clock: clock)
            }
        } catch {
            problem = ShotError.disk(error).localizedDescription
        }
        now = clock()
        if Launch.arguments.contains("-paywall") { screen = .settings }
    }

    var hasPro: Bool { entitlement?.hasPro(at: now) ?? Launch.freePeriod }
    private var welcomeFlag: URL { workspace.root.appendingPathComponent("welcome-paywall-shown") }
    var shouldShowWelcome: Bool {
        workspaceReady && !Launch.hostedTests && !Launch.arguments.contains("-skip-first-paywall") &&
        entitlement?.eligibleForWelcomeOffer == true && !FileManager.default.fileExists(atPath: welcomeFlag.path)
    }

    func markWelcomeShown() {
        do { try Data().write(to: welcomeFlag, options: .atomic) }
        catch { problem = ShotError.disk(error).localizedDescription }
    }

    var layout: Layout { draft?.layout ?? defaults }
    var outputLayout: Layout { layout.effective(pro: hasPro, approved: approvedFeatures) }
    var outputQuality: PDFQuality { allows(.compactPDF) ? draft?.quality ?? .clear : .clear }
    var previewIsClean: Bool { cachedRequest?.pro ?? hasPro }
    var previewUsesCleanOffer: Bool { !hasPro && previewIsClean }
    var visibleHistory: [ArchivedPDF] { history.visibleDocuments(at: now, full: hasPro || viewingFullHistory) }
    var hasOlderPDFs: Bool { visibleHistory.count < history.documents.count }
    var recentPDF: ArchivedPDF? { visibleHistory.first }
    var canUndo: Bool { undoDraft != nil }
    var canRetryImport: Bool {
        !pendingNew.isEmpty || draft?.shots.contains(where: { !$0.available && failedSources[$0.id] != nil }) == true
    }
    var canRetryRender: Bool { retryRender != nil }
    var busy: Bool { importing || rendering }
    var hasMissing: Bool { draft?.shots.contains(where: { !$0.available }) == true }
    var overLimit: Bool { !hasPro && (draft?.shots.count ?? 0) > Draft.freeImageLimit }
    var canAppend: Bool { hasPro || (draft?.shots.count ?? 0) < Draft.freeImageLimit }
    var longCount: Int {
        draft?.shots.filter { PagePlan.isLong($0, layout: outputLayout, pro: hasPro) }.count ?? 0
    }

    func allows(_ feature: PremiumFeature) -> Bool { hasPro || approvedFeatures.contains(feature) }
    func canSample(_ feature: PremiumFeature) -> Bool { !history.usedFeatures.contains(feature) }

    func approveSample(_ feature: PremiumFeature) -> Bool {
        refreshClock()
        guard !hasPro else { return true }
        guard canSample(feature) else { return false }
        approvedFeatures.insert(feature)
        return true
    }

    func begin() async {
        refreshClock()
        await purchases.start { [weak self] transaction in try self?.accept(transaction) }
    }

    func refreshClock() {
        let before = hasPro
        now = clock()
        if before != hasPro {
            invalidatePreview()
            if screen == .split { screen = .batch }
        }
        expiryTask?.cancel()
        if let entitlement, !entitlement.purchasedPro, entitlement.hasPro(at: now, free: false) {
            let seconds = entitlement.trialEnd.timeIntervalSince(now)
            expiryTask = Task { [weak self] in
                do {
                    try await Task.sleep(for: .seconds(seconds + 0.1))
                    self?.refreshClock()
                } catch {}
            }
        }
    }

    func accept(_ transaction: StoreKit.Transaction) throws {
        guard var value = entitlement else { throw ShotError.storage }
        let before = hasPro
        if transaction.productID == Launch.proID {
            value.purchasedPro = transaction.revocationDate == nil
        } else if Purchases.isLegacyTrial(transaction.productID) {
            guard transaction.revocationDate == nil else { return }
            value.restoreLegacyTrial(purchasedAt: transaction.originalPurchaseDate)
        } else { throw ShotError.store }
        guard value != entitlement else { return }
        try keychain.save(value)
        entitlement = value
        refreshClock()
        if before != hasPro {
            invalidatePreview()
            if screen == .split { screen = .batch }
        }
    }

    @discardableResult
    func updateLayout(_ value: Layout, applyToDraft: Bool) -> Bool {
        guard value.isValid else { return false }
        if applyToDraft, var edit = draft {
            if edit.layout.margin != value.margin || edit.layout.numbers != value.numbers || edit.layout.date != value.date {
                edit.cuts = [:]
            }
            edit.layout = value
            guard commit(edit) else { return false }
        }
        do {
            let url = workspace.root.appendingPathComponent("layout.json")
            try JSONEncoder().encode(value).write(to: url, options: .atomic)
            defaults = value
            return true
        } catch { problem = ShotError.disk(error).localizedDescription; return false }
    }

    @discardableResult
    private func commit(_ next: Draft?, undoable: Bool = false) -> Bool {
        guard workspaceReady else { problem = L.t("error.storage"); return false }
        do {
            try workspace.save(next)
            if undoable { undoDraft = draft }
            draft = next
            invalidatePreview()
            return true
        } catch {
            problem = ShotError.disk(error).localizedDescription
            return false
        }
    }

    private func invalidatePreview() {
        if let preview, !history.documents.contains(where: { $0.result.url == preview.url }) {
            try? FileManager.default.removeItem(at: preview.url.deletingLastPathComponent())
        }
        preview = nil
        cachedRequest = nil
    }

    func order(_ order: ShotOrder) {
        guard !rendering, var draft, draft.order != order else { return }
        draft.sort(order)
        commit(draft, undoable: true)
    }

    func move(_ id: UUID, to index: Int) {
        guard !rendering, var draft else { return }
        let old = draft
        draft.move(id, to: index)
        if old != draft { commit(draft, undoable: true) }
    }

    func remove(_ id: UUID) {
        guard !busy, var draft else { return }
        draft.shots.removeAll { $0.id == id }
        draft.cuts[id] = nil
        if commit(draft, undoable: true) { notice = L.t("notice.removed") }
    }

    func removeMissing() {
        guard !busy, var draft else { return }
        let ids = draft.shots.filter { !$0.available }.map(\.id)
        draft.shots.removeAll { !$0.available }
        for id in ids { draft.cuts[id] = nil }
        if commit(draft, undoable: true) { notice = L.t("notice.removed") }
    }

    func clearDraft() {
        guard !busy, draft != nil else { return }
        if commit(nil, undoable: true) { notice = L.t("notice.deleted") }
    }

    func undo() {
        guard !busy, var restore = undoDraft else { return }
        let current = Dictionary(uniqueKeysWithValues: (draft?.shots ?? []).map { ($0.id, $0) })
        restore.shots = restore.shots.map { current[$0.id] ?? $0 }
        if commit(restore) {
            undoDraft = nil
            notice = L.t("notice.undone")
        }
    }

    func updateQuality(_ value: PDFQuality) {
        guard value == .clear || allows(.compactPDF) else { return }
        guard var draft, draft.quality != value else { return }
        draft.quality = value
        commit(draft)
    }

    func updateCuts(_ value: [Int: Int], for id: UUID) -> Bool {
        guard allows(.manualSplit), allows(.longSplit), var draft else { return false }
        draft.cuts[id] = value.isEmpty ? nil : value
        return commit(draft, undoable: true)
    }

    func ingest(_ sources: [ImportSource], mode: PickMode) async {
        guard !sources.isEmpty, !busy, workspaceReady else { return }
        refreshClock()
        if !hasPro {
            let resultingCount: Int
            switch mode {
            case .new: resultingCount = sources.count
            case .append: resultingCount = (draft?.shots.count ?? 0) + sources.count
            case .replace: resultingCount = 0
            }
            if resultingCount > Draft.freeImageLimit { upgradeForImageLimit = true; return }
        }
        problem = nil
        notice = nil
        switch mode {
        case .new:
            pendingNew = sources.enumerated().map { (Shot(selected: $0.offset, issue: .unavailable), $0.element) }
            await importQueue(pendingNew, new: true)
        case .append:
            guard var edit = draft else { return }
            let offset = (edit.shots.map(\.selected).max() ?? -1) + 1
            let tasks = sources.enumerated().map { (Shot(selected: offset + $0.offset, issue: .unavailable), $0.element) }
            edit.shots += tasks.map { $0.0 }
            undoDraft = nil
            guard commit(edit) else { return }
            await importQueue(tasks, new: false)
        case .replace(let id):
            guard let shot = draft?.shots.first(where: { $0.id == id && !$0.available }),
                  let replacement = sources.first else { return }
            undoDraft = nil
            await importQueue([(shot, replacement)], new: false)
        }
    }

    func retryImports() async {
        guard !busy else { return }
        refreshClock()
        problem = nil
        if !pendingNew.isEmpty {
            if !hasPro && pendingNew.count > Draft.freeImageLimit { upgradeForImageLimit = true; return }
            await importQueue(pendingNew, new: true)
        } else if let draft {
            let queue = draft.shots.compactMap { shot -> (Shot, ImportSource)? in
                guard !shot.available, let source = failedSources[shot.id] else { return nil }
                return (shot, source)
            }
            await importQueue(queue, new: false)
        }
    }

    private func importQueue(_ queue: [(Shot, ImportSource)], new: Bool) async {
        guard !queue.isEmpty else { return }
        importing = true
        defer { importing = false }
        var started = !new
        var pending: [Shot] = []
        let workspace = self.workspace
        let lookup = Dictionary(uniqueKeysWithValues: queue.map { ($0.0.id, $0.1) })
        await withTaskGroup(of: Shot.self) { group in
            var iterator = queue.makeIterator()
            for _ in 0..<3 {
                guard let (shot, source) = iterator.next() else { break }
                group.addTask { await source.load(for: shot, workspace: workspace) }
            }
            while let result = await group.next() {
                if let (shot, source) = iterator.next() {
                    group.addTask { await source.load(for: shot, workspace: workspace) }
                }
                pending.append(result)
                if !started && result.available {
                    var edit = Draft(shots: queue.map { $0.0 }, layout: defaults)
                    apply(pending, to: &edit)
                    if commit(edit) {
                        undoDraft = nil
                        failedSources = lookup
                        pendingNew = []
                        screen = .batch
                        started = true
                        pending = []
                        for shot in edit.shots where shot.available { failedSources[shot.id] = nil }
                    }
                } else if started && pending.count >= 6 {
                    if install(pending, lookup: lookup) { pending = [] }
                }
            }
        }
        if started {
            if !pending.isEmpty { _ = install(pending, lookup: lookup) }
            if problem == nil {
                workspace.pruneImages(keeping: Set((draft?.shots ?? []).map(\.id) + (undoDraft?.shots ?? []).map(\.id)))
            }
        } else if problem == nil {
            problem = (pending.contains { $0.issue == .noSpace } ? ShotError.noSpace : .missing).localizedDescription
        }
    }

    private func apply(_ results: [Shot], to draft: inout Draft) {
        let byID = Dictionary(uniqueKeysWithValues: results.map { ($0.id, $0) })
        draft.shots = draft.shots.map { byID[$0.id] ?? $0 }
        draft.sort(draft.order)
    }

    private func install(_ results: [Shot], lookup: [UUID: ImportSource]) -> Bool {
        guard var edit = draft else { return false }
        apply(results, to: &edit)
        guard commit(edit) else { return false }
        for shot in results { failedSources[shot.id] = shot.available ? nil : lookup[shot.id] }
        return true
    }

    func render(openPreview: Bool, firstFreeImages: Bool = false, cleanPDF: Bool = false) async {
        guard !busy, let draft else { return }
        refreshClock()
        guard !cleanPDF || allows(.cleanPDF) else { return }
        problem = nil
        notice = nil
        retryRender = (openPreview, firstFreeImages, cleanPDF)
        self.firstFreeImages = firstFreeImages
        do {
            let fullAccess = hasPro
            let shots = try draft.exportShots(pro: fullAccess, firstFreeImages: firstFreeImages)
            if openPreview { screen = .preview }
            let day = screen == .preview ? cachedRequest?.localDay : nil
            let request = RenderRequest(shots: shots, layout: outputLayout,
                                        quality: outputQuality, cuts: allows(.manualSplit) ? draft.cuts : [:],
                                        pro: fullAccess || cleanPDF,
                                        localDay: day ?? Calendar.current.startOfDay(for: now))
            rendering = true
            defer { rendering = false; renderTask = nil }
            let result: PDFResult
            if let preview, cachedRequest == request {
                result = preview
            } else {
                invalidatePreview()
                let workspace = self.workspace
                let worker = Task.detached(priority: .userInitiated) {
                    try PDFExport.make(request, workspace: workspace)
                }
                renderTask = worker
                result = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: { worker.cancel() }
                refreshClock()
                guard !worker.isCancelled, !Task.isCancelled, fullAccess == hasPro else {
                    try? FileManager.default.removeItem(at: result.url.deletingLastPathComponent())
                    if fullAccess != hasPro { throw ShotError.freeLimit }
                    throw CancellationError()
                }
                preview = result
                cachedRequest = request
                page = min(max(1, page), result.pageCount)
            }
            if !openPreview { try finish(result, request: request) }
            retryRender = nil
        } catch is CancellationError {
            retryRender = nil
        } catch {
            problem = ShotError.disk(error).localizedDescription
        }
    }

    func cancelRender() { renderTask?.cancel() }

    func retryPDF() async {
        guard let retryRender else { return }
        await render(openPreview: retryRender.preview, firstFreeImages: retryRender.firstFreeImages,
                     cleanPDF: retryRender.cleanPDF)
    }

    private func finish(_ result: PDFResult, request: RenderRequest) throws {
        var next = history
        next.progress.recordExport(at: now)
        if result.sourceCount >= 50 && !next.progress.earnedMilestone {
            next.progress.earnedMilestone = true
            next.milestonePending = true
        } else { next.milestonePending = false }
        let entry = ArchivedPDF(result: result, createdAt: now)
        next.documents.removeAll { $0.id == entry.id }
        next.documents.insert(entry, at: 0)
        var used: Set<PremiumFeature> = []
        if !hasPro {
            used = request.layout.advancedFeatures
            if result.splits.isEmpty { used.remove(.longSplit) }
            if result.splits.contains(where: { request.cuts[$0.id]?.isEmpty == false }) { used.insert(.manualSplit) }
            if request.quality == .compact { used.insert(.compactPDF) }
            if request.pro { used.insert(.cleanPDF) }
            next.usedFeatures.formUnion(used)
        }
        try persist(next)
        approvedFeatures.subtract(used)
        finished = result
        readingArchive = false
        screen = .finished
        reviewCandidate = true
    }

    func showFullHistory() {
        guard allows(.history) else { return }
        viewingFullHistory = true
    }

    func openPDF(_ entry: ArchivedPDF) {
        guard visibleHistory.contains(where: { $0.id == entry.id }) else { return }
        let isOlder = !history.visibleDocuments(at: now, full: false).contains { $0.id == entry.id }
        if !hasPro && isOlder {
            guard approvedFeatures.contains(.history) else { return }
            var next = history
            next.usedFeatures.insert(.history)
            do { try persist(next) }
            catch { problem = ShotError.disk(error).localizedDescription; return }
            approvedFeatures.remove(.history)
            viewingFullHistory = false
        }
        finished = entry.result
        archiveOrigin = screen
        readingArchive = true
        screen = .finished
    }

    func closeHistory() {
        viewingFullHistory = false
        screen = .home
    }

    func removePDF(_ entry: ArchivedPDF) {
        guard !busy, visibleHistory.contains(where: { $0.id == entry.id }) else { return }
        var next = history
        next.documents.removeAll { $0.id == entry.id }
        do { try persist(next) }
        catch { problem = ShotError.disk(error).localizedDescription; return }
        if preview?.url == entry.result.url { invalidatePreview() }
        if finished?.url == entry.result.url { finished = nil }
        pruneOutput()
    }

    func rename(_ input: String) -> Bool {
        guard let result = finished, let name = PDFExport.name(input) else {
            problem = L.t("error.name")
            return false
        }
        guard name != result.url.lastPathComponent else { return true }
        let directory = result.url.deletingLastPathComponent()
        let url = directory.appendingPathComponent(name)
        do {
            try FileManager.default.moveItem(at: result.url, to: url)
            let renamed = PDFResult(url: url, pageCount: result.pageCount, byteCount: result.byteCount,
                                    sourceCount: result.sourceCount, splits: result.splits)
            var next = history
            if let index = next.documents.firstIndex(where: { $0.result.url == result.url }) {
                next.documents[index].result = renamed
            }
            do { try persist(next) }
            catch {
                try? FileManager.default.moveItem(at: url, to: result.url)
                throw error
            }
            if preview?.url == result.url { preview = renamed }
            finished = renamed
            problem = nil
            return true
        } catch {
            problem = ShotError.disk(error).localizedDescription
            return false
        }
    }

    func dismissMilestone() {
        guard history.milestonePending else { return }
        var next = history
        next.milestonePending = false
        do { try persist(next) }
        catch { problem = ShotError.disk(error).localizedDescription }
    }

    private func persist(_ next: History) throws {
        try JSONEncoder().encode(next).write(to: workspace.progressURL, options: .atomic)
        history = next
    }

    func takeReviewRequest() -> Bool {
        guard !Launch.isTesting, reviewCandidate, screen == .home, !busy,
              problem == nil, !history.milestonePending else { return false }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        guard history.progress.eligible(version: version) else { return false }
        var next = history
        next.progress.markRequested(version: version)
        do {
            try persist(next)
            reviewCandidate = false
            return true
        } catch { return false }
    }

    private func pruneOutput() {
        let files = FileManager.default
        var keep = Set(history.documents.map { $0.id.lastPathComponent })
        if let preview { keep.insert(preview.url.deletingLastPathComponent().lastPathComponent) }
        for url in (try? files.contentsOfDirectory(at: workspace.output, includingPropertiesForKeys: nil)) ?? [] {
            if UUID(uuidString: url.lastPathComponent) != nil && !keep.contains(url.lastPathComponent) {
                try? files.removeItem(at: url)
            }
        }
    }

    private func cleanTransferFiles() {
        let files = FileManager.default
        for url in (try? files.contentsOfDirectory(at: files.temporaryDirectory, includingPropertiesForKeys: nil)) ?? [] {
            if url.lastPathComponent.hasPrefix("ShotImport-") || url.lastPathComponent.hasPrefix("ShotShare-") {
                try? files.removeItem(at: url)
            }
        }
    }
}
