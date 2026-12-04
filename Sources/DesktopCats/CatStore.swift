import AppKit
import Combine
import CoreImage
import ImageIO
import Vision
import DesktopCatsCore

struct PoseRequest {
    let id = UUID()
    let catID: UUID
    let action: CatAction
}

struct EncounterRequest {
    let id = UUID()
    let kind: EncounterKind
    let initiator: UUID
    let partner: UUID
}

struct ActivityEntry: Identifiable, Equatable {
    let id = UUID()
    let date: Date
    let message: String
}

@MainActor
final class CatStore: ObservableObject {
    @Published var cats: [CatProfile]
    @Published var mode: CompanionMode = .companion
    @Published var seasonSetting: SeasonSetting {
        didSet { UserDefaults.standard.set(seasonSetting.rawValue, forKey: "seasonSetting") }
    }
    @Published var overlayVisible = true
    @Published var clickThrough = UserDefaults.standard.bool(forKey: "desktopCatClickThrough") {
        didSet { UserDefaults.standard.set(clickThrough, forKey: "desktopCatClickThrough") }
    }
    @Published var soundEnabled: Bool {
        didSet {
            UserDefaults.standard.set(soundEnabled, forKey: "petSounds")
            if !soundEnabled { PetVoice.shared.stop() }
        }
    }
    @Published var soundVolume: Double {
        didSet { UserDefaults.standard.set(soundVolume, forKey: "petSoundVolume") }
    }
    @Published var catScale: Double {
        didSet { UserDefaults.standard.set(catScale, forKey: "desktopCatScale") }
    }
    @Published var nameTagMode: NameTagMode {
        didSet { UserDefaults.standard.set(nameTagMode.rawValue, forKey: "desktopCatNameTagMode") }
    }
    @Published var showStatusCues: Bool {
        didSet { UserDefaults.standard.set(showStatusCues, forKey: "desktopCatStatusCues") }
    }
    @Published var allowScreenBlock: Bool {
        didSet { UserDefaults.standard.set(allowScreenBlock, forKey: "mischiefScreenBlock") }
    }
    @Published var allowMouseSwat: Bool {
        didSet { UserDefaults.standard.set(allowMouseSwat, forKey: "mischiefMouseSwat") }
    }
    @Published var allowKeyboardWalk: Bool {
        didSet { UserDefaults.standard.set(allowKeyboardWalk, forKey: "mischiefKeyboardWalk") }
    }
    @Published var poseRequest: PoseRequest?
    @Published var encounterRequest: EncounterRequest?
    @Published var liveActions: [UUID: CatAction] = [:]
    @Published var petCounts: [UUID: Int] = [:]
    @Published var activityLog: [ActivityEntry] = []
    @Published var latestEvent = "咪咪和宝宝正在桌边歇着。" {
        didSet {
            guard latestEvent != oldValue, !latestEvent.isEmpty else { return }
            activityLog.insert(ActivityEntry(date: .now, message: latestEvent), at: 0)
            if activityLog.count > 12 { activityLog.removeLast(activityLog.count - 12) }
        }
    }

    var onOpenControlPanel: (() -> Void)?
    var livePositions: [UUID: CGPoint] = [:]

    private let profilesURL: URL

