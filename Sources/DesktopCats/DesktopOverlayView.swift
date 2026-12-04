import AppKit
import DesktopCatsCore
import SwiftUI

private struct OverlayPose {
    var origin: CGPoint
    var destination: CGPoint
    var action: CatAction
    var facing: CGFloat
    var started: Date
    var travel: TimeInterval
    var ready: Date
    var nextAction: CatAction?
    var isPreview = false
    var visit: VisitInterest?
    var napEnd: Date?
    var bellyEnd: Date?
    var waitingForClip = false
    var fromEncounter = false

    func position(at now: Date) -> CGPoint {
        guard travel > 0 else { return destination }
        let t = min(1, max(0, now.timeIntervalSince(started) / travel))
        let k = t * t * (3 - 2 * t)
        return CGPoint(x: origin.x + (destination.x - origin.x) * k,
                       y: origin.y + (destination.y - origin.y) * k)
    }
}

private final class PointerSession {
    var tracker = PettingTracker()
    var touching: UUID?
    var stillness = CursorStillness()
    var toy = ToyInvitation()
    var playing: UUID?
    var quietUntil = 0.0
    var visits = VisitBudget(at: Date.now.timeIntervalSinceReferenceDate)
    var beds: [UUID: CGPoint] = [:]
    var surfaces: [UUID: CatTouchSurface] = [:]
    var taps: [UUID: CatTapResponder] = [:]
    var held: (cat: UUID, offset: CGPoint)?
    var placedUntil: [UUID: Date] = [:]
    var encounters = CatEncounters()
    var contactOffsets: [UUID: CGPoint] = [:]
    var customBubbles: [UUID: (text: String, expires: Date)] = [:]
    var nextMischiefAt: Date = Date.now.addingTimeInterval(14)

    func reset() {
        tracker = PettingTracker()
        touching = nil
        stillness = CursorStillness()
        toy = ToyInvitation()
        playing = nil
        held = nil
    }
}

struct DesktopOverlayView: View {
    @ObservedObject var store: CatStore
    let screenFrame: CGRect
    let displayID: UInt32
    let input: DesktopCatInput
    @State private var poses: [UUID: OverlayPose] = [:]
    @State private var pointer = PointerSession()
    @State private var hoveredCatID: UUID?
    private var side: CGFloat { 180 * CGFloat(store.catScale) }

    private var cursorPoint: CGPoint? {
        let p = NSEvent.mouseLocation
        guard screenFrame.contains(p) else { return nil }
        return CGPoint(x: p.x - screenFrame.minX, y: screenFrame.maxY - p.y)
    }

