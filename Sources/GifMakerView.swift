// The GIF Maker tab: build a scene from the game's characters, clothes, animations and items
// (plus your own pictures and models), preview it live and export a looping GIF.

import AppKit
import Combine
import SceneKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class GifMaker: ObservableObject {
  @Published var assets: GameAssets?
  @Published var loadError: String?
  @Published var actors: [Actor] = []
  @Published var props: [Prop] = []
  @Published var texts: [TextOverlay] = []
  /// When each character, prop or text shows. One that isn't here shows the whole time.
  @Published var spans: [UUID: Span] = [:]
  @Published var timelinePoppedOut = false
  /// Layer order of every character and prop, front first. The background is always behind.
  @Published var order: [UUID] = []
  @Published var settings = StageSettings()
  @Published var selection: UUID?
  @Published var playing = true
  @Published var size = 512
  /// Size of saved PNG frames.
  @Published var frameSize = 1024
  @Published var fps = 15
  @Published var autoLength = true
  @Published var seconds = 2.0
  @Published var limitSize = true
  @Published var status: String?
  @Published var busy = false
  let stage = GifStage()
  private var bag: Set<AnyCancellable> = []

  init() {
    Publishers.CombineLatest4($actors, $props, $order, $settings)
      .receive(on: RunLoop.main)
      .sink { [weak self] a, p, o, s in
        guard let self else { return }
        self.stage.apply(actors: a, props: p, order: o, settings: s)
        let loop = min(Self.longest, self.stage.loopLength(actors: a))
        if loop != self.loopSeconds { self.loopSeconds = loop }
      }
      .store(in: &bag)
    Publishers.CombineLatest4($spans, $texts, $loopSeconds, Publishers.CombineLatest($autoLength, $seconds))
      .sink { [weak self] spans, texts, loop, length in
        self?.stage.setTimeline(length: length.0 ? loop : length.1, spans: spans, texts: texts)
      }
      .store(in: &bag)
    $playing.sink { [weak self] on in self?.stage.setPlaying(on) }.store(in: &bag)
  }

  func load() {
    guard assets == nil else { return }
    let app = AppSettings.load().gameApp
    Task.detached {
      let a = GameAssets.load(gameApp: app)
      await MainActor.run {
        if let a {
          self.assets = a
          self.stage.setAssets(a)
          if self.actors.isEmpty { self.addActor(.maleZombie, randomOutfit: true) }
        } else {
          self.loadError = "Couldn't find Project Zomboid at \(app). Set the game's location in Settings."
        }
      }
    }
  }

  /// The longest animation, found each time the scene changes.
  @Published private(set) var loopSeconds = 2.0
  var exportSeconds: Double { autoLength ? loopSeconds : seconds }

  // MARK: actors

  func addActor(_ kind: ActorKind, randomOutfit: Bool = false) {
    guard let a = assets else { return }
    var x = Actor()
    x.facing = settings.effectiveYaw + 155
    if !actors.isEmpty { x.x = Double.random(in: -1...1); x.z = Double.random(in: -1...1) }
    setKind(&x, kind, a)
    if randomOutfit, kind.human { x.clothes = outfitItems(randomOutfitName(for: x), female: kind.female, random: true) }
    actors.append(x)
    order.insert(x.id, at: 0)
    selection = x.id
  }

  /// Back to a fresh scene with one zombie.
  func reset() {
    actors = []; props = []; order = []; texts = []; spans = [:]
    settings = StageSettings()
    size = 512; frameSize = 1024; fps = 15; autoLength = true; seconds = 2; limitSize = true
    status = nil
    playing = true
    addActor(.maleZombie, randomOutfit: true)
  }

  // MARK: layers

  func layerName(_ id: UUID) -> String? {
    actors.first { $0.id == id }?.name ?? props.first { $0.id == id }?.name
  }

  func moveLayers(from: IndexSet, to: Int) { order.move(fromOffsets: from, toOffset: to) }

  func bringToFront(_ id: UUID) { order.removeAll { $0 == id }; order.insert(id, at: 0) }
  func sendToBack(_ id: UUID) { order.removeAll { $0 == id }; order.append(id) }
  func step(_ id: UUID, by d: Int) {
    guard let i = order.firstIndex(of: id) else { return }
    let j = min(max(i + d, 0), order.count - 1)
    order.swapAt(i, j)
  }

  func setKind(_ x: inout Actor, _ kind: ActorKind, _ a: GameAssets) {
    x.kind = kind
    x.name = kind.label
    switch kind {
    case .man:
      x.skin = a.maleSkins.randomElement() ?? ""
      x.hair = ["CrewCut", "Short", "Fresh"].first { n in a.maleHair.contains { $0.name == n } } ?? a.maleHair.first?.name ?? "Bald"
      x.clip = clip(a, "Bob", ["Bob_Idle", "Bob_Walk"])
    case .woman:
      x.skin = a.femaleSkins.randomElement() ?? ""
      x.hair = ["Bob", "Long", "Ponytail"].first { n in a.femaleHair.contains { $0.name == n } } ?? a.femaleHair.first?.name ?? "Bald"
      x.clip = clip(a, "Bob", ["Bob_Idle", "Bob_Walk"])
    case .maleZombie, .femaleZombie:
      let skins = kind == .maleZombie ? a.maleZombieSkins : a.femaleZombieSkins
      x.skin = skins.randomElement() ?? ""
      let hair = kind == .maleZombie ? a.maleHair : a.femaleHair
      x.hair = hair.randomElement()?.name ?? "Bald"
      x.clip = clip(a, "Zombie", ["Zombie_Walk", "Zombie_Walk2"])
    case .animal:
      if let s = a.species.first { setSpecies(&x, s, a) }
    }
    if !kind.human { x.clothes = [] }
    if kind.female { x.beard = "None" }
  }

  func setSpecies(_ x: inout Actor, _ s: Species, _ a: GameAssets) {
    x.name = s.name
    x.body = s.bodies.first ?? ""
    x.skin = s.skins.first ?? ""
    let clips = a.clips(for: s.name)
    x.clip = (clips.first { $0.name.lowercased().contains("walk") } ?? clips.first { $0.name.lowercased().contains("idle") } ?? clips.first)?.id ?? ""
  }

  private func clip(_ a: GameAssets, _ group: String, _ names: [String]) -> String {
    let c = a.clips(for: group)
    return (names.lazy.compactMap { n in c.first { $0.name == n } }.first ?? c.first)?.id ?? ""
  }

  func outfits(female: Bool) -> [Outfit] { assets?.outfits.filter { $0.female == female } ?? [] }

  func randomOutfitName(for x: Actor) -> String {
    outfits(female: x.kind.female).filter { !$0.name.lowercased().contains("test") }.randomElement()?.name ?? ""
  }

  func outfitItems(_ name: String, female: Bool, random: Bool) -> [WornItem] {
    guard let a = assets, let o = a.outfits.first(where: { $0.name == name && $0.female == female }) else { return [] }
    var out: [WornItem] = []
    for e in o.entries {
      if random ? Double.random(in: 0..<1) > e.probability : e.probability < 0.5 { continue }
      let guid = random ? ([e.guid] + e.alternatives).randomElement()! : e.guid
      guard let item = a.clothingByGUID[guid] else { continue }
      out.append(WornItem(item: item.name, texture: random ? Int.random(in: 0..<max(item.textures.count, 1)) : 0,
                          tint: item.allowTint && random ? RGB(.init(hue: .random(in: 0...1), saturation: 0.5, brightness: 0.8, alpha: 1)) : nil))
    }
    return out
  }

  func duplicate(_ id: UUID) {
    if var a = actors.first(where: { $0.id == id }) {
      a.id = UUID(); a.x += 0.5; a.z += 0.3; a.offset += 0.17
      spans[a.id] = spans[id]
      actors.append(a); order.insert(a.id, at: order.firstIndex(of: id) ?? 0); selection = a.id
    } else if var p = props.first(where: { $0.id == id }) {
      p.id = UUID(); p.x += 0.4
      spans[p.id] = spans[id]
      props.append(p); order.insert(p.id, at: order.firstIndex(of: id) ?? 0); selection = p.id
    } else if var t = texts.first(where: { $0.id == id }) {
      t.id = UUID(); t.y = min(1, t.y + 0.12)
      spans[t.id] = spans[id]
      texts.append(t); selection = t.id
    }
  }

  func remove(_ id: UUID) {
    actors.removeAll { $0.id == id }
    props.removeAll { $0.id == id }
    order.removeAll { $0 == id }
    texts.removeAll { $0.id == id }
    spans[id] = nil
    if selection == id { selection = order.first }
  }

  func move(_ id: UUID, x: Double, z: Double) {
    if let i = actors.firstIndex(where: { $0.id == id }) { actors[i].x = x; actors[i].z = z }
    if let i = props.firstIndex(where: { $0.id == id }) { props[i].x = x; props[i].z = z }
  }

  // MARK: props

  func addGameProp(_ name: String) {
    var p = Prop(name: name, source: .game(name))
    p.x = Double.random(in: -0.8...0.8); p.z = Double.random(in: -0.8...0.8)
    props.append(p); order.insert(p.id, at: 0); selection = p.id
  }

  func choosePhoto() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.image]
    panel.message = "Choose a photo for the background. It's cropped to a square from the centre."
    if panel.runModal() == .OK, let url = panel.url { settings.photo = url }
  }

  func addFiles() {
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = true
    panel.allowedContentTypes = [.png, .jpeg, .gif, .tiff, .heic, .webP, .usdz, .threeDContent, .item]
    panel.message = "Choose pictures (PNG, JPG, GIF…) or 3D models (.obj, .usdz, .dae, .scn, or Project Zomboid .X)"
    guard panel.runModal() == .OK else { return }
    for url in panel.urls {
      let ext = url.pathExtension.lowercased()
      let isModel = ["obj", "usdz", "usd", "usda", "usdc", "dae", "scn", "abc", "ply", "stl", "x"].contains(ext)
      var p = Prop(name: url.deletingPathExtension().lastPathComponent, source: isModel ? .file(url) : .image(url))
      if !isModel { p.billboard = true; p.facing = settings.effectiveYaw; p.castsShadow = false }
      p.x = Double.random(in: -0.8...0.8); p.z = Double.random(in: -0.8...0.8)
      props.append(p); order.insert(p.id, at: 0); selection = p.id
    }
  }

  // MARK: export

  func render(to url: URL) throws -> GifStage.ExportResult {
    try stage.exportGIF(to: url, size: size, fps: fps, seconds: exportSeconds, maxBytes: limitSize ? 1_000_000 : nil) { _ in }
  }

  func saveGIF() {
    let panel = NSSavePanel()
    panel.allowedContentTypes = [.gif]
    panel.nameFieldStringValue = "preview.gif"
    guard panel.runModal() == .OK, let url = panel.url else { return }
    export { try self.render(to: url) } done: { r in "Saved \(url.lastPathComponent): " + Self.describe(r) }
  }

  func setPreview(store: Store, item: ItemState) {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("zwm-preview-\(UUID().uuidString).gif")
    export { try self.render(to: url) } done: { r in
      store.choosePreview(item, from: url, steamRules: true)
      return "Set as the preview for \(item.project.page.title.isEmpty ? item.project.id : item.project.page.title): " + Self.describe(r)
    }
  }

  /// Saves the frame now showing as the project's preview.png (512) and each mod's poster.png (256).
  func setStill(store: Store, item: ItemState) {
    guard let preview = stage.frame(size: 512), let poster = stage.frame(size: 256) else { status = "Couldn't render the frame."; return }
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("zwm-still-\(UUID().uuidString).png")
    do {
      try Self.png(preview, to: url)
      store.choosePreview(item, from: url, steamRules: false)
      let n = try store.writePosters(item, Self.pngData(poster))
      status = "Set this frame as preview.png and as poster.png in \(n) mod folder\(n == 1 ? "" : "s")."
    } catch { status = "Saving the frame failed: \(error.localizedDescription)" }
  }

  static func pngData(_ cg: CGImage) throws -> Data {
    guard let d = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else {
      throw NSError(domain: "PNG", code: 1, userInfo: [NSLocalizedDescriptionKey: "Could not make the PNG."])
    }
    return d
  }
  static func png(_ cg: CGImage, to url: URL) throws { try pngData(cg).write(to: url, options: .atomic) }

  func saveStill() {
    let panel = NSSavePanel()
    panel.allowedContentTypes = [.png]
    panel.nameFieldStringValue = "frame.png"
    guard panel.runModal() == .OK, let url = panel.url, let cg = stage.frame(size: frameSize) else { return }
    do { try Self.png(cg, to: url); status = "Saved \(url.lastPathComponent)." } catch { status = "Saving failed: \(error.localizedDescription)" }
  }

  private func export(_ work: @escaping () throws -> GifStage.ExportResult, done: @escaping (GifStage.ExportResult) -> String) {
    busy = true
    status = "Rendering…"
    DispatchQueue.main.async {
      defer { self.busy = false }
      do { self.status = done(try work()) } catch { self.status = "Export failed: \(error.localizedDescription)" }
    }
  }

  static func describe(_ r: GifStage.ExportResult) -> String {
    let kb = Double(r.bytes) / 1024
    return String(format: "%.0f KB, %d×%d, %d frames at %d fps", kb, r.size, r.size, r.frames, r.fps)
      + (r.bytes > 1_000_000 ? ". Over Steam's 1 MB limit." : "")
  }
}

