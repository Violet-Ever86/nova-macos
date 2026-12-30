//
//  NovaPanel.swift
//  Nova Squirrel
//
//  候选面板的窗口、绘制和鼠标。内容的几何在 NovaLayout。
//

import AppKit
import InputMethodKit

private extension NSPanel {
  // 候选与切换提示跟着前台应用进全屏空间，不激活输入法，也不常驻其他桌面。
  func configureInputPanel() {
    level = .init(Int(CGShieldingWindowLevel()))
    collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .canJoinAllApplications, .ignoresCycle]
    hidesOnDeactivate = false
  }
}

final class NovaView: NSView {
  var layoutResult: NovaLayout? {
    didSet { needsDisplay = true }
  }
  var skinLayout: NovaSkinLayout? {
    didSet { needsDisplay = true }
  }
  var contentOrigin = NSPoint.zero {
    didSet { needsDisplay = true }
  }
  var hovered: NovaLayout.Hit? {
    didSet { needsDisplay = true }
  }

  override var isFlipped: Bool { true }

  override func hitTest(_ point: NSPoint) -> NSView? {
    guard let layout = layoutResult else { return nil }
    let local = convert(point, from: superview)
    let contentRect = NSRect(origin: contentOrigin, size: layout.size)
    return contentRect.contains(local) ? self : nil
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseEnteredAndExited, .mouseMoved, .inVisibleRect], owner: self, userInfo: nil))
  }

  private static func isBoxReplaced(_ role: Int32, by replaces: UInt32) -> Bool {
    guard replaces != 0 else { return false }
    switch role {
    case Int32(NOVA_BOX_ROLE_PREEDIT_BG.rawValue):
      return (replaces & UInt32(NOVA_SKIN_REPLACE_PREEDIT)) != 0
    case Int32(NOVA_BOX_ROLE_CANDIDATE_CARD.rawValue), Int32(NOVA_BOX_ROLE_ALT_CELL.rawValue):
      return (replaces & UInt32(NOVA_SKIN_REPLACE_CANDIDATES)) != 0
    case Int32(NOVA_BOX_ROLE_CHIP_BLUE.rawValue):
      return (replaces & UInt32(NOVA_SKIN_REPLACE_CHIP_BLUE)) != 0
    case Int32(NOVA_BOX_ROLE_CHIP_PURPLE.rawValue):
      return (replaces & UInt32(NOVA_SKIN_REPLACE_CHIP_PURPLE)) != 0
    case Int32(NOVA_BOX_ROLE_CHIP_ORANGE.rawValue):
      return (replaces & UInt32(NOVA_SKIN_REPLACE_CHIP_ORANGE)) != 0
    case Int32(NOVA_BOX_ROLE_CHIP_GREEN.rawValue):
      return (replaces & UInt32(NOVA_SKIN_REPLACE_CHIP_GREEN)) != 0
    case Int32(NOVA_BOX_ROLE_CHIP_FOCUS.rawValue):
      return (replaces & UInt32(NOVA_SKIN_REPLACE_CHIP_FOCUS)) != 0
    default:
      return false
    }
  }

  override func draw(_ dirtyRect: NSRect) {
    guard let layout = layoutResult else { return }
    guard let ctx = NSGraphicsContext.current?.cgContext else { return }
    let backingScale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
    let replaces = skinLayout?.replaces ?? 0
    ctx.saveGState()
    ctx.translateBy(x: contentOrigin.x, y: contentOrigin.y)
    // 1) zLayer 0：皮肤背景与外框九宫格；未被外框接管时绘制矢量底板。
    skinLayout?.draw(zLayer: NOVA_SKIN_Z_PANEL_BG, in: ctx, contentOrigin: contentOrigin, backingScale: backingScale)
    if (replaces & UInt32(NOVA_SKIN_REPLACE_BACKDROP)) == 0, let backdrop = layout.backdropRect {
      layout.style.color(NOVA_COLOR_CARD).setFill()
      NSBezierPath(roundedRect: backdrop, xRadius: layout.cornerRadius, yRadius: layout.cornerRadius).fill()
    }
    // 2) 词块连接线与树分支线。
    for link in layout.links {
      link.color.setFill()
      link.rect.fill()
    }
    layout.style.color(NOVA_COLOR_BRANCH).setStroke()
    layout.branches.lineWidth = 1
    layout.branches.stroke()
    // 3) zLayer 1：编码行、候选区与单词块九宫格部件皮肤。
    skinLayout?.draw(zLayer: NOVA_SKIN_Z_COMPONENT_BG, in: ctx, contentOrigin: contentOrigin, backingScale: backingScale)
    // 4) 低透明语义底块（style/chip_fill: tint）。
    for box in layout.tintBoxes {
      box.color.withAlphaComponent(0.16).setFill()
      NSBezierPath(roundedRect: box.rect, xRadius: box.radius, yRadius: box.radius).fill()
    }
    // 5) 矢量实底块（按 replaces 抑制已被皮肤接管的角色；悬停 ALT_FILL 优先保留高亮）。
    for box in layout.boxes {
      let isHovered = box.token == NOVA_COLOR_ALT_FILL && box.rect == hovered?.rect
      if !isHovered && Self.isBoxReplaced(box.role, by: replaces) { continue }
      (isHovered ? layout.style.color(NOVA_COLOR_ALT_HOVER) : box.color).setFill()
      NSBezierPath(roundedRect: box.rect, xRadius: box.radius, yRadius: box.radius).fill()
    }
    // 6) 矢量描边（内缩 width / 2，避免外溢裁切）。
    for stroke in layout.strokes where stroke.width > 0 {
      let half = stroke.width / 2
      let insetRect = stroke.rect.insetBy(dx: half, dy: half)
      guard insetRect.width > 0 && insetRect.height > 0 else { continue }
      let radius = max(0, stroke.radius - half)
      stroke.color.setStroke()
      let path = NSBezierPath(roundedRect: insetRect, xRadius: radius, yRadius: radius)
      path.lineWidth = stroke.width
      path.stroke()
    }
    // 7) 文本绘制。
    let checkMissing = !NovaFontSupport.hasNotifiedMissingGlyph
    var foundMissing = false
    for run in layout.runs {
      if checkMissing && !foundMissing && NovaFontSupport.containsMissingGlyph(run.string.string, font: layout.style.font) {
        foundMissing = true
      }
      // 不带 usesLineFragmentOrigin 时，原点就是基线，字体回退不会让行之间错位。
      run.string.draw(with: NSRect(x: run.x, y: run.baseline, width: layout.size.width, height: 0), options: [])
    }
    // 8) zLayer 2：前景皮肤装饰。
    skinLayout?.draw(zLayer: NOVA_SKIN_Z_PANEL_FG, in: ctx, contentOrigin: contentOrigin, backingScale: backingScale)
    if foundMissing {
      DispatchQueue.main.async { NovaFontSupport.notifyMissingGlyphIfNeeded() }
    }
    ctx.restoreGState()
  }
}