    init() {
        soundEnabled = UserDefaults.standard.object(forKey: "petSounds") as? Bool ?? true
        soundVolume = UserDefaults.standard.object(forKey: "petSoundVolume") as? Double ?? 0.75
        let savedScale = UserDefaults.standard.object(forKey: "desktopCatScale") as? Double ?? 1.0
        catScale = min(max(savedScale, 0.65), 1.5)
        nameTagMode = UserDefaults.standard.string(forKey: "desktopCatNameTagMode")
            .flatMap(NameTagMode.init(rawValue:)) ?? .hover
        showStatusCues = UserDefaults.standard.object(forKey: "desktopCatStatusCues") as? Bool ?? true
        allowScreenBlock = UserDefaults.standard.object(forKey: "mischiefScreenBlock") as? Bool ?? true
        allowMouseSwat = UserDefaults.standard.bool(forKey: "mischiefMouseSwat")
        allowKeyboardWalk = UserDefaults.standard.bool(forKey: "mischiefKeyboardWalk")
        seasonSetting = UserDefaults.standard.string(forKey: "seasonSetting")
            .flatMap(SeasonSetting.init(rawValue:)) ?? .northern
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DesktopCats", isDirectory: true)
        profilesURL = support.appendingPathComponent("cats.json")

        if let data = try? Data(contentsOf: profilesURL),
           let profiles = try? JSONDecoder().decode([CatProfile].self, from: data),
           !profiles.isEmpty {
            cats = profiles
        } else {
            cats = CatProfile.sampleCats
        }

        for cat in cats {
            petCounts[cat.id] = UserDefaults.standard.integer(forKey: "catPetCount.\(cat.id.uuidString)")
        }
        activityLog = [ActivityEntry(date: .now, message: latestEvent)]

        Task { await prepareMissingRigBlueprints() }
    }

    func update(_ profile: CatProfile) {
        guard let index = cats.firstIndex(where: { $0.id == profile.id }) else { return }
        cats[index] = profile
        persist()
    }

    func addCat() -> UUID {
        let profile = CatProfile(name: "新猫咪")
        cats.append(profile)
        persist()
        return profile.id
    }

    func removeCat(_ id: UUID) {
        guard cats.count > 1, let index = cats.firstIndex(where: { $0.id == id }) else { return }
        let removed = cats.remove(at: index)
        liveActions[id] = nil
        petCounts[id] = nil
        UserDefaults.standard.removeObject(forKey: "catPetCount.\(id.uuidString)")
        persist()
        latestEvent = "已把\(removed.name)从桌面请回相册。"
    }

    func recordLiveAction(_ action: CatAction, for id: UUID) {
        if liveActions[id] != action {
            liveActions[id] = action
        }
    }

    func recordPet(for id: UUID) {
        let next = (petCounts[id] ?? 0) + 1
        petCounts[id] = next
        UserDefaults.standard.set(next, forKey: "catPetCount.\(id.uuidString)")
    }

    private func prepareMissingRigBlueprints() async {
        let missing = cats.filter { $0.rigBlueprint == nil }
        for profile in missing {
            guard let url = imageURL(for: profile),
                  let blueprint = try? await CatPoseAnalyzer.analyze(url),
                  let index = cats.firstIndex(where: { $0.id == profile.id }),
                  imageURL(for: cats[index]) == url, cats[index].rigBlueprint == nil else { continue }
            var updated = cats[index]
            updated.rigBlueprint = blueprint
            update(updated)
        }
    }

    func preview(_ action: CatAction, for cat: CatProfile) {
        overlayVisible = true
        poseRequest = PoseRequest(catID: cat.id, action: action)
    }

    func preview(_ kind: EncounterKind, between first: CatProfile, and second: CatProfile) {
        guard first.id != second.id, kind != .chase || mode == .mischief else { return }
        overlayVisible = true
        encounterRequest = EncounterRequest(kind: kind, initiator: first.id, partner: second.id)
    }

    func restingSpot(for id: UUID, display: UInt32, size: CGSize) -> CGPoint? {
        let key = "catBed.\(display).\(id.uuidString)"
        guard let xy = UserDefaults.standard.array(forKey: key) as? [Double], xy.count == 2,
              xy.allSatisfy({ (0...1).contains($0) }) else { return nil }
        return CGPoint(x: xy[0] * size.width, y: xy[1] * size.height)
    }

    func rememberSpot(_ point: CGPoint, for id: UUID, display: UInt32, size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        UserDefaults.standard.set([point.x / size.width, point.y / size.height],
                                  forKey: "catBed.\(display).\(id.uuidString)")
    }