// MARK: tab

struct GifMakerView: View {
  @ObservedObject var maker: GifMaker
  @ObservedObject var item: ItemState

  var body: some View {
    Group {
      if let a = maker.assets {
        VStack(spacing: 0) {
          GeometryReader { g in
            // A split view won't make its panes narrower than it likes, so a narrow window gets fixed ones.
            if g.size.width >= 1150 {
              HSplitView {
                SceneSidebar(maker: maker, assets: a).frame(minWidth: 230, idealWidth: 260, maxWidth: 340)
                stage.frame(minWidth: 320)
                Inspector(maker: maker, assets: a).frame(minWidth: 290, idealWidth: 320, maxWidth: 420)
              }
            } else {
              HStack(spacing: 0) {
                SceneSidebar(maker: maker, assets: a).frame(width: max(220, g.size.width * 0.26))
                Divider()
                stage
                Divider()
                Inspector(maker: maker, assets: a).frame(width: max(270, g.size.width * 0.3))
              }
            }
          }
          Divider()
          if !maker.timelinePoppedOut {
            TimelinePanel(maker: maker)
            Divider()
          }
          ExportBar(maker: maker, item: item)
        }
      } else if let e = maker.loadError {
        Text(e).foregroundStyle(.secondary).padding()
      } else {
        ProgressView("Reading characters, clothes and animations from Project Zomboid…").padding()
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .onAppear { maker.load() }
  }

  var stage: some View {
    StageView(maker: maker)
      .overlay(TextOverlayPreview(maker: maker))
      .aspectRatio(1, contentMode: .fit)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(Color.black.opacity(0.85))
  }
}

// MARK: viewport

final class StageSCNView: SCNView {
  var onPick: ((UUID?) -> Void)?
  var onDrag: ((UUID, Double, Double) -> Void)?
  var onZoom: ((Double) -> Void)?
  var position: ((UUID) -> (Double, Double)?)?
  private var dragging: UUID?
  private var grab = (0.0, 0.0)
  private var occlusion: NSObjectProtocol?

  /// Draw only while the window can be seen; the app keeps running after it closes.
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    occlusion.map(NotificationCenter.default.removeObserver)
    occlusion = window.map { w in
      NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: w, queue: .main) { [weak self] _ in
        let visible = w.occlusionState.contains(.visible)
        self?.rendersContinuously = visible
        self?.isPlaying = visible
      }
    }
  }