final class NovaPanel: NSPanel {
  var inputController: SquirrelInputController? {
    didSet {
      if oldValue !== inputController { resetPosition() }
    }
  }
  private var caret = NovaCaret()
  private var positionRetry: Timer?
  private var positionGeneration = 0
  var position: NSRect {
    get { caret.rect }
    set { caret = NovaCaret(rect: newValue) }
  }

  private let view = NovaView()
  private let indicator = NovaIndicator()
  private let skinController = NovaSkinController()
  private var style = NovaStyle()
  private var statusMessage = ""
  private var statusTimer: Timer?
  private var statusType = "mix"
  private var pressed: NovaAction?
  private var pendingSkinRefresh = false
  private var scrollDelta: CGFloat = 0
  private var shown: NovaContent?
  // 一次输入期间面板的位置固定，输入结束才重新定位。
  private var anchor: Anchor?
#if DEBUG
  private var previewUpward = false
#endif

  private(set) var inlinePreedit = false
  private(set) var inlineCandidate = false
  var linear: Bool { style.linear }

  private static let statusDuration: TimeInterval = 1.2
  private static let caretGap: CGFloat = 2
  private static let screenMargin: CGFloat = 8
  // 光标离屏幕右边太近时，先把面板左移到至少有这么宽。之后放不下就换行，不再移动。
  private static let minimumWidth: CGFloat = 480

  fileprivate struct Anchor {
    let screen: NSRect
    let left: CGFloat
    // 往下长时是面板上边，往上长时是面板下边。
    let edgeY: CGFloat
    let upward: Bool
    let maxWidth: CGFloat
  }

  init() {
    super.init(contentRect: .zero, styleMask: .nonactivatingPanel, backing: .buffered, defer: true)
    configureInputPanel()
    hasShadow = false
    isOpaque = false
    backgroundColor = .clear
    view.autoresizingMask = [.width, .height]
    let root = NSView()
    root.addSubview(view)
    contentView = root
  }

#if DEBUG
  // 开发用预览：不经过输入法，直接决定方向和是否显示比例。
  func prepareForPreview(upward: Bool, showShare: Bool) {
    previewUpward = upward
    style.showShare = showShare
  }
#endif

