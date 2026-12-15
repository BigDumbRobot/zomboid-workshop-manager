// The GIF Maker's timeline: one lane per layer, showing when it's in the GIF.
// It sits under the preview, or in its own window when popped out.

import SwiftUI

/// When a layer shows, in seconds. A nil end means until the GIF ends, so the
/// layer follows when the GIF is made longer.
struct Span: Hashable {
  var start = 0.0
  var end: Double?
  static let whole = Span()
  static let shortest = 0.1

  /// The real times in a GIF this long. What's stored isn't changed, so a trim
  /// comes back when a shortened GIF is made longer again.
  func times(in length: Double) -> (start: Double, end: Double) {
    let s = min(max(0, start), max(0, length - Self.shortest))
    return (s, min(max(end ?? length, s + Self.shortest), length))
  }

  func shows(at t: Double, in length: Double) -> Bool {
    let r = times(in: length)
    return t >= r.start - 1e-6 && (t < r.end - 1e-6 || r.end >= length - 1e-6)
  }

  private static func make(_ s: Double, _ e: Double, _ length: Double) -> Span {
    Span(start: s < 0.001 ? 0 : s, end: e > length - 0.001 ? nil : e)
  }
  func startingAt(_ t: Double, in length: Double) -> Span {
    let e = times(in: length).end
    return Self.make(min(max(0, t), e - Self.shortest), e, length)
  }
  func endingAt(_ t: Double, in length: Double) -> Span {
    let s = times(in: length).start
    return Self.make(s, max(min(length, t), s + Self.shortest), length)
  }
  func moved(to t: Double, in length: Double) -> Span {
    let r = times(in: length), d = r.end - r.start
    let s = min(max(0, t), length - d)
    return Self.make(s, s + d, length)
  }
}

extension GifMaker {
  static let longest = 10.0

  /// Every lane, front first. Text is always drawn on top.
  var lanes: [UUID] { texts.reversed().map(\.id) + order }

  func span(_ id: UUID) -> Span { spans[id] ?? .whole }
  func setSpan(_ id: UUID, _ s: Span) { spans[id] = s == .whole ? nil : s }

  /// Choosing a length ends "Match animation".
  func setLength(_ t: Double) {
    seconds = min(Self.longest, max(0.5, (t * 10).rounded() / 10))
    autoLength = false
  }

  /// The nearest of the GIF's ends and the other lanes' edges if it's within `reach`, or a tidy 0.05 s step.
  func snap(_ t: Double, except id: UUID, reach: Double) -> Double {
    let length = exportSeconds
    let edges = [0, length] + lanes.filter { $0 != id }.flatMap { l -> [Double] in let r = span(l).times(in: length); return [r.start, r.end] }
    if let e = edges.min(by: { abs($0 - t) < abs($1 - t) }), abs(e - t) <= reach { return e }
    return (t * 20).rounded() / 20
  }
}

struct TimelinePanel: View {
  @ObservedObject var maker: GifMaker
  var poppedOut = false
  @Environment(\.openWindow) private var openWindow
  @Environment(\.dismissWindow) private var dismissWindow
  /// The span when a drag began.
  @State private var origin: Span?
  @State private var scrubbing = false

  private let labelWidth: CGFloat = 150, laneHeight: CGFloat = 24, edge: CGFloat = 10
  var length: Double { maker.exportSeconds }

  var body: some View {
    VStack(spacing: 0) {
      header.padding(.horizontal, 10).padding(.vertical, 6)
      Divider()
      GeometryReader { g in
        let width = max(50, g.size.width - labelWidth - edge * 2)
        VStack(spacing: 0) {
          HStack(spacing: 0) {
            Text("Drag edges to trim").font(.caption2).foregroundStyle(.tertiary).lineLimit(1)
              .frame(width: labelWidth - 10, alignment: .leading).padding(.leading, 10)
              .help("Drag an edge to trim a layer, or the middle to move it. Characters start their animation when they come in. Right-click a lane for more.")
            ruler(width).padding(.horizontal, edge)
          }
          .frame(height: 20)
          ScrollView {
            VStack(spacing: 2) {
              ForEach(maker.lanes, id: \.self) { lane($0, width) }
              backgroundLane(width)
            }
            .padding(.vertical, 2)
          }
        }
        .overlay(alignment: .topLeading) { playhead(width).offset(x: labelWidth + edge) }
      }
      .frame(height: poppedOut ? nil : min(CGFloat(maker.lanes.count + 1), 4.5) * (laneHeight + 2) + 24)
      .frame(maxHeight: poppedOut ? .infinity : nil)
    }
    .background(.background)
  }