  private func id(at p: CGPoint) -> UUID? {
    for hit in hitTest(p, options: [.searchMode: SCNHitTestSearchMode.all.rawValue, .ignoreHiddenNodes: true]) {
      var n: SCNNode? = hit.node
      while let x = n {
        if let name = x.name, let colon = name.firstIndex(of: ":"), let id = UUID(uuidString: String(name[name.index(after: colon)...])) { return id }
        n = x.parent
      }
    }
    return nil
  }

  private func groundPoint(_ p: CGPoint) -> (Double, Double)? {
    let a = unprojectPoint(SCNVector3(p.x, p.y, 0)), b = unprojectPoint(SCNVector3(p.x, p.y, 1))
    guard abs(a.y - b.y) > 1e-6 else { return nil }
    let t = a.y / (a.y - b.y)
    return (Double(a.x + (b.x - a.x) * t), Double(a.z + (b.z - a.z) * t))
  }

  override func mouseDown(with e: NSEvent) {
    let p = convert(e.locationInWindow, from: nil)
    dragging = id(at: p)
    onPick?(dragging)
    if let d = dragging, let g = groundPoint(p), let at = position?(d) { grab = (g.0 - at.0, g.1 - at.1) }
  }

  override func mouseDragged(with e: NSEvent) {
    guard let d = dragging, let g = groundPoint(convert(e.locationInWindow, from: nil)) else { return }
    onDrag?(d, g.0 - grab.0, g.1 - grab.1)
  }