  // 字体、字号、颜色、形状都在主题里（NovaThemes），这里只读和主题无关的几项。
  func load(config: SquirrelConfig) {
    var style = NovaStyle(theme: NovaThemes.current(dark: NovaThemes.systemDark))
    style.linear = config.getString("style/candidate_list_layout") == "linear"
    style.showShare = config.getBool("style/show_share") ?? false
    self.style = style
    inlinePreedit = config.getBool("style/inline_preedit") ?? false
    inlineCandidate = config.getBool("style/inline_candidate") ?? false
    statusType = config.getString("style/status_message_type") ?? "mix"
  }

  func update(_ content: NovaContent, client: IMKTextInput? = nil, beforeMark: NSRect? = nil) {
    let empty = content.preedit.isEmpty && content.candidates.isEmpty && content.letters.isEmpty
    if let client, !empty || !statusMessage.isEmpty {
      // 刚才显示的是状态消息，那个位置不算这次输入的。
      if empty || statusTimer != nil || beforeMark != nil { resetPosition() }
      guard locate(client, beforeMark: beforeMark ?? .zero) else { return }
      if !empty && caret.isFallback && positionRetry == nil {
        // 浏览器可能要等这次按键返回才完成排版。只补查一次，不能重放按键或复活已经关闭的面板。
        positionRetry = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: false) { [weak self, weak client] timer in
          guard let self, let client, self.positionRetry === timer, self.caret.isFallback,
                self.isVisible, self.pressed == nil, self.locate(client, beforeMark: .zero, retry: true),
                !self.caret.isFallback, let content = self.shown else { return }
          self.show(content)
        }
      }
    }
    if empty {
      if !statusMessage.isEmpty {
        showStatus(statusMessage)
        statusMessage = ""
      } else if statusTimer == nil {
        hide()
      }
      return
    }
    statusMessage = ""
    statusTimer?.invalidate()
    statusTimer = nil
    indicator.dismiss()
    show(content)
  }

  func updateStatus(long: String, short: String) {
    switch statusType {
    case "long":
      statusMessage = long
    case "short":
      statusMessage = short.isEmpty ? long.first.map(String.init) ?? "" : short
    default:
      statusMessage = short.isEmpty ? long : short
    }
  }

  func hide() {
    statusTimer?.invalidate()
    statusTimer = nil
    shown = nil
    resetPosition()
    pendingSkinRefresh = false
    view.hovered = nil
    view.layoutResult = nil
    view.skinLayout = nil
    view.contentOrigin = .zero
    skinController.scheduleBlankRetention()
    orderOut(nil)
  }

  override func sendEvent(_ event: NSEvent) {
    switch event.type {
    case .leftMouseDown:
      pressed = hit(at: event)?.action
    case .leftMouseUp:
      if let pressed, pressed == hit(at: event)?.action {
        perform(pressed)
      }
      pressed = nil
      if pendingSkinRefresh, isVisible, let content = shown {
        pendingSkinRefresh = false
        show(content, preserveHover: true)
      }
    case .mouseEntered:
      acceptsMouseMovedEvents = true
    case .mouseExited:
      acceptsMouseMovedEvents = false
      view.hovered = nil
      pressed = nil
    case .mouseMoved:
      view.hovered = hit(at: event)
    case .scrollWheel:
      scroll(event)
    default:
      break
    }
    super.sendEvent(event)
  }
}

private extension NovaPanel {
  func resetPosition() {
    positionGeneration &+= 1
    positionRetry?.invalidate()
    positionRetry = nil
    caret = NovaCaret()
    anchor = nil
  }

  func locate(_ client: IMKTextInput, beforeMark: NSRect, retry: Bool = false) -> Bool {
    // 同步询问 IMK 期间若切走焦点或收到新一键，不能把旧位置写回共用面板。
    positionGeneration &+= 1
    let generation = positionGeneration
    var next = caret
    next.update(client: client, beforeMark: beforeMark, screens: NSScreen.screens.map(\.frame), mouse: NSEvent.mouseLocation, retry: retry)
    guard generation == positionGeneration else { return false }
    if next.rect != caret.rect { anchor = nil }
    caret = next
    return true
  }

  func hit(at event: NSEvent) -> NovaLayout.Hit? {
    let raw = view.convert(event.locationInWindow, from: nil)
    let point = NSPoint(x: raw.x - view.contentOrigin.x, y: raw.y - view.contentOrigin.y)
    return view.layoutResult?.hits.first { $0.rect.contains(point) }
  }