  // MARK: header

  var header: some View {
    HStack(spacing: 10) {
      Button { maker.playing.toggle() } label: { Image(systemName: maker.playing ? "pause.fill" : "play.fill").frame(width: 14) }
        .help(maker.playing ? "Pause the preview" : "Play the preview").accessibilityLabel(maker.playing ? "Pause" : "Play")
      TimelineView(.animation(minimumInterval: 1 / 15)) { _ in
        Text(String(format: "%.1f / %.1f s", maker.stage.now, length)).monospacedDigit()
      }
      Spacer()
      Text("GIF length")
      Slider(value: Binding(get: { length }, set: { maker.setLength($0) }), in: 0.5...GifMaker.longest).frame(minWidth: 60, maxWidth: 130)
        .accessibilityLabel("GIF length in seconds")
      TextField("Seconds", value: Binding(get: { length }, set: { maker.setLength($0) }), format: .number.precision(.fractionLength(1)))
        .frame(width: 46).multilineTextAlignment(.trailing)
      Text("s")
      Toggle("Match animation", isOn: Binding(get: { maker.autoLength }, set: { on in
        if on { maker.autoLength = true } else { maker.setLength(length) }
      }))
      .help("Make the GIF exactly as long as the longest animation, so it loops without a jump")
      Button { if poppedOut { dismissWindow(id: "gif-timeline") } else { openWindow(id: "gif-timeline") } } label: {
        Label(poppedOut ? "Dock" : "Pop Out", systemImage: poppedOut ? "rectangle.bottomthird.inset.filled" : "macwindow.on.rectangle")
      }
      .help(poppedOut ? "Put the timeline back under the preview" : "Open the timeline in its own window")
    }
    .controlSize(.small)
  }

  // MARK: ruler and playhead

  func ruler(_ width: CGFloat) -> some View {
    Canvas { c, size in
      let step = length > 5 ? 1.0 : 0.5
      for i in 0...Int((length / 0.1).rounded(.down) + 0.5) {
        let t = Double(i) / 10, x = size.width * t / length
        let major = abs((t / step).rounded() * step - t) < 0.001
        c.fill(Path(CGRect(x: x, y: major ? size.height - 7 : size.height - 4, width: 1, height: major ? 7 : 4)), with: .color(.secondary.opacity(0.6)))
        if major {
          c.draw(Text(t.formatted()).font(.caption2).foregroundStyle(.secondary), at: CGPoint(x: x, y: 5), anchor: i == 0 ? .leading : x > size.width - 8 ? .trailing : .center)
        }
      }
    }
    .frame(width: width)
    .contentShape(Rectangle())
    .gesture(DragGesture(minimumDistance: 0)
      .onChanged { v in
        if !scrubbing { scrubbing = true; maker.stage.setPlaying(false) }
        maker.stage.seek(min(max(0, v.location.x / width), 0.9999) * length)
      }
      .onEnded { _ in scrubbing = false; maker.stage.setPlaying(maker.playing) })
    .help("Drag to look through the GIF")
  }

  func playhead(_ width: CGFloat) -> some View {
    TimelineView(.animation(minimumInterval: 1 / 30)) { _ in
      Rectangle().fill(.red).frame(width: 1.5).frame(maxHeight: .infinity)
        .offset(x: width * min(1, maker.stage.now / length))
    }
    .allowsHitTesting(false)
  }

  // MARK: lanes

  func info(_ id: UUID) -> (name: String, symbol: String, color: Color) {
    if let t = maker.texts.first(where: { $0.id == id }) { return (t.text.isEmpty ? "Text" : t.text, "textformat", .orange) }
    if let a = maker.actors.first(where: { $0.id == id }) { return (a.name, a.kind == .animal ? "pawprint" : "figure.walk", .green) }
    let p = maker.props.first { $0.id == id }
    return (p?.name ?? "Layer", p?.isImage == true ? "photo" : "cube", .blue)
  }

