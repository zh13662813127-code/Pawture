import DesktopCatsCore
import ImageIO
import SwiftUI

/// Two views of the same cat (the controls and the desktop) share the same cached photo pose pack
/// and render continuously at 60 FPS inside a single GPU `Canvas` layer (zero white flashes).
struct RiggedCatPhotoView: View {
    let profile: CatProfile
    let action: CatAction
    let elapsed: TimeInterval
    var onVisibleFrame: ((CGImage) -> Void)? = nil
    var onClipReady: ((CatAction) -> Void)? = nil

    @State private var pack: PhotoPosePack?
    @State private var activeMotion: CatMotion?
    @State private var previousMotion: CatMotion?
    @State private var previousElapsed: TimeInterval = 0
    @State private var transitionStarted: Double = 0
    @State private var lastReportedAction: CatAction?

    var body: some View {
        Group {
            if let pack, pack.url == profile.photoURL {
                let currentMotion = activeMotion ?? action.motion
                let age = max(0, ProcessInfo.processInfo.systemUptime - transitionStarted)
                let fadeDuration: Double = (previousMotion?.joins(currentMotion) == true) ? 0.14 : 0.28
                let progress = min(1.0, age / fadeDuration)

                PhotoPoseStageView(
                    pack: pack,
                    motion: currentMotion,
                    elapsed: max(0, elapsed),
                    outgoingMotion: previousMotion,
                    outgoingElapsed: previousElapsed + age,
                    transitionProgress: progress
                )
                .onChange(of: currentMotion, initial: true) { _, next in
                    onVisibleFrame?(pack.primaryImage(for: next))
                }
            } else {
                CatPhotoView(profile: profile)
            }
        }
        .task(id: profile.photoURL) {
            guard let url = profile.photoURL else {
                pack = nil
                return
            }
            let loaded = await PhotoPosePackStore.shared.pack(for: url)
            guard !Task.isCancelled else { return }
            pack = loaded
            activeMotion = action.motion
            transitionStarted = ProcessInfo.processInfo.systemUptime
            if let loaded {
                onVisibleFrame?(loaded.primaryImage(for: action.motion))
            }
            if lastReportedAction != action {
                lastReportedAction = action
                onClipReady?(action)
            }
        }
        .onChange(of: action) { oldAction, newAction in
            let nextMotion = newAction.motion
            if activeMotion != nextMotion {
                previousMotion = activeMotion ?? oldAction.motion
                previousElapsed = max(0, elapsed)
                activeMotion = nextMotion
                transitionStarted = ProcessInfo.processInfo.systemUptime
            }
            if pack != nil {
                lastReportedAction = newAction
                onClipReady?(newAction)
            }
        }
    }
}

extension CatProfile {
    var photoURL: URL? {
        if let imagePath { return URL(fileURLWithPath: imagePath) }
        return bundleImageName.flatMap { Bundle.catPhotos.url(forResource: $0, withExtension: "png") }
    }
}

private actor PhotoPosePackStore {
    static let shared = PhotoPosePackStore()
    private var cache: [URL: PhotoPosePack] = [:]

    func pack(for url: URL) async -> PhotoPosePack? {
        if let cached = cache[url] { return cached }
        let loaded = await Task.detached(priority: .userInitiated) {
            PhotoPosePack.load(from: url)
        }.value
        if let loaded {
            if cache.count >= 12, let first = cache.keys.first {
                cache.removeValue(forKey: first)
            }
            cache[url] = loaded
        }
        return loaded
    }
}

extension CatAction {
    var motion: CatMotion {
        switch self {
        case .nap: .curlSleep
        case .sleepMurmur: .sleepMurmur
        case .wakeStretch: .wakeStretch
        case .loaf: .loaf
        case .loafNuzzle: .loafNuzzle
        case .bellyNuzzle: .bellyNuzzle
        case .petRub: .petRub
        case .greetSniff: .greetSniff
        case .greetRub: .greetRub
        case .watch, .groom: .idle
        case .stalk: .stalk
        case .wander, .approach: .walk
        case .chase, .zoom, .playTogether: .run
        case .pounce: .pounce
        case .startle: .startle
        case .bellyUp: .bellyUp
        case .puffYowl: .puffYowl
        case .callOut: .callOut
        }
    }
}

private extension CatMotion {
    func joins(_ next: CatMotion) -> Bool {
        if self == .greetSniff { return next == .greetRub }
        if self == .wakeStretch { return next == .loaf }
        if self == .loaf { return next == .loafNuzzle }
        if self == .loafNuzzle { return next == .loaf }
        if self == .bellyUp { return next == .bellyNuzzle }
        if self == .bellyNuzzle { return next == .bellyUp }
        if self == .puffYowl { return next == .startle || next == .puffYowl }
        return (self == .curlSleep || self == .sleepMurmur) &&
            (next == .curlSleep || next == .sleepMurmur || next == .wakeStretch)
    }
}

extension CatMotion {
    var seconds: Double {
        switch self {
        case .idle, .curlSleep, .loaf: 4.2
        case .sleepMurmur: 2.3
        case .wakeStretch: 3.4
        case .loafNuzzle, .bellyNuzzle: 2.0
        case .stalk: 0.85
        case .walk: 0.62
        case .run: 0.40
        case .startle: 0.8
        case .pounce: 1.0
        case .bellyUp: 2.8
        case .petRub: 2.5
        case .greetSniff: 0.95
        case .greetRub: 1.45
        case .puffYowl: 1.55
        case .callOut: 1.35
        }
    }
}