  func perform(_ action: NovaAction) {
    switch action {
    case .select(let index):
      _ = inputController?.selectCandidate(index)
    case .pin(let label):
      inputController?.pinAlternative(label)
    case .focus(let index):
      // 点词块：光标移到这块的末尾，这块成为焦点。
      if let blocks = shown?.blocks, index < blocks.count {
        inputController?.moveCursor(to: blocks[index].to)
      }
    case .cursor(let position):
      inputController?.moveCursor(to: position)
    case .letter(let position):
      inputController?.moveLetterCursor(to: position)
    }
  }

  func scroll(_ event: NSEvent) {
    guard event.momentumPhase.isEmpty else { return }
    if event.phase == .began {
      scrollDelta = 0
    }
    scrollDelta += event.scrollingDeltaY
    if abs(scrollDelta) >= (event.hasPreciseScrollingDeltas ? 30 : 1) {
      inputController?.turnPage(up: scrollDelta > 0)
      scrollDelta = 0
    }
  }

  func showStatus(_ message: String) {
    // 中英、全半角切换：显示 logo 样式的「中」「英」「全」「半」。其余（输入方式名等）照旧用文字卡片。
    if let glyph = NovaIndicator.glyph(for: message) {
      let location = position
      hide()
      indicator.show(glyph, caret: location, theme: NovaThemes.current(dark: NovaThemes.systemDark))
      return
    }
    var content = NovaContent()
    content.preedit = message
    show(content)
    statusTimer?.invalidate()
    statusTimer = Timer.scheduledTimer(withTimeInterval: Self.statusDuration, repeats: false) { [weak self] _ in
      self?.hide()
    }
  }

  func wantsUpward(screen: NSRect) -> Bool {
#if DEBUG
    if previewUpward {
      return true
    }
#endif
    // 光标在屏幕下方三分之一，或者下面放不下整棵树，就放到光标上方。
    let lowerPart = position.minY - screen.minY < screen.height / 3
    let fitsBelow = position.minY - Self.caretGap - NovaLayout.fullHeight(style: style) >= screen.minY
    return lowerPart || !fitsBelow
  }

  func currentAnchor(screen: NSRect) -> Anchor {
    if let anchor, anchor.screen == screen {
      return anchor
    }
    // 树的左边贴着这段文字的开头。
    let start = position.minX - NovaLayout.edge(style: style)
    let left = max(screen.minX + Self.screenMargin, min(start, screen.maxX - Self.minimumWidth - Self.screenMargin))
    let upward = wantsUpward(screen: screen)
    let edgeY = upward ? position.maxY + Self.caretGap : position.minY - Self.caretGap
    let result = Anchor(screen: screen, left: left, edgeY: edgeY, upward: upward, maxWidth: screen.maxX - Self.screenMargin - left)
    // 有的应用第一次返回空矩形，这时不锁定，下次按键再定位。
    if !caret.isFallback && position != .zero {
      anchor = result
    }
    return result
  }

  func handleSkinReady() {
    guard isVisible, let content = shown else { return }
    if pressed != nil {
      pendingSkinRefresh = true
      return
    }
    show(content, preserveHover: true)
  }

  func show(_ content: NovaContent, preserveHover: Bool = false) {
    // 用 visibleFrame 避开 Dock 和菜单栏。
    let display = NSScreen.screens.first { $0.frame.contains(position.origin) } ?? NSScreen.main
    let screen = display?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    // 跟随系统时，深浅色可能在两次输入之间变了；主题改了也在这里换上。
    let theme = NovaThemes.current(dark: NovaThemes.systemDark)
    if theme !== style.theme {
      style.theme = theme
    }
    let anchor = currentAnchor(screen: screen)
    let layout = NovaLayout(content: content, style: style, maxWidth: anchor.maxWidth, upward: anchor.upward)
    let skinAsset = skinController.asset(for: style.theme.skinThemePath) { [weak self] in
      self?.handleSkinReady()
    }
    let skinLayout = skinAsset?.arrange(regions: layout.regions, chips: layout.chipRegions)

    // 先按原始内容定位，再按屏幕工作区裁剪外扩边距，保证文字与点击热区始终不动。
    let origin = NSPoint(x: anchor.left, y: anchor.upward ? anchor.edgeY : anchor.edgeY - layout.size.height)
    let bounded = NovaCaret.clamped(origin, size: layout.size, in: screen)
    let contentX = bounded.x
    let contentY = bounded.y
    let rawExtra = skinLayout?.extra ?? NSEdgeInsets()
    let extraLeft = max(0, min(rawExtra.left, contentX - screen.minX))
    let extraRight = max(0, min(rawExtra.right, screen.maxX - (contentX + layout.size.width)))
    let extraBottom = max(0, min(rawExtra.bottom, contentY - screen.minY))
    let extraTop = max(0, min(rawExtra.top, screen.maxY - (contentY + layout.size.height)))

    view.contentOrigin = NSPoint(x: extraLeft, y: extraTop)
    view.skinLayout = skinLayout
    view.layoutResult = layout
    if !preserveHover {
      view.hovered = nil
    }
    shown = content

    let frame = NSRect(x: contentX - extraLeft, y: contentY - extraBottom,
                       width: layout.size.width + extraLeft + extraRight,
                       height: layout.size.height + extraTop + extraBottom)
    setFrame(frame, display: true)
    orderFrontRegardless()
  }
}