  override func mouseUp(with e: NSEvent) { dragging = nil }
  override func scrollWheel(with e: NSEvent) { onZoom?(Double(e.scrollingDeltaY)) }
}

struct StageView: NSViewRepresentable {
  @ObservedObject var maker: GifMaker

  func makeNSView(context: Context) -> StageSCNView {
    let v = StageSCNView()
    v.scene = maker.stage.scene
    v.pointOfView = maker.stage.camera
    v.delegate = maker.stage
    v.isPlaying = true
    v.rendersContinuously = true
    v.antialiasingMode = .multisampling4X
    v.onPick = { id in maker.selection = id ?? maker.selection }
    v.onDrag = { id, x, z in maker.move(id, x: x, z: z) }
    v.onZoom = { d in maker.settings.zoom = min(8, max(0.3, maker.settings.zoom * (1 - d * 0.01))) }
    v.position = { id in
      if let a = maker.actors.first(where: { $0.id == id }) { return (a.x, a.z) }
      if let p = maker.props.first(where: { $0.id == id }) { return (p.x, p.z) }
      return nil
    }
    return v
  }

  func updateNSView(_ v: StageSCNView, context: Context) {}
}

// MARK: export bar

struct ExportBar: View {
  @ObservedObject var maker: GifMaker
  @ObservedObject var item: ItemState
  @EnvironmentObject var store: Store

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Picker("Size", selection: $maker.size) { ForEach([192, 256, 384, 512, 768, 1024], id: \.self) { Text("\($0) px").tag($0) } }
          .fixedSize()
          .help("GIF size. Large GIFs often go over Steam's 1 MB limit; with Keep under 1 MB on, the frame rate and then the size are lowered to fit.")
        Picker("Frame rate", selection: $maker.fps) { ForEach([8, 10, 12, 15, 20, 24, 30], id: \.self) { Text("\($0) fps").tag($0) } }
          .fixedSize()
        Spacer()
      }
      ViewThatFits(in: .horizontal) {
        HStack { limitToggle; Spacer(); saveButtons; useButtons }
        VStack(alignment: .leading, spacing: 8) {
          HStack { limitToggle; Spacer(); saveButtons }
          HStack { Spacer(); useButtons }
        }
      }
      if let s = maker.status { Text(s).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
    }
    .padding(10)
  }

  var limitToggle: some View { Toggle("Keep under 1 MB (Steam's limit)", isOn: $maker.limitSize).fixedSize() }

  @ViewBuilder var saveButtons: some View {
        if maker.busy { ProgressView().controlSize(.small) }
        Picker("Frame", selection: $maker.frameSize) { ForEach([512, 768, 1024, 2048], id: \.self) { Text("\($0) px").tag($0) } }
          .fixedSize()
          .help("Size of the PNG that Save Frame… makes")
        Button("Save Frame…") { maker.saveStill() }.disabled(maker.busy)
          .help("Save the frame now showing as a PNG. Pause first to pick it.")
        Button("Save GIF…") { maker.saveGIF() }.disabled(maker.busy)
  }

  var useButtons: some View {
        Group {
          Button("Use Frame as Preview and Poster") { maker.setStill(store: store, item: item) }
            .help("Pause on the frame you want. Saves it as preview.png (512×512) and as poster.png (256×256) in each mod folder, with poster=poster.png in mod.info.")
          Button("Use GIF as Preview") { maker.setPreview(store: store, item: item) }
            .buttonStyle(.borderedProminent)
            .help("Make this GIF the preview for \(item.project.page.title.isEmpty ? item.project.id : item.project.page.title)")
        }
        .disabled(maker.busy || item.busy != nil)
  }
}

