import SwiftUI
import Photos
import UIKit
#if canImport(SwipeCleanCore)
import SwipeCleanCore
#endif

@main struct SwipeCleanApp: App {
    @StateObject private var model = ReviewModel()
    var body: some Scene { WindowGroup { ReviewView().environmentObject(model).preferredColorScheme(model.state.darkTheme ? .dark : .light) } }
}

@MainActor final class ReviewModel: ObservableObject {
    @Published var state = ReviewState()
    @Published var authorization = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @Published var message: String?
    @Published var image: UIImage?
    @Published var asset: PHAsset?
    @Published var showingGrid = false
    private let manager = PHCachingImageManager()
    private var request: PHImageRequestID = PHInvalidImageRequestID
    private var generation = UUID()
    private let stateURL: URL = {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("review-state.json")
    }()
    private var stateLoaded = false
    private var persistenceBlocked = false
    init() {
        if FileManager.default.fileExists(atPath: stateURL.path) {
            do {
                state = try ReviewPersistence.load(from: stateURL); stateLoaded = true
                if state.deletionJournal != nil { message = "A previous deletion has an uncertain result. Review is paused; inspect Photos and restore the saved state with assistance. No deletion will be retried automatically." }
            }
            catch { persistenceBlocked = true; message = "Saved review state could not be read. No media has been deleted. Restore the state file before continuing." }
        }
        Task { await authorizeAndLoad() }
    }
    func authorizeAndLoad() async {
        if authorization == .notDetermined { authorization = await PHPhotoLibrary.requestAuthorization(for: .readWrite) }
        guard authorization == .authorized || authorization == .limited, !persistenceBlocked else { return }
        if !stateLoaded {
            let options = PHFetchOptions(); options.includeHiddenAssets = false
            let assets = PHAsset.fetchAssets(with: options)
            var descriptors: [MediaDescriptor] = []
            assets.enumerateObjects { item, _, _ in
                if item.mediaType == .image || item.mediaType == .video { descriptors.append(MediaDescriptor(id: item.localIdentifier, creationDate: item.creationDate)) }
            }
            state.queue = QueueBuilder.make(descriptors); stateLoaded = true; save()
        }
        loadCurrent()
    }
    func save() {
        guard !persistenceBlocked, stateLoaded else { return }
        do { try ReviewPersistence.save(state, to: stateURL) }
        catch { persistenceBlocked = true; message = "Could not save review progress. Review is paused to protect your selections." }
    }
    func decide(_ decision: Decision, expectedID: String) {
        guard !persistenceBlocked, state.commit(decision, expectedID: expectedID) else { return }
        save(); UIImpactFeedbackGenerator(style: .light).impactOccurred(); loadCurrent()
    }
    func undo() { guard !persistenceBlocked, state.undoLast() else { return }; save(); loadCurrent() }
    func loadCurrent() {
        manager.cancelImageRequest(request); generation = UUID(); let token = generation
        image = nil; asset = nil
        guard let id = state.current else { return }
        let found = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil)
        guard let item = found.firstObject else { message = "This item is unavailable. Access may have changed; it has not been classified as deleted."; return }
        asset = item
        let options = PHImageRequestOptions(); options.deliveryMode = .opportunistic; options.isNetworkAccessAllowed = false
        let scale = UIScreen.main.scale
        request = manager.requestImage(for: item, targetSize: CGSize(width: 430 * scale, height: 800 * scale), contentMode: .aspectFit, options: options) { [weak self] result, _ in
            Task { @MainActor in guard let self, self.generation == token else { return }; self.image = result }
        }
    }
    func toggleTheme() { state.darkTheme.toggle(); save() }
    func startSkipped() { if state.beginSkippedPass() { save(); loadCurrent() } }
    func removePending(_ id: String) { state.removeFromPending(id); save() }
}