  func lane(_ id: UUID, _ width: CGFloat) -> some View {
    let i = info(id), r = maker.span(id).times(in: length), on = maker.selection == id
    let x = width * r.start / length, w = max(6, width * (r.end - r.start) / length)
    return HStack(spacing: 0) {
      Label(i.name, systemImage: i.symbol).font(.caption).lineLimit(1)
        .frame(width: labelWidth - 10, alignment: .leading).padding(.leading, 10)
        .contentShape(Rectangle()).onTapGesture { maker.selection = id }
      ZStack(alignment: .leading) {
        RoundedRectangle(cornerRadius: 4).fill(.quaternary.opacity(0.5))
        RoundedRectangle(cornerRadius: 4).fill(i.color.opacity(on ? 0.75 : 0.45))
          .overlay(RoundedRectangle(cornerRadius: 4).stroke(on ? Color.primary.opacity(0.8) : i.color, lineWidth: on ? 1.5 : 1))
          .overlay { if w > 80 { Text(String(format: "%.2f – %.2f s", r.start, r.end)).font(.caption2.monospacedDigit()) } }
          .contentShape(Rectangle())
          .gesture(drag(id, width) { o, d, reach in
            let from = o.times(in: length), long = from.end - from.start, t = from.start + d
            // Snap whichever end is closest to something.
            let a = maker.snap(t, except: id, reach: reach), b = maker.snap(t + long, except: id, reach: reach) - long
            return o.moved(to: abs(a - t) <= abs(b - t) ? a : b, in: length)
          })
          .overlay(alignment: .leading) {
            handle(w).gesture(drag(id, width) { o, d, reach in o.startingAt(maker.snap(o.times(in: length).start + d, except: id, reach: reach), in: length) })
          }
          .overlay(alignment: .trailing) {
            handle(w).gesture(drag(id, width) { o, d, reach in o.endingAt(maker.snap(o.times(in: length).end + d, except: id, reach: reach), in: length) })
          }
          .frame(width: w)
          .offset(x: x)
      }
      .frame(width: width).padding(.horizontal, edge)
    }
    .frame(height: laneHeight)
    .background(on ? Color.accentColor.opacity(0.12) : .clear)
    .contextMenu {
      Button("Come In at the Playhead") { maker.setSpan(id, maker.span(id).startingAt(maker.stage.now, in: length)) }
      Button("Go Out at the Playhead") { maker.setSpan(id, maker.span(id).endingAt(maker.stage.now, in: length)) }
      Button("Show for the Whole GIF") { maker.setSpan(id, .whole) }.disabled(maker.span(id) == .whole)
      Divider()
      Button("Duplicate") { maker.duplicate(id) }
      Button("Delete", role: .destructive) { maker.remove(id) }
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("\(i.name), \(String(format: "%.2f to %.2f seconds", r.start, r.end))")
  }

  func handle(_ w: CGFloat) -> some View {
    Rectangle().fill(.clear).frame(width: min(9, w / 3))
      .overlay(Capsule().fill(.primary.opacity(0.6)).frame(width: 2, height: 12))
      .contentShape(Rectangle())
      .onHover { $0 ? NSCursor.resizeLeftRight.push() : NSCursor.pop() }
  }

  /// `change` gets the span when the drag began, seconds moved and the snapping distance.
  func drag(_ id: UUID, _ width: CGFloat, _ change: @escaping (Span, Double, Double) -> Span) -> some Gesture {
    // Global, because the bar moves while it's dragged.
    DragGesture(minimumDistance: 1, coordinateSpace: .global)
      .onChanged { v in
        let o = origin ?? maker.span(id)
        if origin == nil { origin = o; maker.selection = id }
        maker.setSpan(id, change(o, v.translation.width / width * length, 6 / width * length))
      }
      .onEnded { _ in origin = nil }
  }

  func backgroundLane(_ width: CGFloat) -> some View {
    HStack(spacing: 0) {
      Label("Background", systemImage: "photo.on.rectangle").font(.caption).foregroundStyle(.secondary)
        .frame(width: labelWidth - 10, alignment: .leading).padding(.leading, 10)
      RoundedRectangle(cornerRadius: 4).fill(.secondary.opacity(0.2)).frame(width: width).padding(.horizontal, edge)
        .help("The background shows for the whole GIF")
    }
    .frame(height: laneHeight)
  }
}

/// The popped-out timeline. Closing the window docks it again.
struct TimelineWindow: View {
  @ObservedObject var maker: GifMaker

  var body: some View {
    Group {
      if maker.assets == nil {
        Text("Open the GIF Maker tab to start a scene.").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        TimelinePanel(maker: maker, poppedOut: true)
      }
    }
    .frame(minWidth: 680, minHeight: 180)
    .onAppear { maker.timelinePoppedOut = true }
    .onDisappear { maker.timelinePoppedOut = false }
  }
}