// MARK: sidebar: things in the scene + scene settings

struct SceneSidebar: View {
  @ObservedObject var maker: GifMaker
  let assets: GameAssets
  @State private var pickingProp = false
  @State private var confirmReset = false

  var body: some View {
    VStack(spacing: 0) {
      List(selection: $maker.selection) {
        Section {
          ForEach(maker.order, id: \.self) { id in
            if let name = maker.layerName(id) {
              Label(name, systemImage: icon(id)).tag(id)
                .contextMenu {
                  Button("Bring to Front") { maker.bringToFront(id) }
                  Button("Bring Forward") { maker.step(id, by: -1) }
                  Button("Send Backward") { maker.step(id, by: 1) }
                  Button("Send to Back") { maker.sendToBack(id) }
                  Divider()
                  Button("Duplicate") { maker.duplicate(id) }
                  Button("Delete") { maker.remove(id) }
                }
            }
          }
          .onMove(perform: maker.moveLayers)
          Label(maker.settings.setting.map { "Background: \($0.label.lowercased())" }
                ?? (maker.settings.photo != nil ? "Background: photo" : "Background: \(maker.settings.ground.label.lowercased())"),
                systemImage: "photo.on.rectangle")
            .foregroundStyle(.secondary)
            .contextMenu {
              if maker.settings.photo != nil { Button("Remove Photo") { maker.settings.photo = nil } }
            }
            .selectionDisabled()
        } header: {
          Text("Layers (front at the top, drag to reorder)")
        }
      }
      .onDeleteCommand { if let s = maker.selection { maker.remove(s) } }
      HStack {
        Menu {
          ForEach(ActorKind.allCases) { k in Button(k.label) { maker.addActor(k, randomOutfit: k.zombie) } }
        } label: { Label("Character", systemImage: "plus") }
        Menu {
          Button("Game Item…") { pickingProp = true }
          Button("Picture or 3D Model File…") { maker.addFiles() }
        } label: { Label("Prop", systemImage: "plus") }
        Spacer()
        Button { confirmReset = true } label: { Label("Reset", systemImage: "arrow.counterclockwise") }
          .help("Start over with a fresh scene")
      }
      .menuStyle(.borderlessButton)
      .padding(8)
      .confirmationDialog("Start over?", isPresented: $confirmReset) {
        Button("Reset Scene", role: .destructive) { maker.reset() }
      } message: {
        Text("Removes every character and prop and puts the camera, background, light and export settings back to their defaults.")
      }
      .popover(isPresented: $pickingProp) {
        SearchList(items: assets.props, prompt: "Search \(assets.props.count) game items") { maker.addGameProp($0); pickingProp = false }
      }
      Divider()
      SceneSettingsForm(maker: maker, settings: $maker.settings)
    }
  }

  func icon(_ id: UUID) -> String {
    if let a = maker.actors.first(where: { $0.id == id }) {
      return a.kind == .animal ? "pawprint" : (a.kind.zombie ? "figure.walk.motion" : "figure.stand")
    }
    return maker.props.first { $0.id == id }?.isImage == true ? "photo" : "cube"
  }
}

/// The text overlays as they will look, over the live stage.
struct TextOverlayPreview: View {
  @ObservedObject var maker: GifMaker
  var body: some View {
    GeometryReader { g in
      // Only text that comes in or goes out needs to be checked again and again.
      TimelineView(.animation(minimumInterval: 1 / 30, paused: !maker.texts.contains { maker.spans[$0.id] != nil })) { _ in
        ZStack { words(g, maker.texts.filter { !$0.text.isEmpty && maker.span($0.id).shows(at: maker.stage.now, in: maker.exportSeconds) }) }
          .frame(width: g.size.width, height: g.size.height)
      }
    }
    .allowsHitTesting(false)
  }