struct ReviewView: View {
    @EnvironmentObject var model: ReviewModel
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @State private var offset = CGSize.zero
    @State private var zoom: CGFloat = 1
    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 10) {
                HStack {
                    Button("Undo") { model.undo() }.disabled(model.state.undo == nil)
                    Spacer(); Text("SwipeClean").font(.headline); Spacer()
                    Button { model.toggleTheme() } label: { Image(systemName: model.state.darkTheme ? "sun.max" : "moon") }.accessibilityLabel("Toggle appearance")
                }.padding(.horizontal)
                if model.authorization == .denied || model.authorization == .restricted {
                    Spacer(); Text("Photo access is unavailable. Enable access in Settings.").multilineTextAlignment(.center); Spacer()
                } else if let id = model.state.current {
                    if let date = model.asset?.creationDate {
                        Text(date.formatted(.dateTime.year())).font(.largeTitle.bold())
                        Text(date.formatted(.dateTime.month(.wide).day())).foregroundStyle(.secondary)
                    } else { Text("Unknown date").font(.title2) }
                    ZStack {
                        RoundedRectangle(cornerRadius: 16).fill(.secondary.opacity(0.08)).padding(.horizontal, 12).scaleEffect(0.97)
                        ZStack {
                            Color.clear
                            if let image = model.image { Image(uiImage: image).resizable().aspectRatio(contentMode: .fit).scaleEffect(zoom).clipped() }
                            else { ProgressView() }
                            if model.asset?.isFavorite == true { VStack { HStack { Spacer(); Image(systemName: "heart.fill").padding() }; Spacer() } }
                            Text(label).font(.largeTitle.bold()).foregroundStyle(labelColor).opacity(min(1, max(abs(offset.width), -offset.height) / 100))
                        }
                        .contentShape(Rectangle())
                        .offset(offset)
                        .rotationEffect(.degrees(abs(offset.width) > abs(offset.height) ? Double(offset.width / 25) : 0))
                        .gesture(DragGesture().onChanged { value in if zoom <= 1 { offset = value.translation } }.onEnded { value in
                            guard zoom <= 1 else { offset = .zero; return }
                            let decision = GestureDecision.classify(x: Double(value.translation.width), y: Double(value.translation.height), predictedX: Double(value.predictedEndTranslation.width), predictedY: Double(value.predictedEndTranslation.height), width: Double(geo.size.width), height: Double(geo.size.height), zoomed: zoom > 1)
                            if let decision { model.decide(decision, expectedID: id); zoom = 1 }
                            withAnimation(reduceMotion ? nil : .spring()) { offset = .zero }
                        })
                        .simultaneousGesture(MagnificationGesture().onChanged { zoom = max(1, $0) }.onEnded { if $0 < 1.05 { zoom = 1 } })
                        .accessibilityElement(children: .ignore).accessibilityLabel("Current media")
                        .accessibilityAction(named: Text("Keep")) { model.decide(.keep, expectedID: id) }
                        .accessibilityAction(named: Text("Select for deletion")) { model.decide(.delete, expectedID: id) }
                        .accessibilityAction(named: Text("Skip")) { model.decide(.skip, expectedID: id) }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Spacer(); Text("All caught up").font(.title.bold())
                    if !model.state.skipped.isEmpty { Button("Review skipped items") { model.startSkipped() } }
                    Spacer()
                }
                HStack { Text("Delete \(model.state.pending.count)"); Spacer(); Text("Skipped \(model.state.skipped.count)"); Spacer(); Text("Kept \(model.state.kept.count)") }.font(.caption).foregroundStyle(.secondary).padding(.horizontal)
                Text("\(model.state.phase == .firstPass ? "First pass" : "Skipped review") · \(model.state.cursor) / \(model.state.queue.count)").font(.caption)
                ProgressView(value: Double(model.state.cursor), total: Double(max(1, model.state.queue.count))).padding(.horizontal)
                Button("Finish") { model.showingGrid = true }.buttonStyle(.borderedProminent).padding(.bottom, 8)
            }.padding(.top, 6)
        }
        .sheet(isPresented: $model.showingGrid) { DeletionReviewView() }
        .alert("SwipeClean", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) { Button("OK") { model.message = nil } } message: { Text(model.message ?? "") }
    }
    var label: String { abs(offset.width) > abs(offset.height) ? (offset.width < 0 ? "DELETE" : "KEEP") : (offset.height < 0 ? "SKIP" : "") }
    var labelColor: Color { label == "DELETE" ? .red : label == "KEEP" ? .green : .secondary }
}