    func voice(for action: CatAction, from previous: CatAction, catID: UUID? = nil) {
        guard soundEnabled else { return }
        let pitch: Double
        if let catID {
            let byte = catID.uuid.0
            pitch = 0.92 + (Double(byte) / 255.0) * 0.18
        } else {
            pitch = 1.0
        }
        let vol = Float(soundVolume)
        switch action {
        case .sleepMurmur: PetVoice.shared.play(previous == .nap ? .murmur : .purr, volume: vol, pitchFactor: pitch)
        case .petRub, .bellyUp, .loafNuzzle, .bellyNuzzle: PetVoice.shared.play(.purr, volume: vol, pitchFactor: pitch)
        case .greetSniff, .greetRub, .approach: PetVoice.shared.play(.trill, volume: vol * 0.85, pitchFactor: pitch)
        case .puffYowl: PetVoice.shared.play(.yowl, volume: vol * 0.95, pitchFactor: pitch, allowOverlap: true)
        case .startle: PetVoice.shared.play(.hiss, volume: vol * 0.88, pitchFactor: pitch, allowOverlap: true)
        case .callOut:
            let cue: PetVoice.Cue = Double.random(in: 0..<1) < 0.65 ? .yowl : .meow
            PetVoice.shared.play(cue, volume: vol * 0.85, pitchFactor: pitch, allowOverlap: true)
        case .wakeStretch:
            if Double.random(in: 0..<1) < 0.35 {
                PetVoice.shared.play(.meow, volume: vol * 0.72, pitchFactor: pitch)
            }
        default: break
        }
    }

    private func imageURL(for profile: CatProfile) -> URL? {
        if let imagePath = profile.imagePath {
            return URL(fileURLWithPath: imagePath)
        }
        guard let name = profile.bundleImageName else { return nil }
        return Bundle.catPhotos.url(forResource: name, withExtension: "png")
    }

    private func persist() {
        do {
            try FileManager.default.createDirectory(
                at: profilesURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let data = try JSONEncoder().encode(cats)
            try data.write(to: profilesURL, options: .atomic)
        } catch {
            latestEvent = "本机保存失败：\(error.localizedDescription)"
        }
    }
}

enum CatPhotoError: LocalizedError {
    case unreadableImage
    case noForeground
    case cannotRender
    case cannotEncode

    var errorDescription: String? {
        switch self {
        case .unreadableImage: "无法读取这张图片。"
        case .noForeground: "没有识别到清晰的主体，请换一张照片试试。"
        case .cannotRender: "无法生成透明剪影。"
        case .cannotEncode: "无法保存剪影。"
        }
    }
}

enum CatPhotoProcessor {
    static func makeLocalCutout(from sourceURL: URL) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            try process(sourceURL: sourceURL)
        }.value
    }

    private static func process(sourceURL: URL) throws -> URL {
        let gainedAccess = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if gainedAccess { sourceURL.stopAccessingSecurityScopedResource() }
        }

        guard let imageSource = CGImageSourceCreateWithURL(sourceURL as CFURL, nil),
              let sourceImage = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1800
              ] as CFDictionary) else {
            throw CatPhotoError.unreadableImage
        }

        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: sourceImage, orientation: .up)
        try handler.perform([request])
        guard let observation = request.results?.first else { throw CatPhotoError.noForeground }

        let mask = try observation.generateScaledMaskForImage(
            forInstances: observation.allInstances,
            from: handler
        )
        let original = CIImage(cgImage: sourceImage)
        let clear = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0))
            .cropped(to: original.extent)
        let result = original.applyingFilter(
            "CIBlendWithMask",
            parameters: [
                kCIInputBackgroundImageKey: clear,
                kCIInputMaskImageKey: CIImage(cvPixelBuffer: mask)
            ]
        )
        let context = CIContext()
        guard let rendered = context.createCGImage(result, from: original.extent) else {
            throw CatPhotoError.cannotRender
        }
        let bitmap = NSBitmapImageRep(cgImage: rendered)
        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            throw CatPhotoError.cannotEncode
        }

        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DesktopCats/Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let destination = support.appendingPathComponent("\(UUID().uuidString).png")
        try data.write(to: destination, options: .atomic)
        return destination
    }
}