  func words(_ g: GeometryProxy, _ texts: [TextOverlay]) -> some View {
      ForEach(texts) { t in
        Text(t.text)
          .font(.system(size: max(4, g.size.height * t.size) / 1.2, weight: t.bold ? .heavy : .regular))
          .foregroundStyle(Color(nsColor: t.color.ns))
          .shadow(color: t.outline ? .black : .clear, radius: 0, x: 1, y: 1)
          .shadow(color: t.outline ? .black : .clear, radius: 0, x: -1, y: -1)
          .fixedSize()
          .position(x: g.size.width * t.x, y: g.size.height * t.y)
      }
  }
}

struct TextOverlaySection: View {
  @ObservedObject var maker: GifMaker
  var body: some View {
    Section("Text") {
      ForEach($maker.texts) { $t in
        TextField("Text", text: $t.text)
        HStack { Text("Across"); Slider(value: $t.x, in: 0...1) }
        HStack { Text("Down"); Slider(value: $t.y, in: 0...1) }
        HStack { Text("Size"); Slider(value: $t.size, in: 0.03...0.3) }
        HStack {
          ColorPicker("Colour", selection: Binding(get: { Color(nsColor: t.color.ns) }, set: { t.color = RGB(NSColor($0)) }), supportsOpacity: false)
          Toggle("Bold", isOn: $t.bold)
          Toggle("Outline", isOn: $t.outline)
          Button(role: .destructive) { maker.remove(t.id) } label: { Image(systemName: "trash") }
        }
      }
      Button { maker.texts.append(TextOverlay()) } label: { Label("Add Text", systemImage: "textformat") }
    }
  }
}

struct SceneSettingsForm: View {
  @ObservedObject var maker: GifMaker
  @Binding var settings: StageSettings

  var body: some View {
    Form {
      TextOverlaySection(maker: maker)
      Section("Camera") {
        Group {
          HStack {
            Text("Angle")
            ForEach([45.0, 135, 225, 315], id: \.self) { a in
              Button("\(Int(a))°") { settings.cameraYaw = a }.controlSize(.small)
            }
          }
          Slider(value: $settings.cameraYaw, in: 0...360) { Text("Turn") }
          Slider(value: $settings.elevation, in: 5...89) { Text("Tilt") }
        }
        .disabled(settings.setting != nil)
        if settings.setting != nil {
          Text("Settings use the game's own camera angle, so Turn and Tilt are fixed.").font(.caption).foregroundStyle(.secondary)
        }
        Slider(value: $settings.zoom, in: 0.3...8) { Text("Zoom") }
        Slider(value: $settings.lookHeight, in: 0...2) { Text("Height") }
      }
      Section("Background") {
        Picker("Show", selection: Binding(get: { settings.setting != nil ? 2 : (settings.photo != nil ? 1 : 0) }, set: { mode in
          switch mode {
          case 1: settings.setting = nil; maker.choosePhoto()
          case 2: settings.photo = nil; settings.setting = settings.setting ?? .suburb
          default: settings.photo = nil; settings.setting = nil
          }
        })) {
          Text("Ground").tag(0)
          Text("Photo").tag(1)
          Text("Setting").tag(2)
        }
        .pickerStyle(.segmented)
        if let setting = settings.setting {
          Picker("Setting", selection: Binding(get: { setting }, set: { settings.setting = $0 })) {
            ForEach(Setting.allCases) { Text($0.label).tag($0) }
          }
          HStack {
            Text("Built from Project Zomboid's tiles").font(.caption).foregroundStyle(.secondary)
            Spacer()
            Button("Shuffle") { settings.settingSeed = Int.random(in: 1...999_999) }
              .help("Lay the setting out again: different buildings, trees and street furniture")
          }
          Toggle("Shadows on the setting", isOn: $settings.photoShadows)
        } else if let photo = settings.photo {
          LabeledContent("Photo") {
            Button(photo.lastPathComponent) { maker.choosePhoto() }.lineLimit(1).truncationMode(.middle)
          }
          Button(role: .destructive) { settings.photo = nil } label: { Label("Remove Photo", systemImage: "xmark.circle") }
          Toggle("Shadows on the photo", isOn: $settings.photoShadows)
        } else {
          Picker("Ground", selection: $settings.ground) { ForEach(Ground.allCases) { Text($0.label).tag($0) } }
        }
      }
      Section("Light") {
        Picker("Light", selection: $settings.lighting) { ForEach(Lighting.allCases) { Text($0.label).tag($0) } }
        Slider(value: $settings.sunAngle, in: 0...360) { Text("Sun") }
        Toggle("Shadows", isOn: $settings.shadows)
        HStack {
          Toggle("Custom sky", isOn: Binding(get: { settings.background != nil },
                                             set: { settings.background = $0 ? settings.lighting.sky : nil }))
          if settings.background != nil {
            ColorPicker("", selection: Binding(get: { Color(nsColor: settings.background!.ns) },
                                               set: { settings.background = RGB(NSColor($0)) }), supportsOpacity: false)
          }
        }
      }
    }
    .formStyle(.grouped)
    .controlSize(.small)
  }
}

// MARK: inspector

struct Inspector: View {
  @ObservedObject var maker: GifMaker
  let assets: GameAssets

