import AppKit
import DesktopCatsCore
import SwiftUI
import UniformTypeIdentifiers

private enum AppSection: String, CaseIterable, Identifiable {
    case scene
    case cats
    case preferences

    var id: String { rawValue }
    var title: String {
        switch self {
        case .scene: "桌面活动"
        case .cats: "我的猫咪"
        case .preferences: "桌面设置"
        }
    }
    var symbol: String {
        switch self {
        case .scene: "sparkles.rectangle.stack"
        case .cats: "pawprint.fill"
        case .preferences: "slider.horizontal.3"
        }
    }
}

struct ContentView: View {
    @ObservedObject var store: CatStore
    @Environment(\.openWindow) private var openWindow
    @State private var section: AppSection = .scene
    @State private var selectedCatID: UUID?
    @State private var photoTargetID: UUID?
    @State private var showingImporter = false
    @State private var showingError = false
    @State private var errorMessage = ""
    @State private var importing = false

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(Palette.line).frame(width: 1)
            VStack(spacing: 0) {
                header
                Rectangle().fill(Palette.line).frame(height: 1)
                switch section {
                case .scene:
                    scenePage
                case .cats:
                    CatEditorView(
                        store: store,
                        selectedCatID: $selectedCatID,
                        onChoosePhoto: choosePhoto,
                        onDropPhoto: { url, id in importPhotoURL(url, for: id) }
                    )
                case .preferences:
                    PreferencesView(store: store)
                }
            }
        }
        .background(Palette.paper)
        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: [.image],
            allowsMultipleSelection: false,
            onCompletion: importPhoto
        )
        .alert("猫咪照片", isPresented: $showingError) {
            Button("好", role: .cancel) { }
        } message: {
            Text(errorMessage)
        }
        .overlay {
            if importing {
                ZStack {
                    Color.black.opacity(0.18).ignoresSafeArea()
                    HStack(spacing: 11) {
                        ProgressView()
                        Text("正在本机生成猫咪剪影与动作骨架…")
                            .font(.system(size: 13, weight: .medium))
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 14)
                    .background(.white, in: RoundedRectangle(cornerRadius: 10))
                    .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
                }
            }
        }
        .onAppear {
            if selectedCatID == nil { selectedCatID = store.cats.first?.id }
            store.onOpenControlPanel = {
                openWindow(id: "main")
                NSApplication.shared.activate(ignoringOtherApps: true)
            }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "pawprint.fill")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(Palette.terracotta)
                    .frame(width: 38, height: 38)
                    .background(.white.opacity(0.88), in: RoundedRectangle(cornerRadius: 10))
                    .shadow(color: .black.opacity(0.05), radius: 3, y: 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text("爪影")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Palette.ink)
                    Text("Pawture")
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                        .foregroundStyle(Palette.muted)
                }
            }
            .padding(.bottom, 18)

            ForEach(AppSection.allCases) { item in
                Button {
                    section = item
                    if selectedCatID == nil { selectedCatID = store.cats.first?.id }
                } label: {
                    HStack(spacing: 11) {
                        Image(systemName: item.symbol)
                            .font(.system(size: 14, weight: .medium))
                            .frame(width: 20)
                        Text(item.title)
                            .font(.system(size: 13, weight: .medium))
                        Spacer(minLength: 0)
                        if item == .cats {
                            Text("\(store.cats.count)")
                                .font(.system(size: 10, weight: .semibold, design: .rounded))
                                .foregroundStyle(Palette.muted)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Palette.paper, in: Capsule())
                        }
                    }
                    .foregroundStyle(section == item ? Palette.ink : Palette.muted)
                    .padding(.horizontal, 12)
                    .frame(height: 40)
                    .background(section == item ? .white : .clear, in: RoundedRectangle(cornerRadius: 8))
                    .shadow(color: section == item ? .black.opacity(0.04) : .clear, radius: 2, y: 1)
                }
                .buttonStyle(.plain)
            }

            Spacer(minLength: 20)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 7) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 10, weight: .semibold))
                    Text("照片只保存在这台 Mac")
                        .font(.system(size: 10, weight: .medium))
                }
                Text("右键桌面猫咪可快速互动或隐藏")
                    .font(.system(size: 10))
                    .foregroundStyle(Palette.muted.opacity(0.85))
            }
            .foregroundStyle(Palette.muted)
            .padding(.horizontal, 8)
            .padding(.bottom, 3)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 19)
        .frame(width: 202)
        .background(Palette.sidebar)
    }

    private var header: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(section.title)
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                Text(store.overlayVisible
                     ? "\(store.cats.count) 只小猫正在桌边 · \(store.mode == .mischief ? "捣乱模式（可玩逗猫棒）" : "安静陪伴模式")"
                     : "桌面猫咪已暂时收起，随时可重新唤出")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Palette.muted)
            }
            Spacer()
            HStack(spacing: 8) {
                Circle()
                    .fill(store.overlayVisible ? Palette.leaf : Palette.muted)
                    .frame(width: 8, height: 8)
                Text(store.overlayVisible ? "桌面在线" : "已隐藏")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Palette.muted)
            }
            Picker("互动模式", selection: $store.mode) {
                ForEach(CompanionMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 168)
        }
        .padding(.horizontal, 23)
        .padding(.vertical, 16)
    }

    private var scenePage: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(store.overlayVisible ? Palette.leaf : Palette.muted)
                            .frame(width: 8, height: 8)
                        Text(store.overlayVisible ? "猫咪正在桌面活动" : "猫咪暂时休息")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Palette.ink)
                    }
                    Text(store.mode == .mischief
                         ? "在醒着的猫旁晃动鼠标再停住，它会伏低扑向逗猫棒。"
                         : "轻划猫背可以摸摸它；按住猫身可拖到不挡字的位置。")
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.muted)
                }
                Spacer()
                encounterMenu
                Button {
                    store.soundEnabled.toggle()
                } label: {
                    Image(systemName: store.soundEnabled ? "speaker.wave.2" : "speaker.slash")
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(.borderless)
                .help(store.soundEnabled ? "静音" : "打开猫咪声音")
                .accessibilityLabel(store.soundEnabled ? "静音" : "打开猫咪声音")
                Divider().frame(height: 18)
                Toggle("显示桌面猫咪", isOn: $store.overlayVisible)
                    .toggleStyle(.switch)
                    .tint(Palette.leaf)
                    .font(.system(size: 12, weight: .medium))
                    .fixedSize()
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .background(.white.opacity(0.78), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Palette.line, lineWidth: 1))

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 340), spacing: 14)], spacing: 14) {
                        ForEach(store.cats) { cat in
                            CatActionCard(cat: cat, store: store) {
                                selectedCatID = cat.id
                                section = .cats
                            }
                        }
                    }
                    .padding(1)

                    if !store.activityLog.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 6) {
                                Image(systemName: "clock")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Palette.terracotta)
                                Text("最近动态")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(Palette.ink)
                            }
                            ForEach(store.activityLog.prefix(4)) { entry in
                                HStack(spacing: 8) {
                                    Text(entry.date, format: .dateTime.hour().minute().second())
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(Palette.muted)
                                    Text(entry.message)
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(Palette.ink.opacity(0.88))
                                    Spacer(minLength: 0)
                                }
                            }
                        }
                        .padding(14)
                        .background(.white.opacity(0.65), in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Palette.line, lineWidth: 1))
                    }
                }
            }
        }
        .padding(18)
    }

    private var encounterMenu: some View {
        let cats = store.cats.filter { $0.rigBlueprint != nil }
        return Menu {
            if cats.count == 2 {
                encounterOptions(cats[0], cats[1])
            } else {
                ForEach(cats.indices, id: \.self) { i in
                    ForEach(cats.dropFirst(i + 1)) { other in
                        Menu("\(cats[i].name)和\(other.name)") { encounterOptions(cats[i], other) }
                    }
                }
            }
        } label: {
            Label("猫咪互动", systemImage: "pawprint")
        }
        .fixedSize()
        .disabled(cats.count < 2)
        .help("在桌面上试演两只猫的互动")
    }

    @ViewBuilder
    private func encounterOptions(_ first: CatProfile, _ second: CatProfile) -> some View {
        ForEach(EncounterKind.allCases, id: \.self) { kind in
            Button(kind.title) { store.preview(kind, between: first, and: second) }
                .disabled(kind == .chase && store.mode != .mischief)
        }
    }

    private func choosePhoto(for id: UUID) {
        photoTargetID = id
        showingImporter = true
    }

    private func importPhoto(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result,
              let sourceURL = urls.first,
              let targetID = photoTargetID else { return }
        importPhotoURL(sourceURL, for: targetID)
    }

    private func importPhotoURL(_ sourceURL: URL, for targetID: UUID) {
        importing = true
        Task {
            do {
                let cutoutPath = try await CatPhotoProcessor.makeLocalCutout(from: sourceURL)
                let rigBlueprint = try? await CatPoseAnalyzer.analyze(cutoutPath)
                if let index = store.cats.firstIndex(where: { $0.id == targetID }) {
                    var updated = store.cats[index]
                    updated.bundleImageName = nil
                    updated.imagePath = cutoutPath.path
                    updated.rigBlueprint = rigBlueprint
                    store.update(updated)
                    store.latestEvent = rigBlueprint == nil
                        ? "\(updated.name)的照片已保存，请更换一张脸和身体清晰的照片以启用动作。"
                        : "\(updated.name)已建立本机动作骨架。"
                }
                if rigBlueprint == nil {
                    errorMessage = "已保存照片，但没能定位猫的身体。可以更换为脸和身体轮廓清晰的一张照片。"
                    showingError = true
                }
            } catch {
                errorMessage = error.localizedDescription
                showingError = true
            }
            importing = false
        }
    }
}