struct DeletionReviewView: View {
    @EnvironmentObject var model: ReviewModel
    @Environment(\.dismiss) var dismiss
    var body: some View {
        NavigationStack {
            VStack {
                Text("\(model.state.pending.count) selected")
                ScrollView { LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 10), spacing: 2) {
                    ForEach(model.state.pending.sorted(), id: \.self) { id in Button { model.removePending(id) } label: { Thumbnail(id: id).aspectRatio(1, contentMode: .fit) }.accessibilityLabel("Remove item from deletion selection") }
                }.padding(4) }
                Text("Deletion is disabled in this development build until the safety workflow and device tests are complete.").font(.caption).multilineTextAlignment(.center).padding()
            }.navigationTitle("Review selection").navigationBarTitleDisplayMode(.inline).toolbar { Button("Done") { dismiss() } }
        }
    }
}
struct Thumbnail: View {
    let id: String
    @State private var image: UIImage?
    var body: some View {
        Group { if let image { Image(uiImage: image).resizable().scaledToFill() } else { Color.secondary.opacity(0.2) } }
            .clipped().task(id: id) {
                guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { return }
                let options = PHImageRequestOptions(); options.isNetworkAccessAllowed = false
                PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 100, height: 100), contentMode: .aspectFill, options: options) { result, _ in
                    Task { @MainActor in image = result }
                }
            }
    }
}

/// The PhotoKit boundary is deliberately not wired to the UI until the native safety
/// tests and disposable-device checks in ENGINEERING_STATE.md have passed.
@MainActor final class PhotoDeletionClient {
    enum Failure: Error { case changedSelection, unavailable, persistence }
    struct Resolved {
        let preflight: DeletionPreflight
        let assets: [PHAsset]
    }
    func resolve(selection: Set<String>) throws -> Resolved {
        guard !selection.isEmpty else { throw Failure.unavailable }
        let options = PHFetchOptions(); options.includeHiddenAssets = false
        let result = PHAsset.fetchAssets(withLocalIdentifiers: Array(selection), options: options)
        var assets: [PHAsset] = []
        result.enumerateObjects { asset, _, _ in assets.append(asset) }
        let resolved = Set(assets.map(\.localIdentifier))
        let deletable = Set(assets.filter { !$0.isHidden && $0.canPerform(.delete) }.map(\.localIdentifier))
        let favorites = Set(assets.filter(\.isFavorite).map(\.localIdentifier))
        guard let preflight = DeletionPreflight(selection: selection, resolved: resolved, deletable: deletable, favorites: favorites) else { throw Failure.unavailable }
        return Resolved(preflight: preflight, assets: assets)
    }
    /// `persistJournal` must atomically save the frozen journal before this call reaches Photos.
    /// A process interruption leaves that journal as an uncertain transaction; never retry automatically.
    func submit(confirmed: DeletionPreflight, approvedFavorites: Set<String>, state: inout ReviewState,
                persistJournal: (ReviewState) throws -> Void,
                completion: @escaping (Bool, Error?) -> Void) throws {
        let fresh = try resolve(selection: confirmed.identifiers)
        guard fresh.preflight == confirmed, approvedFavorites == confirmed.favorites,
              state.beginDeletion(fresh.preflight, approvedFavorites: approvedFavorites) else { throw Failure.changedSelection }
        do { try persistJournal(state) }
        catch { throw Failure.persistence } // The write outcome may be uncertain; remain locked.
        let frozenAssets = fresh.assets
        PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.deleteAssets(frozenAssets as NSArray)
        } completionHandler: { success, error in
            completion(success, error)
        }
    }
}