  var body: some View {
    if let id = maker.selection, let i = maker.actors.firstIndex(where: { $0.id == id }) {
      ActorInspector(maker: maker, assets: assets, actor: $maker.actors[i])
    } else if let id = maker.selection, let i = maker.props.firstIndex(where: { $0.id == id }) {
      PropInspector(maker: maker, prop: $maker.props[i])
    } else if let id = maker.selection, maker.texts.contains(where: { $0.id == id }) {
      Text("Change this text in the Text section on the left.").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
    } else {
      Text("Select a character or prop.\nDrag things in the preview to move them; scroll to zoom.")
        .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }
}

struct ActorInspector: View {
  @ObservedObject var maker: GifMaker
  let assets: GameAssets
  @Binding var actor: Actor
  @State private var picking: Pick?

  enum Pick: String, Identifiable { case clip, outfit, clothing, hair; var id: String { rawValue } }

  var clipGroups: [String] { actor.kind.human ? assets.humanClipSets : [actor.name] }
  var currentGroup: String { String(actor.clip.split(separator: "/").first ?? "") }
  var hairStyles: [HairStyle] { actor.kind.female ? assets.femaleHair : assets.maleHair }
  var skins: [String] {
    switch actor.kind {
    case .man: return assets.maleSkins + assets.maleZombieSkins
    case .woman: return assets.femaleSkins + assets.femaleZombieSkins
    case .maleZombie: return assets.maleZombieSkins + assets.maleSkins
    case .femaleZombie: return assets.femaleZombieSkins + assets.femaleSkins
    case .animal: return assets.species.first { $0.name == actor.name }?.skins ?? []
    }
  }

  var body: some View {
    Form {
      Section {
        TextField("Name", text: $actor.name)
        Picker("Type", selection: Binding(get: { actor.kind }, set: { k in var a = actor; maker.setKind(&a, k, assets); actor = a })) {
          ForEach(ActorKind.allCases) { Text($0.label).tag($0) }
        }
        if actor.kind == .animal {
          Picker("Animal", selection: Binding(get: { actor.name }, set: { n in
            if let s = assets.species.first(where: { $0.name == n }) { var a = actor; maker.setSpecies(&a, s, assets); actor = a }
          })) { ForEach(assets.species) { Text($0.name).tag($0.name) } }
          Picker("Body", selection: $actor.body) {
            ForEach(assets.species.first { $0.name == actor.name }?.bodies ?? [], id: \.self) { Text(Self.short($0)).tag($0) }
          }
        }
        Picker("Skin", selection: $actor.skin) { ForEach(skins, id: \.self) { Text(Self.short($0)).tag($0) } }
      }

      if actor.kind.human {
        Section("Hair") {
          LabeledContent("Style") { Button(actor.hair) { picking = .hair } }
          ColorPicker("Colour", selection: Binding(get: { Color(nsColor: actor.hairColor.ns) }, set: { actor.hairColor = RGB(NSColor($0)) }),
                      supportsOpacity: false)
          if !actor.kind.female {
            Picker("Beard", selection: $actor.beard) { ForEach(assets.beards) { Text($0.name).tag($0.name) } }
          }
        }
        Section("Clothes") {
          HStack {
            Button("Outfit…") { picking = .outfit }
            Button("Random") { actor.clothes = maker.outfitItems(maker.randomOutfitName(for: actor), female: actor.kind.female, random: true) }
            Button("Add Item…") { picking = .clothing }
            Spacer()
            Button("Clear") { actor.clothes = [] }.disabled(actor.clothes.isEmpty)
          }
          ForEach($actor.clothes) { $w in WornRow(worn: $w, item: assets.clothing.first { $0.name == w.item }) { actor.clothes.removeAll { $0.id == w.id } } }
        }
      }

      Section("Animation") {
        Picker("Set", selection: Binding(get: { currentGroup }, set: { g in actor.clip = assets.clips(for: g).first?.id ?? "" })) {
          ForEach(clipGroups, id: \.self) { g in Text(g == "Bob" ? "Player" : g).tag(g) }
        }
        LabeledContent("Animation") {
          Button(String(actor.clip.split(separator: "/").last ?? "None")) { picking = .clip }
        }
        HStack {
          Button { step(-1) } label: { Image(systemName: "chevron.left") }
          Button { step(1) } label: { Image(systemName: "chevron.right") }
          Text("\(assets.clips(for: currentGroup).count) in this set").font(.caption).foregroundStyle(.secondary)
        }
        Slider(value: $actor.speed, in: 0.1...3) { Text("Speed") }
        Slider(value: $actor.offset, in: 0...3) { Text("Start at") }
        Toggle("Stay in place", isOn: $actor.inPlace)
      }

      Section("Placement") {
        Slider(value: $actor.x, in: -4...4) { Text("Left / right") }
        Slider(value: $actor.z, in: -4...4) { Text("Back / front") }
        Slider(value: $actor.facing, in: 0...360) { Text("Facing") }
        Slider(value: $actor.scale, in: 0.25...3) { Text("Scale") }
        HStack {
          Button("Face Camera") { actor.facing = (maker.settings.effectiveYaw + 180).truncatingRemainder(dividingBy: 360) }
          Spacer()
          Button("Duplicate") { maker.duplicate(actor.id) }
          Button("Delete", role: .destructive) { maker.remove(actor.id) }
        }
      }
    }
    .formStyle(.grouped)
    .controlSize(.small)
    .popover(item: $picking) { p in
      switch p {
      case .clip:
        SearchList(items: assets.clips(for: currentGroup).map(\.name), prompt: "Search animations") { n in
          actor.clip = currentGroup + "/" + n; picking = nil
        }
      case .outfit:
        SearchList(items: maker.outfits(female: actor.kind.female).map(\.name), prompt: "Search outfits") { n in
          actor.clothes = maker.outfitItems(n, female: actor.kind.female, random: false); picking = nil
        }
      case .clothing:
        SearchList(items: assets.clothing.map(\.name), prompt: "Search \(assets.clothing.count) clothing items") { n in
          actor.clothes.append(WornItem(item: n)); picking = nil
        }
      case .hair:
        SearchList(items: hairStyles.map(\.name), prompt: "Search hair styles") { n in actor.hair = n; picking = nil }
      }
    }
  }