private struct CatActionCard: View {
    let cat: CatProfile
    @ObservedObject var store: CatStore
    let edit: () -> Void
    @State private var action = CatAction.watch
    @State private var started = Date.now
    @State private var deadline = Date.distantFuture
    @State private var napEnd: Date?
    @State private var bellyEnd: Date?
    @State private var taps = CatTapResponder()
    @State private var tracker = PettingTracker()
    @State private var surface = CatTouchSurface()

    private var liveAction: CatAction {
        store.liveActions[cat.id] ?? action
    }

    private var petCount: Int {
        store.petCounts[cat.id] ?? 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(cat.name)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Palette.ink)
                        Text(liveAction.title)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Palette.leaf)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2.5)
                            .background(Palette.leaf.opacity(0.11), in: Capsule())
                    }
                    if petCount > 0 {
                        Text("已互动抚摸 \(petCount) 次")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Palette.muted)
                    }
                }
                Spacer()
                Button("性格与形象", action: edit)
                    .buttonStyle(.link)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Palette.leaf)
            }
            TimelineView(.animation(minimumInterval: 1.0 / 45)) { frame in
                RiggedCatPhotoView(profile: cat, action: action,
                                   elapsed: max(0, frame.date.timeIntervalSince(started)),
                                   onVisibleFrame: { surface.present($0, for: cat.photoURL) },
                                   onClipReady: { ready in
                                       guard ready == action, ready.waitsForTouchClip, deadline == .distantFuture else { return }
                                       deadline = Date.now.addingTimeInterval(BehaviorEngine.hold(ready,
                                                        personality: cat.personality, winter: 0, roll: 0))
                                   })
                    .frame(width: 210, height: 210)
                    .overlay { PreviewPettingInput(sample: touch, tap: tap) }
                    .accessibilityElement(children: .ignore)
                    .accessibilityAddTraits(.isImage)
                    .accessibilityLabel(cat.name)
                    .accessibilityValue(action.title)
                    .accessibilityIdentifier("panel-cat-\(cat.id)")
            }
            .frame(maxWidth: .infinity)
            .background(
                LinearGradient(
                    colors: [Palette.stageSky.opacity(0.9), Palette.paper],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                in: RoundedRectangle(cornerRadius: 9)
            )
            if cat.rigBlueprint == nil {
                Button("设置猫咪照片", action: edit)
                    .buttonStyle(.borderedProminent)
                    .tint(Palette.leaf)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("在桌面试演动作")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Palette.muted)
                    HStack(spacing: 6) {
                        ForEach([CatAction.wander, .loaf, .nap, .wakeStretch, .petRub, .bellyUp, .puffYowl]) { pose in
                            Button {
                                store.preview(pose, for: cat)
                            } label: {
                                Text(label(pose))
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .tint(action == pose ? Palette.leaf : Palette.ink)
                            .accessibilityLabel("\(cat.name) · \(label(pose))")
                        }
                    }
                }
            }
        }
        .padding(16)
        .background(.white.opacity(0.84), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Palette.line, lineWidth: 1))
        .onChange(of: store.poseRequest?.id) { _, _ in
            guard let request = store.poseRequest, request.catID == cat.id else { return }
            tracker = PettingTracker()
            begin(request.action)
        }
        .onChange(of: store.liveActions[cat.id]) { _, synced in
            guard let synced, deadline == .distantFuture, synced != action else { return }
            action = synced
            started = .now
        }
        .task(id: deadline) {
            guard deadline != .distantFuture else { return }
            do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) } catch { return }
            guard !Task.isCancelled,
                  let next = BehaviorEngine.afterTouch(action, napExpired: napEnd.map { $0 <= .now } ?? false,
                                                       bellyExpired: bellyEnd.map { $0 <= .now } ?? false) else { return }
            begin(next)
        }
    }

    private func touch(_ point: CGPoint?, in bounds: CGRect) {
        guard cat.rigBlueprint != nil else { return }
        let contact = point.flatMap { surface.contains($0, in: bounds, url: cat.photoURL) ? $0 : nil }
        if let response = tracker.sample(contact, at: ProcessInfo.processInfo.systemUptime,
                    action: action, personality: cat.personality, roll: Double.random(in: 0..<1)) {
            respond(response)
        }
    }

    private func tap(_ point: CGPoint, in bounds: CGRect) {
        guard cat.rigBlueprint != nil, surface.contains(point, in: bounds, url: cat.photoURL) else { return }
        if let response = taps.tap(at: ProcessInfo.processInfo.systemUptime, action: action,
                                   personality: cat.personality, roll: .random(in: 0..<1)) {
            respond(response)
        }
    }

    private func respond(_ response: CatAction) {
        store.recordPet(for: cat.id)
        store.voice(for: response, from: action, catID: cat.id)
        store.latestEvent = cat.name + response.title + "。"
        begin(response)
    }

    private func begin(_ next: CatAction) {
        let now = Date.now
        let winter = store.seasonSetting.winterBias(month: Calendar.current.component(.month, from: now))
        let end = now.addingTimeInterval(BehaviorEngine.hold(next, personality: cat.personality,
                                                             winter: winter, roll: .random(in: 0..<1)))
        if next == .bellyUp {
            deadline = action == .bellyNuzzle ? (bellyEnd ?? end) : end
            bellyEnd = deadline
            napEnd = nil
        } else if next == .nap {
            deadline = action == .sleepMurmur ? (napEnd ?? end) : end
            napEnd = deadline
        } else if next.waitsForTouchClip && (action != next || deadline == .distantFuture) && cat.rigBlueprint != nil {
            deadline = .distantFuture
            if next != .sleepMurmur { napEnd = nil }
        } else {
            deadline = BehaviorEngine.afterTouch(next) == nil ? .distantFuture : end
            if next != .sleepMurmur { napEnd = nil }
        }
        if next != .bellyUp && next != .bellyNuzzle { bellyEnd = nil }
        action = next
        started = now
    }

    private func label(_ action: CatAction) -> String {
        switch action {
        case .loaf: "侧卧"
        case .nap: "蜷睡"
        case .wakeStretch: "睡醒"
        case .petRub: "蹭手"
        case .bellyUp: "翻肚皮"
        case .puffYowl: "炸毛"
        default: "走路"
        }
    }
}