    private func showsNameTag(for catID: UUID) -> Bool {
        switch store.nameTagMode {
        case .always: true
        case .hidden: false
        case .hover: hoveredCatID == catID || pointer.held?.cat == catID
        }
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !store.overlayVisible)) { frame in
            ZStack {
                Color.clear
                let orderedCats = store.cats.sorted { a, b in
                    let ay = poses[a.id]?.position(at: frame.date).y ?? 0
                    let by = poses[b.id]?.position(at: frame.date).y ?? 0
                    return ay < by
                }
                ForEach(orderedCats) { cat in
                    if let pose = poses[cat.id] {
                        let elapsed = max(0, frame.date.timeIntervalSince(pose.started))
                        let showTag = showsNameTag(for: cat.id)
                        let customText: String? = pointer.customBubbles[cat.id].flatMap { $0.expires > frame.date ? $0.text : nil }
                        RiggedCatPhotoView(profile: cat, action: pose.action,
                                           elapsed: elapsed,
                                           onVisibleFrame: {
                                               pointer.surfaces[cat.id]?.present($0, for: cat.photoURL)
                                           },
                                           onClipReady: { acknowledgeClip($0, cat: cat) })
                            .frame(width: side, height: side)
                            .scaleEffect(x: pose.facing, y: 1)
                            .overlay(alignment: .top) {
                                if store.showStatusCues {
                                    CatStatusCueView(action: pose.action, elapsed: elapsed, date: frame.date, customText: customText)
                                        .offset(y: -side * 0.04)
                                }
                            }
                            .overlay(alignment: .bottom) {
                                Text(cat.name)
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(Palette.ink)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2.5)
                                    .background(.ultraThinMaterial, in: Capsule())
                                    .overlay(Capsule().stroke(.white.opacity(0.65), lineWidth: 0.7))
                                    .shadow(color: .black.opacity(0.08), radius: 3, y: 1)
                                    .offset(y: 9)
                                    .opacity(showTag ? 1 : 0)
                                    .animation(.easeInOut(duration: 0.2), value: showTag)
                            }
                            .accessibilityElement(children: .ignore)
                            .accessibilityAddTraits(.isImage)
                            .accessibilityLabel(cat.name)
                            .accessibilityValue(pose.action.title)
                            .accessibilityIdentifier("desktop-cat-\(cat.id)")
                            .position(pose.position(at: frame.date))
                    }
                }
            }
        }
        .frame(width: screenFrame.width, height: screenFrame.height)
        .allowsHitTesting(false)
        .onAppear {
            input.input = DesktopCatCommands(
                pick: pick,
                down: grab,
                move: carry,
                up: release,
                aside: sendAside,
                context: contextInfo,
                pet: petFromMenu,
                toggleNap: toggleNapFromMenu,
                toggleMode: { store.mode = store.mode == .companion ? .mischief : .companion },
                openPanel: { store.onOpenControlPanel?() },
                hideOverlay: { store.overlayVisible = false }
            )
        }
        .onDisappear { input.input = nil }
        .task(id: store.overlayVisible) {
            cancelEncounter(at: .now)
            pointer.reset()
            hoveredCatID = nil
            guard store.overlayVisible else { return }
            seed()
            while !Task.isCancelled {
                tick(.now)
                do { try await Task.sleep(for: .milliseconds(60)) } catch { break }
            }
        }
        .onChange(of: store.cats) { _, _ in seed() }
        .onChange(of: store.catScale) { _, _ in refreshContactOffsets() }
        .onChange(of: store.poseRequest?.id) { _, _ in preview() }
        .onChange(of: store.encounterRequest?.id) { _, _ in previewEncounter() }
        .onChange(of: store.mode) { _, mode in
            if mode == .companion && pointer.encounters.activeKind == .chase { cancelEncounter(at: .now) }
            pointer.playing = nil
            pointer.toy = ToyInvitation()
            for cat in store.cats where !(poses[cat.id]?.action.allowed(in: mode) ?? true) {
                begin(.watch, for: cat, at: .now)
            }
        }
    }

    private func refreshContactOffsets() {
        // Use visual-mass-aware nose/cheek offset scaled cleanly with `side` so two cats
        // greeting or nuzzling face-to-face touch noses without overlapping each other's heads.
        pointer.contactOffsets = Dictionary(uniqueKeysWithValues: store.cats.map { cat in
            (cat.id, CGPoint(x: side * 0.43, y: 0))
        })
    }

    private func seed() {
        let ids = Set(store.cats.map(\.id))
        poses = poses.filter { ids.contains($0.key) }
        pointer.surfaces = pointer.surfaces.filter { ids.contains($0.key) }
        for cat in store.cats where pointer.surfaces[cat.id] == nil {
            pointer.surfaces[cat.id] = CatTouchSurface()
        }
        refreshContactOffsets()
        for (i, cat) in store.cats.enumerated() where poses[cat.id] == nil {
            // Alternate two spots along each bottom edge before using the upper corners.
            let inset = side * (0.60 + 0.8 * CGFloat((i / 2) % 2))
            let initial = CGPoint(x: i.isMultiple(of: 2) ? inset : screenFrame.width - inset,
                                  y: (i / 4).isMultiple(of: 2) ? screenFrame.height - side * 0.65 : side * 0.65)
            let point = clamp(store.livePositions[cat.id] ?? store.restingSpot(for: cat.id, display: displayID, size: screenFrame.size) ?? initial)
            pointer.beds[cat.id] = store.restingSpot(for: cat.id, display: displayID, size: screenFrame.size) ?? point
            store.livePositions[cat.id] = point
            let now = Date.now
            let initialAction: CatAction = i.isMultiple(of: 2) ? .watch : .loaf
            poses[cat.id] = OverlayPose(origin: point, destination: point, action: initialAction, facing: i.isMultiple(of: 2) ? 1 : -1,
                                       started: now, travel: 0, ready: now.addingTimeInterval(4.5 + Double(i) * 3.5))
            store.recordLiveAction(initialAction, for: cat.id)
        }
    }

    private func tick(_ now: Date) {
        let t = now.timeIntervalSinceReferenceDate
        defer { input.refresh() }
        let blocked = NSEvent.pressedMouseButtons != 0 || PreviewPettingInput.InputView.ownsPointer(NSEvent.mouseLocation)
        let cursor = blocked ? nil : cursorPoint
        pointer.stillness.observe(cursor, at: t)
        let hit = cursor.flatMap { p in store.cats.reversed().first { hitTest(cat: $0, at: p, time: now) } }
        if hoveredCatID != hit?.id { hoveredCatID = hit?.id }
        if let hit, pointer.touching != hit.id {
            pointer.tracker = PettingTracker()
            pointer.touching = hit.id
        }
        if let cat = store.cats.first(where: { $0.id == pointer.touching }), let pose = poses[cat.id],
           let action = pointer.tracker.sample(hit == nil ? nil : cursor, at: t,
                       action: [.greetRub, .greetSniff].contains(pose.action) ? .watch : pose.action,
                       personality: cat.personality, buttonDown: blocked, roll: Double.random(in: 0..<1)) {
            cancelEncounter(involving: cat.id, at: now)
            pointer.playing = nil
            pointer.toy = ToyInvitation()
            store.recordPet(for: cat.id)
            store.voice(for: action, from: pose.action, catID: cat.id)
            begin(action, for: cat, at: now, lookingAt: cursor)
        }
        if hit == nil && !pointer.tracker.retainsContact { pointer.touching = nil }

        trackInvitation(cursor: hit == nil ? cursor : nil, at: now)
        tickEncounters(at: now, blocked: NSEvent.pressedMouseButtons != 0)
        tickMischief(cursor: cursor, at: now)
        for cat in store.cats {
            guard pointer.held?.cat != cat.id, !pointer.encounters.involves(cat.id), let pose = poses[cat.id] else { continue }
            if let visit = pose.visit {
                switch visit.response(cursor: cursor, touching: hit?.id == cat.id, at: t) {
                case .leave:
                    let bed = pointer.beds[cat.id]
                    begin(.wander, for: cat, at: now, target: bed, next: .loaf)
                case .acceptContact:
                    begin(.petRub, for: cat, at: now, hold: 4.2, next: nil)
                case .stay where t >= visit.arrival && pose.action == .approach:
                    begin(.petRub, for: cat, at: now, hold: 4.2, visit: visit)
                case .stay: break
                }
                continue
            }
            let justPlaced = (pointer.placedUntil[cat.id] ?? .distantPast) > now
            if !justPlaced, !pose.isPreview, pose.nextAction == nil, !pointer.toy.hasAttention, let cursor,
               pointer.visits.invitesFromRest(cat, action: pose.action, time: t, stableFor: pointer.stillness.seconds,
                    distance: cursor.distance(to: pose.position(at: now)), roll: Double.random(in: 0..<1)),
               startVisit(for: cat, cursor: cursor, at: now) { continue }
            guard pose.ready <= now, !(pointer.playing == cat.id && pointer.toy.hasAttention) else { continue }
            if let next = pose.nextAction, next.allowed(in: store.mode) {
                begin(next, for: cat, at: now, target: next == .zoom ? randomPoint() : nil)
                continue
            }
            if let next = BehaviorEngine.afterTouch(pose.action, napExpired: pose.napEnd.map { $0 <= now } ?? false,
                                                    bellyExpired: pose.bellyEnd.map { $0 <= now } ?? false) {
                let remaining = next == .nap ? pose.napEnd?.timeIntervalSince(now)
                    : (next == .bellyUp ? pose.bellyEnd?.timeIntervalSince(now) : nil)
                begin(next, for: cat, at: now, hold: remaining)
                continue
            }
            if justPlaced { continue }
            let origin = pose.position(at: now)
            let available = cursor.map { pointer.visits.available(at: t, stableFor: pointer.stillness.seconds,
                                                      distance: origin.distance(to: $0)) } ?? false
            // Add lively spontaneous variety: lazy stretches, occasional sunny belly-rolls,
            // and free roaming so cats don't feel stuck in a rigid loop.
            let surprise = Double.random(in: 0..<1)
            if pose.action == .loaf && surprise < 0.16 {
                begin(.wakeStretch, for: cat, at: now)
                continue
            }
            if (pose.action == .loaf || pose.action == .watch) && surprise > 0.88 && cat.personality.clingy > 0.35 {
                begin(.bellyUp, for: cat, at: now)
                continue
            }
            let action = BehaviorEngine.ambient(personality: cat.personality, mode: store.mode,
                winter: winter(at: now),
                visitAvailable: available && !pointer.toy.hasAttention,
                roll: Double.random(in: 0..<1))
            if (action == .nap || action == .loaf), let home = pointer.beds[cat.id],
               home.distance(to: origin) > 24, Double.random(in: 0..<1) < 0.35 {
                begin(.wander, for: cat, at: now, target: home, next: action)
            } else if action == .approach, let cursor {
                if !startVisit(for: cat, cursor: cursor, at: now) { begin(.watch, for: cat, at: now) }
            } else if action == .zoom {
                begin(.startle, for: cat, at: now, hold: 0.48, next: .zoom)
            } else {
                let target = destination(for: action, from: origin, cursor: cursor)
                begin(action, for: cat, at: now, target: target)
            }
        }
    }

    private var encounterBounds: CGRect {
        let min = clamp(.zero), max = clamp(CGPoint(x: screenFrame.width, y: screenFrame.height))
        return CGRect(x: min.x, y: min.y, width: max.x - min.x, height: max.y - min.y)
    }

    private func encounterCats(at now: Date, blocked: Bool = false) -> [EncounterCat] {
        store.cats.compactMap { cat in
            guard cat.rigBlueprint != nil, let pose = poses[cat.id] else { return nil }
            let active = pointer.encounters.involves(cat.id)
            // A sleeper with only a moment left should wake on its original clock.
            let waking = pose.action == .nap && pose.ready.timeIntervalSince(now) < 12
            let available = pointer.held?.cat != cat.id && pose.visit == nil &&
                (active || (!blocked && pointer.touching != cat.id && !pose.isPreview &&
                    pose.nextAction == nil && pose.travel <= now.timeIntervalSince(pose.started) &&
                    (pointer.placedUntil[cat.id] ?? .distantPast) <= now)) &&
                !(pointer.playing == cat.id && pointer.toy.hasAttention) && !waking
            return EncounterCat(profile: cat, position: pose.position(at: now), action: pose.action,
                                available: available, contactOffset: pointer.contactOffsets[cat.id],
                                waitingForClip: pose.waitingForClip)
        }
    }

    private func tickEncounters(at now: Date, blocked: Bool) {
        guard store.cats.count >= 2 || pointer.encounters.activeKind != nil else { return }
        let before = pointer.encounters.activeIDs
        let cats = encounterCats(at: now, blocked: blocked)
        let cues = pointer.encounters.tick(at: now.timeIntervalSinceReferenceDate, cats: cats,
                                           bounds: encounterBounds, mode: store.mode, roll: .random(in: 0..<1))
        applyEncounter(cues, at: now)
        if !before.isEmpty && pointer.encounters.activeKind == nil {
            if cues.isEmpty { releaseEncounter(before, at: now) }
            let names = store.cats.filter { before.contains($0.id) }.map(\.name).joined(separator: "和")
            if !names.isEmpty {
                store.latestEvent = before.allSatisfy { poses[$0]?.action == .nap }
                    ? names + "挨着睡着了。" : names + "又各自歇下了。"
            }
        }
    }

    private func previewEncounter() {
        guard let request = store.encounterRequest, store.overlayVisible, pointer.held == nil,
              request.kind != .chase || store.mode == .mischief else { return }
        let now = Date.now
        cancelEncounter(at: now)
        pointer.reset()
        seed()
        let cats = encounterCats(at: now)
        let cues = pointer.encounters.preview(request.kind, initiator: request.initiator, partner: request.partner,
                                at: now.timeIntervalSinceReferenceDate, cats: cats, bounds: encounterBounds, mode: store.mode)
        if cues.isEmpty {
            let pair = cats.filter { $0.profile.id == request.initiator || $0.profile.id == request.partner }
            if pointer.encounters.activeKind == .sharedNap { store.latestEvent = "两只猫已经挨着睡了。" }
            else if request.kind == .sharedNap && pair.count == 2 && pair.allSatisfy({ $0.action == .nap }) {
                store.latestEvent = "两只猫都已经睡着了。"
            } else { store.latestEvent = "这里没有足够的空间让两只猫互动。" }
        }
        applyEncounter(cues, at: now)
    }

    private func applyEncounter(_ cues: [EncounterCue], at now: Date) {
        guard !cues.isEmpty else { return }
        let kind = pointer.encounters.activeKind
        let minNapGap = side * 0.80
        for cue in cues {
            guard let cat = store.cats.first(where: { $0.id == cue.catID }) else { continue }
            var adjustedTarget = cue.target
            // Prevent two napping/cuddling cats from ever overlapping each other's faces!
            if kind == .sharedNap, let target = adjustedTarget {
                for (otherID, otherPose) in poses where otherID != cat.id {
                    let peerPos = otherPose.position(at: now)
                    let dx = target.x - peerPos.x
                    let dy = target.y - peerPos.y
                    let dist = hypot(dx, dy)
                    if dist < minNapGap {
                        let sign: CGFloat = dx >= 0 ? 1 : -1
                        let safeX = peerPos.x + sign * minNapGap
                        let altX = peerPos.x - sign * minNapGap
                        let chosenX = (safeX >= side * 0.5 && safeX <= screenFrame.width - side * 0.5) ? safeX : altX
                        adjustedTarget = clamp(CGPoint(x: chosenX, y: peerPos.y + 4))
                    }
                }
            }
            // Duration zero deliberately starts a normal, full-length rest.
            begin(cue.action, for: cat, at: now, target: adjustedTarget,
                  hold: cue.duration > 0 ? cue.duration : nil, lookingAt: cue.lookAt,
                  encounter: true, movementTime: cue.duration > 0 ? cue.duration : nil)
        }
        let actors = store.cats.filter { pointer.encounters.involves($0.id) }
        if actors.count == 2, let kind {
            let line = actors.map(\.name).joined(separator: "和") + " · " + kind.title
            if store.latestEvent != line { store.latestEvent = line }
        }
    }

    private func cancelEncounter(involving id: UUID? = nil, at now: Date) {
        if let id, !pointer.encounters.involves(id) { return }
        let participants = pointer.encounters.activeIDs
        guard !participants.isEmpty else { return }
        pointer.encounters.cancel(at: now.timeIntervalSinceReferenceDate)
        releaseEncounter(participants, at: now)
    }

    private func releaseEncounter(_ ids: Set<UUID>, at now: Date) {
        for cat in store.cats where ids.contains(cat.id) {
            guard let pose = poses[cat.id], pose.fromEncounter else { continue }
            // A sleeping partner did not volunteer to wake up when the visitor left.
            if pose.action != .nap { begin(.watch, for: cat, at: now) }
        }
    }

    private func pick(_ p: CGPoint) -> UUID? {
        let now = Date.now
        for cat in store.cats.reversed() {
            guard let pose = poses[cat.id] else { continue }
            let center = pose.position(at: now)
            let bounds = CGRect(x: center.x-side/2, y: center.y-side/2, width: side, height: side)
            guard bounds.insetBy(dx: -1, dy: -12).contains(p) else { continue }
            if pointer.surfaces[cat.id]?.contains(p, in: bounds, facing: pose.facing, url: cat.photoURL) == true { return cat.id }
            // The visible name is also a handle, including before a photo has a rig.
            let labelWidth = (cat.name as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 10, weight: .semibold)]).width + 14
            if abs(p.x - center.x) <= labelWidth / 2, (side/2-10...side/2+10).contains(p.y-center.y) { return cat.id }
        }
        return nil
    }

    private func grab(_ id: UUID, at p: CGPoint) {
        cancelEncounter(involving: id, at: .now)
        guard var pose = poses[id] else { return }
        let c = pose.position(at: .now)
        pointer.reset()
        pointer.held = (id, CGPoint(x: c.x - p.x, y: c.y - p.y))
        pose.origin = c
        pose.destination = c
        pose.travel = 0
        pose.visit = nil
        poses[id] = pose
    }

    private func carry(_ id: UUID, to p: CGPoint) {
        guard let held = pointer.held, held.cat == id, var pose = poses[id] else { return }
        let c = clamp(CGPoint(x: p.x + held.offset.x, y: p.y + held.offset.y))
        pose.origin = c
        pose.destination = c
        poses[id] = pose
        store.livePositions[id] = c
    }

    private func release(_ id: UUID, moved: Bool) {
        guard pointer.held?.cat == id else { return }
        pointer.held = nil
        guard let cat = store.cats.first(where: { $0.id == id }), let pose = poses[id] else { return }
        let now = Date.now
        if moved {
            remember(pose.destination, for: id, at: now)
            let sleeping = pose.action == .nap || pose.action == .sleepMurmur
            if pose.action == .nap {
                var rest = pose
                rest.ready = max(rest.ready, now.addingTimeInterval(120))
                rest.nextAction = nil
                poses[id] = rest
            } else {
                begin(sleeping ? .nap : .loaf, for: cat, at: now, hold: 120)
            }
        } else if cat.rigBlueprint != nil, let response = pointer.taps[id, default: CatTapResponder()]
                    .tap(at: ProcessInfo.processInfo.systemUptime, action: pose.action, personality: cat.personality,
                         roll: .random(in: 0..<1)) {
            store.recordPet(for: cat.id)
            store.voice(for: response, from: pose.action, catID: cat.id)
            begin(response, for: cat, at: now)
        }
    }

    private func contextInfo(_ id: UUID) -> DesktopCatContext? {
        guard let cat = store.cats.first(where: { $0.id == id }), let pose = poses[id] else { return nil }
        return DesktopCatContext(
            name: cat.name,
            statusTitle: pose.action.title,
            isSleeping: pose.action == .nap || pose.action == .sleepMurmur,
            isMischief: store.mode == .mischief
        )
    }

    private func petFromMenu(_ id: UUID) {
        guard let cat = store.cats.first(where: { $0.id == id }), let pose = poses[id] else { return }
        let now = Date.now
        cancelEncounter(involving: id, at: now)
        let response: CatAction
        switch pose.action {
        case .nap, .sleepMurmur: response = .sleepMurmur
        case .loaf, .loafNuzzle: response = .loafNuzzle
        case .bellyUp, .bellyNuzzle: response = .bellyNuzzle
        default: response = .petRub
        }
        store.recordPet(for: id)
        store.voice(for: response, from: pose.action, catID: id)
        begin(response, for: cat, at: now)
    }

    private func toggleNapFromMenu(_ id: UUID) {
        guard let cat = store.cats.first(where: { $0.id == id }), let pose = poses[id] else { return }
        let now = Date.now
        cancelEncounter(involving: id, at: now)
        let sleeping = pose.action == .nap || pose.action == .sleepMurmur
        let next: CatAction = sleeping ? .wakeStretch : .nap
        store.voice(for: next, from: pose.action, catID: id)
        begin(next, for: cat, at: now)
    }

    private func remember(_ point: CGPoint, for id: UUID, at now: Date) {
        pointer.beds[id] = point
        pointer.placedUntil[id] = now.addingTimeInterval(120)
        store.rememberSpot(point, for: id, display: displayID, size: screenFrame.size)
    }

    private func sendAside(_ id: UUID) {
        cancelEncounter(involving: id, at: .now)
        guard let cat = store.cats.first(where: { $0.id == id }), let pose = poses[id] else { return }
        let now = Date.now, c = pose.position(at: now)
        let edge: CGFloat = c.x < screenFrame.width/2 ? screenFrame.width : 0
        let occupied = poses.compactMap { $0.key == id ? nil : $0.value.position(at: now) }
        let options = [c.y] + stride(from: side/2, through: screenFrame.height, by: side/2).map { $0 }
        let spots = options.map { clamp(CGPoint(x: edge, y: $0)) }
        let clear = spots.filter { p in occupied.allSatisfy { $0.distance(to: p) >= side * 0.85 } }
        let goal = clear.min { abs($0.y - c.y) < abs($1.y - c.y) } ?? spots[0]
        remember(goal, for: id, at: now)
        pointer.reset()
        begin(.wander, for: cat, at: now, target: goal, next: .loaf)
    }

    private func startVisit(for cat: CatProfile, cursor: CGPoint, at now: Date) -> Bool {
        guard let origin = poses[cat.id]?.position(at: now),
              let goal = cheekPosition(for: cat, origin: origin, cursor: cursor) else { return false }
        let t = now.timeIntervalSinceReferenceDate
        pointer.visits.recordVisit(at: t, roll: .random(in: 0..<1))
        let visit = VisitInterest(cursor: cursor, arrival: t + travelDuration(origin.distance(to: goal), for: .approach))
        begin(.approach, for: cat, at: now, target: goal, visit: visit, lookingAt: cursor)
        return true
    }

    private func trackInvitation(cursor: CGPoint?, at now: Date) {
        let t = now.timeIntervalSinceReferenceDate
        guard t >= pointer.quietUntil else { return }
        func eligible(_ cat: CatProfile) -> Bool {
            guard !pointer.encounters.involves(cat.id), let pose = poses[cat.id], !pose.isPreview,
                  pose.nextAction == nil, pose.visit == nil else { return false }
            return pose.action.isAvailableForPlay || (pose.action == .stalk && pointer.playing == cat.id)
        }
        // One toy gesture belongs to a single cat; an attentive cat can lose
        // the toy, but another cat cannot inherit half of its gesture.
        let current = store.cats.first { $0.id == pointer.playing && eligible($0) }
        let nearest = cursor.flatMap { p in
            store.cats.filter(eligible).min {
                (poses[$0.id]?.position(at: now).distance(to: p) ?? .infinity) <
                (poses[$1.id]?.position(at: now).distance(to: p) ?? .infinity)
            }
        }
        let cat = pointer.toy.hasAttention ? current : nearest
        guard let cat, let pose = poses[cat.id] else {
            pointer.playing = nil
            pointer.toy = ToyInvitation()
            return
        }
        if pointer.playing != cat.id { pointer.toy = ToyInvitation() }
        pointer.playing = cat.id
        let distance = cursor.map { pose.position(at: now).distance(to: $0) } ?? .infinity
        guard let response = pointer.toy.sample(cursor, distance: distance, awake: eligible(cat), mode: store.mode,
                    at: t, personality: cat.personality, roll: Double.random(in: 0..<1)) else { return }
        switch response {
        case .watch, .stalk:
            begin(response, for: cat, at: now, hold: 3, lookingAt: cursor)
        case .pounce:
            let pos = pose.position(at: now)
            let goal = cursor.map { p in CGPoint(x: p.x + (pos.x < p.x ? -42 : 42), y: p.y + 14) }
            begin(.pounce, for: cat, at: now, target: goal, hold: 1.2, lookingAt: cursor)
            if store.allowMouseSwat, let cursor {
                let dir: CGFloat = cursor.x >= pos.x ? 1 : -1
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(260))
                    if DesktopMischiefController.shared.swatCursor(directionX: dir) {
                        pointer.customBubbles[cat.id] = ("啪！抓到鼠标啦🐾", Date.now.addingTimeInterval(2.4))
                        store.voice(for: .callOut, from: .pounce, catID: cat.id)
                        store.latestEvent = "\(cat.name)一爪把你的鼠标拍偏了！"
                    }
                }
            }
            pointer.quietUntil = t + 11
        default:
            begin(.watch, for: cat, at: now, hold: 7.5)
            pointer.quietUntil = t + 7
        }
    }

    private func tickMischief(cursor: CGPoint?, at now: Date) {
        guard store.mode == .mischief, now >= pointer.nextMischiefAt, pointer.held == nil else { return }
        let freeCats = store.cats.filter { cat in
            guard cat.rigBlueprint != nil, !pointer.encounters.involves(cat.id), let pose = poses[cat.id] else { return false }
            let placed = (pointer.placedUntil[cat.id] ?? .distantPast) > now
            return !placed && pose.visit == nil && pose.action.isAvailableForPlay
        }
        guard let cat = freeCats.randomElement(), let pose = poses[cat.id] else {
            pointer.nextMischiefAt = now.addingTimeInterval(8)
            return
        }
        let origin = pose.position(at: now)
        let roll = Double.random(in: 0..<1)

        // 1. 拍偏鼠标（需开启 allowMouseSwat，且鼠标在附近）
        if store.allowMouseSwat, let cursor, origin.distance(to: cursor) < 280, roll < 0.35 {
            let dir: CGFloat = cursor.x >= origin.x ? 1 : -1
            let goal = clamp(CGPoint(x: cursor.x - dir * 48, y: cursor.y + 12))
            begin(.pounce, for: cat, at: now, target: goal, hold: 1.15, lookingAt: cursor)
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(260))
                if DesktopMischiefController.shared.swatCursor(directionX: dir) {
                    pointer.customBubbles[cat.id] = ("啪！抓到鼠标啦🐾", Date.now.addingTimeInterval(2.4))
                    store.voice(for: .callOut, from: .pounce, catID: cat.id)
                    store.latestEvent = "\(cat.name)埋伏扑过来，把你的鼠标拍偏了！"
                }
            }
            pointer.nextMischiefAt = now.addingTimeInterval(Double.random(in: 18...30))
            return
        }

        // 2. 踩键盘乱打字（需开启 allowKeyboardWalk 且已授辅助功能权限）
        if store.allowKeyboardWalk, DesktopMischiefController.shared.isAccessibilityTrusted, roll < 0.62 {
            if let typed = DesktopMischiefController.shared.typeCatPawBurst() {
                let target = nearbyPoint(from: origin, minRadius: 120, maxRadius: 240)
                begin(.wander, for: cat, at: now, target: target, next: .watch)
                pointer.customBubbles[cat.id] = ("踩键盘: \(typed)🐾", now.addingTimeInterval(2.8))
                store.voice(for: .callOut, from: pose.action, catID: cat.id)
                store.latestEvent = "\(cat.name)从键盘上踩了过去：\(typed)"
                pointer.nextMischiefAt = now.addingTimeInterval(Double.random(in: 26...42))
                return
            }
        }

        // 3. 挡住你正在看/读的内容（无需权限，直接走过来在光标正下方揣手趴下！）
        if store.allowScreenBlock, let cursor, pointer.stillness.seconds >= 5.0 {
            let blockSpot = clamp(CGPoint(x: cursor.x + CGFloat.random(in: -24...24), y: cursor.y + 38))
            if origin.distance(to: blockSpot) > 55 {
                let lines = ["别看了，摸我~", "就趴这儿!", "陪我玩嘛~"]
                let line = lines.randomElement() ?? "别看了，摸我~"
                begin(.wander, for: cat, at: now, target: blockSpot, next: .loaf)
                pointer.customBubbles[cat.id] = (line, now.addingTimeInterval(4.5))
                store.voice(for: .callOut, from: pose.action, catID: cat.id)
                store.latestEvent = "\(cat.name)偏偏走到你正在看的地方趴下了。"
                pointer.nextMischiefAt = now.addingTimeInterval(Double.random(in: 22...36))
                return
            }
        }

        pointer.nextMischiefAt = now.addingTimeInterval(10)
    }

    private func cheekPosition(for cat: CatProfile, origin: CGPoint, cursor: CGPoint) -> CGPoint? {
        let candidates = [true, false].compactMap { faceRight -> CGPoint? in
            let sign: CGFloat = faceRight ? 1 : -1
            let cheek = pointer.surfaces[cat.id]?.cheekOffset(profile: cat, url: cat.photoURL, facingRight: faceRight, side: side)
                ?? CGPoint(x: sign * side * 0.38, y: -side * 0.14)
            let center = clamp(CGPoint(x: cursor.x - cheek.x - sign * 12, y: cursor.y - cheek.y))
            let gap = sign * (cursor.x - center.x - cheek.x)
            guard (7...21).contains(gap), abs(center.y + cheek.y - cursor.y) < 23,
                  (cursor.x >= origin.x) == faceRight else { return nil }
            return center
        }
        return candidates.min { $0.distance(to: origin) < $1.distance(to: origin) }
    }

    private func winter(at date: Date) -> Double {
        store.seasonSetting.winterBias(month: Calendar.current.component(.month, from: date))
    }

    private func travelDuration(_ distance: CGFloat, for action: CatAction) -> Double {
        distance < 1 ? 0 : min(6.5, max(0.42, distance / action.speed))
    }

    private func hitTest(cat: CatProfile, at p: CGPoint, time: Date) -> Bool {
        guard cat.rigBlueprint != nil, let pose = poses[cat.id] else { return false }
        let center = pose.position(at: time)
        let bounds = CGRect(x: center.x - side/2, y: center.y - side/2, width: side, height: side)
        return pointer.surfaces[cat.id]?.contains(p, in: bounds, facing: pose.facing, url: cat.photoURL) == true
    }

    private func preview() {
        guard store.overlayVisible, let request = store.poseRequest, request.action.allowed(in: store.mode),
              let cat = store.cats.first(where: { $0.id == request.catID }) else { return }
        seed()
        let now = Date.now
        cancelEncounter(involving: cat.id, at: now)
        let origin = poses[cat.id]?.position(at: now) ?? .zero
        let target = destination(for: request.action, from: origin, cursor: cursorPoint)
        if pointer.touching == cat.id { pointer.tracker = PettingTracker(); pointer.touching = nil }
        begin(request.action, for: cat, at: now, target: target, preview: true)
    }

    private func begin(_ action: CatAction, for cat: CatProfile, at now: Date, target: CGPoint? = nil,
                       hold: TimeInterval? = nil, next: CatAction? = nil, preview: Bool = false,
                       visit: VisitInterest? = nil, lookingAt: CGPoint? = nil,
                       encounter: Bool = false, movementTime: TimeInterval? = nil) {
        guard let previous = poses[cat.id] else { return }
        let origin = previous.position(at: now)
        let dest = clamp(target ?? origin)
        let dx = (lookingAt?.x ?? dest.x) - origin.x
        let facing: CGFloat = abs(dx) < 6 ? previous.facing : (dx < 0 ? -1 : 1)
        let distance = dest.distance(to: origin)
        let travel = distance < 1 ? 0 : (movementTime ?? travelDuration(distance, for: action))
        let duration = hold ?? (travel > 0 ? travel : BehaviorEngine.hold(action, personality: cat.personality,
                                                         winter: winter(at: now), roll: .random(in: 0..<1)))
        let socialGesture = encounter && (action == .greetSniff || action == .greetRub)
        let waiting = cat.rigBlueprint != nil && (action.waitsForTouchClip || socialGesture)
            && (action != previous.action || previous.waitingForClip)
        poses[cat.id] = OverlayPose(origin: origin, destination: dest, action: action, facing: facing,
                                   started: now, travel: travel, ready: waiting ? .distantFuture : now.addingTimeInterval(max(duration, travel)),
                                   nextAction: next, isPreview: preview, visit: visit,
                                   napEnd: action == .sleepMurmur ? (previous.action == .nap ? previous.ready : previous.napEnd) : nil,
                                   bellyEnd: action == .bellyNuzzle ? (previous.action == .bellyUp ? previous.ready : previous.bellyEnd) : nil,
                                   waitingForClip: waiting, fromEncounter: encounter)
        store.recordLiveAction(action, for: cat.id)
        store.livePositions[cat.id] = dest
        if [.greetSniff, .greetRub, .wakeStretch, .puffYowl, .callOut, .startle].contains(action) {
            store.voice(for: action, from: previous.action, catID: cat.id)
        }
        if !encounter && pointer.encounters.activeKind == nil { store.latestEvent = cat.name + action.title + "。" }
    }

    private func acknowledgeClip(_ action: CatAction, cat: CatProfile) {
        guard var pose = poses[cat.id], pose.waitingForClip, pose.action == action else { return }
        let now = Date.now
        let seconds = pose.fromEncounter ? action.motion.seconds :
            BehaviorEngine.hold(action, personality: cat.personality, winter: winter(at: now), roll: 0)
        pose.ready = now.addingTimeInterval(seconds)
        pose.waitingForClip = false
        poses[cat.id] = pose
    }

    private func destination(for action: CatAction, from p: CGPoint, cursor: CGPoint?) -> CGPoint? {
        switch action {
        case .chase, .pounce: return cursor ?? nearbyPoint(from: p, minRadius: 140, maxRadius: 360)
        case .wander: return nearbyPoint(from: p, minRadius: 130, maxRadius: 340)
        case .zoom: return nearbyPoint(from: p, minRadius: 220, maxRadius: 480)
        case .approach, .stalk:
            guard let cursor else { return action == .approach ? nearbyPoint(from: p, minRadius: 130, maxRadius: 320) : nil }
            let dx = p.x < cursor.x ? -1.0 : 1.0
            return CGPoint(x: cursor.x + dx * (action == .stalk ? 100 : 58), y: cursor.y + 14)
        default: return nil
        }
    }

    private func nearbyPoint(from origin: CGPoint, minRadius: CGFloat, maxRadius: CGFloat) -> CGPoint {
        for _ in 0..<8 {
            let angle = CGFloat.random(in: 0..<(2 * .pi))
            let dist = CGFloat.random(in: minRadius...maxRadius)
            let candidate = clamp(CGPoint(x: origin.x + cos(angle) * dist, y: origin.y + sin(angle) * dist))
            if candidate.distance(to: origin) >= minRadius * 0.65 {
                return candidate
            }
        }
        return randomPoint()
    }

    private func randomPoint() -> CGPoint {
        let a = clamp(.zero)
        let b = clamp(CGPoint(x: screenFrame.width, y: screenFrame.height))
        return CGPoint(x: .random(in: a.x...b.x), y: .random(in: a.y...b.y))
    }

    private func clamp(_ p: CGPoint) -> CGPoint {
        let mx = min(screenFrame.width / 2, side / 2)
        let my = min(screenFrame.height / 2, side / 2 + 10)
        return CGPoint(x: min(max(mx, p.x), screenFrame.width - mx),
                       y: min(max(my, p.y), screenFrame.height - my))
    }
}