  func step(_ d: Int) {
    let c = assets.clips(for: currentGroup)
    guard !c.isEmpty else { return }
    let i = c.firstIndex { $0.id == actor.clip } ?? 0
    actor.clip = c[(i + d + c.count) % c.count].id
  }

  static func short(_ path: String) -> String {
    URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
  }
}

struct WornRow: View {
  @Binding var worn: WornItem
  let item: ClothingItem?
  let remove: () -> Void

  var body: some View {
    HStack {
      Text(worn.item).lineLimit(1).truncationMode(.middle)
      Spacer()
      if let item, item.textures.count > 1 {
        Picker("", selection: $worn.texture) {
          ForEach(item.textures.indices, id: \.self) { i in Text(ActorInspector.short(item.textures[i].replacingOccurrences(of: "\\", with: "/"))).tag(i) }
        }
        .labelsHidden().frame(maxWidth: 110)
      }
      Toggle("", isOn: Binding(get: { worn.tint != nil }, set: { worn.tint = $0 ? RGB(0.8, 0.2, 0.2) : nil }))
        .labelsHidden().help("Tint this item")
      if worn.tint != nil {
        ColorPicker("", selection: Binding(get: { Color(nsColor: worn.tint!.ns) }, set: { worn.tint = RGB(NSColor($0)) }), supportsOpacity: false)
          .labelsHidden()
      }
      Button(action: remove) { Image(systemName: "xmark.circle.fill") }.buttonStyle(.borderless).foregroundStyle(.secondary)
    }
  }
}

struct PropInspector: View {
  @ObservedObject var maker: GifMaker
  @Binding var prop: Prop

  var body: some View {
    Form {
      Section { TextField("Name", text: $prop.name) }
      Section("Placement") {
        Slider(value: $prop.x, in: -4...4) { Text("Left / right") }
        Slider(value: $prop.z, in: -4...4) { Text("Back / front") }
        Slider(value: $prop.y, in: -1...3) { Text("Height") }
        Slider(value: $prop.facing, in: 0...360) { Text("Turn") }
        Slider(value: $prop.tilt, in: -180...180) { Text("Tilt") }
        HStack {
          Slider(value: Binding(get: { log10(prop.scale) }, set: { prop.scale = pow(10, $0) }), in: -2...2) { Text("Scale") }
          Text(String(format: "%.2f×", prop.scale)).monospacedDigit().frame(width: 52, alignment: .trailing)
        }
        if prop.isImage {
          Slider(value: $prop.size, in: 0.1...4) { Text("Picture size") }
          Toggle("Always face the camera", isOn: $prop.billboard)
        }
        Toggle("Casts a shadow", isOn: $prop.castsShadow)
        HStack {
          Button("Lay Flat") { prop.tilt = prop.tilt == 90 ? 0 : 90 }
          Spacer()
          Button("Duplicate") { maker.duplicate(prop.id) }
          Button("Delete", role: .destructive) { maker.remove(prop.id) }
        }
      }
    }
    .formStyle(.grouped)
    .controlSize(.small)
  }
}

/// A searchable list for picking from hundreds of names.
struct SearchList: View {
  let items: [String]
  let prompt: String
  let pick: (String) -> Void
  @State private var query = ""

  var shown: [String] {
    let words = query.lowercased().split(separator: " ")
    return words.isEmpty ? items : items.filter { n in let l = n.lowercased(); return words.allSatisfy { l.contains($0) } }
  }

  var body: some View {
    VStack(spacing: 6) {
      TextField(prompt, text: $query).textFieldStyle(.roundedBorder)
      List(shown, id: \.self) { n in
        Button(n) { pick(n) }.buttonStyle(.plain).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
      }
      Text("\(shown.count) of \(items.count)").font(.caption).foregroundStyle(.secondary)
    }
    .padding(10)
    .frame(width: 340, height: 460)
  }
}