private struct CatEditorView: View {
    @ObservedObject var store: CatStore
    @Binding var selectedCatID: UUID?
    let onChoosePhoto: (UUID) -> Void
    let onDropPhoto: (URL, UUID) -> Void
    @State private var confirmDeleteID: UUID?
    @State private var isDropTargeted = false

    private var selectedProfile: CatProfile? {
        store.cats.first(where: { $0.id == selectedCatID })
    }

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("猫咪列表")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Palette.muted)
                    Spacer()
                    Button {
                        selectedCatID = store.addCat()
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Palette.leaf)
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                    .help("添加猫咪")
                }
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(store.cats) { cat in
                            Button {
                                selectedCatID = cat.id
                            } label: {
                                HStack(spacing: 9) {
                                    CatPhotoView(profile: cat)
                                        .frame(width: 37, height: 44)
                                        .background(Palette.stageSky, in: RoundedRectangle(cornerRadius: 6))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(cat.name)
                                            .font(.system(size: 12.5, weight: .medium))
                                            .foregroundStyle(Palette.ink)
                                            .lineLimit(1)
                                        Text(cat.rigBlueprint == nil ? "待选照片" : (store.liveActions[cat.id]?.title ?? "在线"))
                                            .font(.system(size: 10))
                                            .foregroundStyle(Palette.muted)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(7)
                                .background(selectedCatID == cat.id ? .white : .clear, in: RoundedRectangle(cornerRadius: 8))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .frame(width: 204)
            .frame(maxHeight: .infinity)
            .background(.white.opacity(0.68), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Palette.line, lineWidth: 1))

            if let profile = selectedProfile {
                profileEditor(profile)
            } else {
                ContentUnavailableView("还没有猫咪", systemImage: "pawprint", description: Text("添加一只猫咪开始设置。"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(18)
        .onAppear {
            if selectedCatID == nil { selectedCatID = store.cats.first?.id }
        }
        .alert("移除这只猫咪？", isPresented: Binding(
            get: { confirmDeleteID != nil },
            set: { if !$0 { confirmDeleteID = nil } }
        )) {
            Button("取消", role: .cancel) { confirmDeleteID = nil }
            Button("移除", role: .destructive) {
                if let id = confirmDeleteID {
                    store.removeCat(id)
                    selectedCatID = store.cats.first?.id
                    confirmDeleteID = nil
                }
            }
        } message: {
            Text("它会从桌面和列表中移除，不会删除你电脑里的原始照片。")
        }
    }

    private func profileEditor(_ profile: CatProfile) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .center, spacing: 22) {
                    ZStack(alignment: .bottom) {
                        CatPhotoView(profile: profile)
                            .frame(width: 196, height: 224)
                            .background(Palette.stageSky, in: RoundedRectangle(cornerRadius: 10))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .stroke(isDropTargeted ? Palette.leaf : Palette.line,
                                            style: StrokeStyle(lineWidth: isDropTargeted ? 2 : 1, dash: isDropTargeted ? [5, 4] : []))
                            )
                        Text(isDropTargeted ? "松开以更换照片" : "支持直接拖入照片")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(isDropTargeted ? Palette.leaf : Palette.muted)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(.white.opacity(0.86), in: Capsule())
                            .padding(.bottom, 8)
                    }
                    .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                        guard let item = providers.first else { return false }
                        _ = item.loadObject(ofClass: URL.self) { url, _ in
                            guard let url else { return }
                            Task { @MainActor in onDropPhoto(url, profile.id) }
                        }
                        return true
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        Text("专属形象")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Palette.muted)
                        TextField("猫咪名字", text: nameBinding(for: profile))
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 15, weight: .medium))
                            .frame(maxWidth: 270)
                        HStack(spacing: 10) {
                            Button {
                                onChoosePhoto(profile.id)
                            } label: {
                                Label("更换照片", systemImage: "photo.badge.plus")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(Palette.leaf)

                            if store.cats.count > 1 {
                                Button(role: .destructive) {
                                    confirmDeleteID = profile.id
                                } label: {
                                    Label("移除", systemImage: "trash")
                                        .font(.system(size: 12, weight: .medium))
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                        Text(profile.rigBlueprint == nil
                             ? "请选择一张只有它、脸和身体轮廓清晰的照片。"
                             : "已完成本机轮廓与关键点识别，可响应抚摸与互动。")
                            .font(.system(size: 11))
                            .foregroundStyle(Palette.muted)
                    }
                    Spacer(minLength: 0)
                }

                Rectangle().fill(Palette.line).frame(height: 1)

                VStack(alignment: .leading, spacing: 10) {
                    Text("性格预设")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Palette.ink)
                    HStack(spacing: 8) {
                        ForEach(CatPersonalityPreset.all) { preset in
                            Button {
                                apply(preset.personality, to: profile)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(preset.title)
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(Palette.ink)
                                    Text(preset.subtitle)
                                        .font(.system(size: 10))
                                        .foregroundStyle(Palette.muted)
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 11)
                                .padding(.vertical, 8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    profile.personality == preset.personality ? Palette.leaf.opacity(0.14) : Palette.paper,
                                    in: RoundedRectangle(cornerRadius: 8)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8)
                                        .stroke(profile.personality == preset.personality ? Palette.leaf : Palette.line, lineWidth: 1)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("性格微调")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Palette.ink)
                        Text("每一项都会真实影响它在桌面的作息与互动倾向")
                            .font(.system(size: 11))
                            .foregroundStyle(Palette.muted)
                    }

                    ForEach(CatTrait.allCases) { trait in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 14) {
                                Text(trait.title)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(Palette.ink)
                                    .frame(width: 48, alignment: .leading)
                                Slider(value: traitBinding(trait, profile: profile), in: 0...1)
                                    .tint(Palette.leaf)
                                Text("\(Int(profile.personality.value(for: trait) * 100))")
                                    .font(.system(size: 11, weight: .medium, design: .rounded))
                                    .foregroundStyle(Palette.muted)
                                    .monospacedDigit()
                                    .frame(width: 30, alignment: .trailing)
                            }
                            Text(trait.hint)
                                .font(.system(size: 10.5))
                                .foregroundStyle(Palette.muted)
                                .padding(.leading, 62)
                        }
                        .frame(maxWidth: 560)
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(.white.opacity(0.76), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Palette.line, lineWidth: 1))
    }

    private func apply(_ personality: CatPersonality, to profile: CatProfile) {
        guard let index = store.cats.firstIndex(where: { $0.id == profile.id }) else { return }
        var updated = store.cats[index]
        updated.personality = personality
        store.update(updated)
    }

    private func nameBinding(for profile: CatProfile) -> Binding<String> {
        Binding(
            get: { store.cats.first(where: { $0.id == profile.id })?.name ?? profile.name },
            set: { value in
                guard let index = store.cats.firstIndex(where: { $0.id == profile.id }) else { return }
                var updated = store.cats[index]
                updated.name = value
                store.update(updated)
            }
        )
    }

    private func traitBinding(_ trait: CatTrait, profile: CatProfile) -> Binding<Double> {
        Binding(
            get: { store.cats.first(where: { $0.id == profile.id })?.personality.value(for: trait) ?? 0.5 },
            set: { value in
                guard let index = store.cats.firstIndex(where: { $0.id == profile.id }) else { return }
                var updated = store.cats[index]
                updated.personality.set(value, for: trait)
                store.update(updated)
            }
        )
    }
}