// 中英切换提示：logo 的两个直角括号，中间换成一个字。淡入、停留、淡出，不接收鼠标。
final class NovaIndicator: NSPanel {
  private let glyphView = GlyphView()
  private var timer: Timer?

  private static let side: CGFloat = 36
  private static let gap: CGFloat = 4
  private static let hold: TimeInterval = 0.8
  private static let fadeIn: TimeInterval = 0.1
  private static let fadeOut: TimeInterval = 0.25

  static func glyph(for message: String) -> String? {
    switch message {
    case "中文", "中": return "中"
    case "英文", "英", "A": return "英"
    case "全角", "全": return "全"
    case "半角", "半": return "半"
    default: return nil
    }
  }

  init() {
    super.init(contentRect: NSRect(x: 0, y: 0, width: Self.side, height: Self.side),
               styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: true)
    configureInputPanel()
    hasShadow = true
    isOpaque = false
    backgroundColor = .clear
    ignoresMouseEvents = true
    glyphView.frame = NSRect(x: 0, y: 0, width: Self.side, height: Self.side)
    contentView = glyphView
  }

  func show(_ glyph: String, caret: NSRect, theme: NovaTheme) {
    glyphView.glyph = glyph
    glyphView.fill = theme.color(NOVA_COLOR_CARD)
    glyphView.ink = theme.color(NOVA_COLOR_PRIMARY)
    glyphView.needsDisplay = true

    // 光标右下方；放不下就挪到屏幕内。
    let screen = (NSScreen.screens.first { $0.frame.contains(caret.origin) } ?? NSScreen.main)?.visibleFrame
      ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    var origin = NSPoint(x: caret.maxX + Self.gap, y: caret.minY - Self.gap - Self.side)
    if origin.y < screen.minY { origin.y = caret.maxY + Self.gap }
    setFrameOrigin(NovaCaret.clamped(origin, size: frame.size, in: screen))

    timer?.invalidate()
    alphaValue = 0
    orderFrontRegardless()
    NSAnimationContext.runAnimationGroup { $0.duration = Self.fadeIn; animator().alphaValue = 1 }
    timer = Timer.scheduledTimer(withTimeInterval: Self.fadeIn + Self.hold, repeats: false) { [weak self] _ in
      guard let self else { return }
      NSAnimationContext.runAnimationGroup({ $0.duration = Self.fadeOut; self.animator().alphaValue = 0 }) {
        if self.alphaValue == 0 { self.orderOut(nil) }
      }
    }
  }

  func dismiss() {
    guard isVisible else { return }
    timer?.invalidate()
    timer = nil
    orderOut(nil)
  }

  private final class GlyphView: NSView {
    var glyph = "中"
    var fill = NSColor.white
    var ink = NSColor.black
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
      let s = bounds.width / 256
      fill.setFill()
      NSBezierPath(roundedRect: bounds, xRadius: 40 * s, yRadius: 40 * s).fill()
      // logo 的两个直角括号（resources/brand/xingyu-glyph.svg，256 画布）。
      ink.setFill()
      let brackets = NSBezierPath()
      for poly in [[(36, 36), (112, 36), (112, 64), (64, 64), (64, 148), (36, 148)],
                   [(220, 220), (144, 220), (144, 192), (192, 192), (192, 108), (220, 108)]] {
        brackets.move(to: NSPoint(x: CGFloat(poly[0].0) * s, y: CGFloat(poly[0].1) * s))
        for p in poly.dropFirst() { brackets.line(to: NSPoint(x: CGFloat(p.0) * s, y: CGFloat(p.1) * s)) }
        brackets.close()
      }
      brackets.fill()
      let font = NSFont(name: "PingFangSC-Semibold", size: 104 * s) ?? .systemFont(ofSize: 104 * s, weight: .semibold)
      let text = NSAttributedString(string: glyph, attributes: [.font: font, .foregroundColor: ink])
      let size = text.size()
      text.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2))
    }
  }
}