private extension CGPoint {
    func distance(to p: CGPoint) -> CGFloat { hypot(x - p.x, y - p.y) }
}

private extension CatAction {
    func allowed(in mode: CompanionMode) -> Bool {
        switch self {
        case .chase, .stalk, .pounce, .zoom, .playTogether, .startle: mode == .mischief
        default: true
        }
    }

    var speed: CGFloat {
        switch self {
        case .zoom, .chase, .pounce: 400
        case .playTogether: 290
        case .stalk: 105
        default: 165
        }
    }

    var isAvailableForPlay: Bool { [.watch, .loaf, .wander, .groom].contains(self) }
}

private struct CatStatusCueView: View {
    let action: CatAction
    let elapsed: TimeInterval
    let date: Date
    var customText: String? = nil

    var body: some View {
        if let customText {
            Text(customText)
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .foregroundStyle(Palette.terracotta)
                .padding(.horizontal, 9)
                .padding(.vertical, 3.5)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().stroke(Palette.terracotta.opacity(0.45), lineWidth: 1))
                .shadow(color: .black.opacity(0.08), radius: 3, y: 1)
                .offset(y: -8)
        } else {
            standardCue
        }
    }

    @ViewBuilder
    private var standardCue: some View {
        switch action {
        case .nap:
            let cycle = (date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3.6)) / 3.6
            let fade = sin(.pi * cycle)
            HStack(spacing: 2) {
                Text("z")
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .offset(y: -cycle * 8)
                Text("z")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .offset(y: -cycle * 13 - 2)
            }
            .foregroundStyle(Palette.ink.opacity(0.45 * fade))
            .shadow(color: .white.opacity(0.8), radius: 2)
        case .petRub, .loafNuzzle, .bellyUp, .bellyNuzzle, .greetRub:
            let p = min(1, elapsed / 2.2)
            let fade = sin(.pi * min(1, p))
            HStack(spacing: 4) {
                Image(systemName: "heart.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Palette.terracotta.opacity(0.85 * fade))
                    .offset(y: -p * 14)
                Text("呼噜~")
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .foregroundStyle(Palette.ink.opacity(0.72 * fade))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.ultraThinMaterial, in: Capsule())
                    .opacity(fade)
                    .offset(y: -p * 10)
            }
        case .sleepMurmur:
            let p = min(1, elapsed / 2.0)
            let fade = sin(.pi * p)
            Text("♪ 嗯~")
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .foregroundStyle(Palette.ink.opacity(0.75 * fade))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.ultraThinMaterial, in: Capsule())
                .opacity(fade)
                .offset(y: -p * 10)
        case .startle:
            let p = min(1, elapsed / 0.85)
            let fade = sin(.pi * min(1, p))
            Text("哈！💢")
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .foregroundStyle(Palette.terracotta)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(.ultraThinMaterial, in: Capsule())
                .opacity(fade)
                .offset(y: -p * 14)
        case .puffYowl:
            let p = min(1, elapsed / 1.55)
            let fade = sin(.pi * min(1, p))
            let shake = sin(elapsed * 26) * 2.0
            let lines = ["老吴~~💢", "嗷呜!!💢", "老吴老吴!"]
            let line = lines[Int(abs(date.timeIntervalSinceReferenceDate / 2.0)) % lines.count]
            Text(line)
                .font(.system(size: 11.5, weight: .bold, design: .rounded))
                .foregroundStyle(Palette.terracotta)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().stroke(Palette.terracotta.opacity(0.45), lineWidth: 1))
                .opacity(fade)
                .offset(x: shake, y: -p * 12)
        case .callOut:
            let p = min(1, elapsed / 1.35)
            let fade = sin(.pi * min(1, p))
            let lines = ["老吴~?", "嗷呜~", "喵呜~?"]
            let line = lines[Int(abs(date.timeIntervalSinceReferenceDate / 2.0)) % lines.count]
            Text(line)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(Palette.ink.opacity(0.85))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(.ultraThinMaterial, in: Capsule())
                .opacity(fade)
                .offset(y: -p * 12)
        default:
            EmptyView()
        }
    }
}