private struct PreferencesView: View {
    @ObservedObject var store: CatStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                preferenceCard(title: "桌面呈现", subtitle: "调整猫咪在屏幕上的大小与视觉细节") {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 14) {
                            Text("猫咪大小")
                                .font(.system(size: 12.5, weight: .medium))
                                .frame(width: 82, alignment: .leading)
                            Slider(value: $store.catScale, in: 0.65...1.5, step: 0.05)
                                .tint(Palette.leaf)
                            Text("\(Int((store.catScale * 100).rounded()))%")
                                .font(.system(size: 11.5, weight: .medium, design: .rounded))
                                .foregroundStyle(Palette.muted)
                                .monospacedDigit()
                                .frame(width: 42, alignment: .trailing)
                            Button("重置") { store.catScale = 1.0 }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }

                        HStack(spacing: 14) {
                            Text("名字标签")
                                .font(.system(size: 12.5, weight: .medium))
                                .frame(width: 82, alignment: .leading)
                            Picker("名字标签", selection: $store.nameTagMode) {
                                ForEach(NameTagMode.allCases) { mode in
                                    Text(mode.title).tag(mode)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .frame(width: 240)
                            Spacer()
                        }

                        Toggle(isOn: $store.showStatusCues) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("显示状态小气泡")
                                    .font(.system(size: 12.5, weight: .medium))
                                Text("睡觉时浮现轻柔 Zzz，抚摸呼噜时显示温暖微动效（静音时也能感知情绪）")
                                    .font(.system(size: 11))
                                    .foregroundStyle(Palette.muted)
                            }
                        }
                        .toggleStyle(.switch)
                        .tint(Palette.leaf)
                    }
                }

                preferenceCard(title: "声音与作息", subtitle: "轻柔的呼噜、招呼声与季节作息节律") {
                    VStack(alignment: .leading, spacing: 14) {
                        Toggle(isOn: $store.soundEnabled) {
                            Text("开启猫咪声音")
                                .font(.system(size: 12.5, weight: .medium))
                        }
                        .toggleStyle(.switch)
                        .tint(Palette.leaf)

                        HStack(spacing: 14) {
                            Text("声音音量")
                                .font(.system(size: 12.5, weight: .medium))
                                .frame(width: 82, alignment: .leading)
                            Slider(value: $store.soundVolume, in: 0.1...1.0)
                                .tint(Palette.leaf)
                                .disabled(!store.soundEnabled)
                            Button("试听呼噜") {
                                PetVoice.shared.play(.purr, volume: Float(store.soundVolume))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(!store.soundEnabled)
                            Button("试听招呼") {
                                PetVoice.shared.play(.trill, volume: Float(store.soundVolume))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(!store.soundEnabled)
                            Button("试听老吴叫") {
                                PetVoice.shared.play(.yowl, volume: Float(store.soundVolume), allowOverlap: true)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(!store.soundEnabled)
                        }

                        HStack(spacing: 14) {
                            Text("季节作息")
                                .font(.system(size: 12.5, weight: .medium))
                                .frame(width: 82, alignment: .leading)
                            Picker("季节作息", selection: $store.seasonSetting) {
                                ForEach(SeasonSetting.allCases, id: \.self) { setting in
                                    Text(setting.title).tag(setting)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .frame(width: 240)
                            Text("冬天小猫会更爱蜷着多睡一会儿")
                                .font(.system(size: 11))
                                .foregroundStyle(Palette.muted)
                            Spacer()
                        }
                    }
                }

                preferenceCard(title: "捣乱模式 · 干扰干活", subtitle: "仅在顶部切到「捣乱」模式时生效；工作赶稿时切回「陪伴」立刻恢复安静") {
                    VStack(alignment: .leading, spacing: 12) {
                        Toggle(isOn: $store.allowScreenBlock) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("挡住你正在看的内容")
                                    .font(.system(size: 12.5, weight: .medium))
                                Text("鼠标停在阅读区一会儿，小猫会偏偏走过来趴在你正看的地方（按住猫身可抱走）")
                                    .font(.system(size: 11))
                                    .foregroundStyle(Palette.muted)
                            }
                        }
                        .toggleStyle(.switch)
                        .tint(Palette.terracotta)

                        Toggle(isOn: $store.allowMouseSwat) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("一爪拍偏你的鼠标光标")
                                    .font(.system(size: 12.5, weight: .medium))
                                Text("小猫扑逗猫棒或埋伏突袭时，会把系统光标轻轻拍偏一小段（绝不锁死鼠标）")
                                    .font(.system(size: 11))
                                    .foregroundStyle(Palette.muted)
                            }
                        }
                        .toggleStyle(.switch)
                        .tint(Palette.terracotta)

                        HStack(alignment: .top, spacing: 12) {
                            Toggle(isOn: $store.allowKeyboardWalk) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("踩键盘乱打字（需辅助功能权限）")
                                        .font(.system(size: 12.5, weight: .medium))
                                    Text("偶尔走过时随机敲出 4 个无害小写字母（绝不按回车、删除或快捷键）")
                                        .font(.system(size: 11))
                                        .foregroundStyle(Palette.muted)
                                }
                            }
                            .toggleStyle(.switch)
                            .tint(Palette.terracotta)

                            Spacer()
                            if DesktopMischiefController.shared.isAccessibilityTrusted {
                                Label("已授权", systemImage: "checkmark.circle.fill")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(Palette.leaf)
                            } else {
                                Button("去授权辅助功能") {
                                    DesktopMischiefController.shared.requestAccessibilityPrompt()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                    }
                }

                preferenceCard(title: "窗口交互", subtitle: "保证工作时不误触、不挡字") {
                    Toggle(isOn: $store.clickThrough) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("点击穿透桌面猫咪")
                                .font(.system(size: 12.5, weight: .medium))
                            Text("开启后鼠标可直接点击猫身下的文档和按钮；随时可在菜单栏爪印里关闭")
                                .font(.system(size: 11))
                                .foregroundStyle(Palette.muted)
                        }
                    }
                    .toggleStyle(.switch)
                    .tint(Palette.leaf)
                }
            }
            .padding(18)
        }
    }

    private func preferenceCard<Content: View>(title: String, subtitle: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.muted)
            }
            content()
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.78), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Palette.line, lineWidth: 1))
    }
}
