import AppKit
import InputMethodKit

// 每段组字独立定位。只问 IMK 要几何信息，不读取输入框内容。
struct NovaCaret {
  private(set) var rect = NSRect.zero
  private(set) var isFallback = false

  mutating func update(client: IMKTextInput, beforeMark: NSRect, screens: [NSRect], mouse: @autoclosure () -> NSPoint,
                       retry: Bool = false) {
    func valid(_ raw: NSRect, allowPoint: Bool = false) -> NSRect? {
      // 插入点允许零宽，向左排版可能是负宽。有的客户端在 (0, 0) 仍会给行高。
      guard raw.origin != .zero, raw.origin.x.isFinite, raw.origin.y.isFinite,
            raw.size.width.isFinite, raw.size.height.isFinite,
            raw.size.height > 0 || (allowPoint && raw.size == .zero) else { return nil }
      let rect = raw.standardized
      guard screens.contains(where: { $0.contains(rect.origin) && rect.width <= $0.width && rect.height <= $0.height }) else { return nil }
      return rect
    }

    // 已经贴到组字起点时，不随预编辑伸长而移动，也不再逐键查询代理。
    if !isFallback, valid(rect, allowPoint: true) != nil { return }

    func documentRect() -> NSRect? {
      // 只在首次定位和延迟补查时走整套同步调用；一直不支持定位的客户端每键最多问一次行框。
      guard !isFallback || retry else { return nil }
      // firstRect 用文档绝对位置，与 attributes 的下标不同。
      let marked = NovaSafeMarkedRange(client)
      let hasMark = marked.location >= 0 && marked.length > 0 && marked.length < Int.max - marked.location
      if hasMark {
        if let start = valid(NovaSafeFirstRect(client, NSRange(location: marked.location, length: 0))) { return start }
        // 部分控件只响应非空范围。
        if let line = valid(NovaSafeFirstRect(client, marked)) { return line }
      }
      let selection = NovaSafeSelectedRange(client)
      guard selection.location >= 0, selection.location != NSNotFound,
            !hasMark || selection.location != marked.location else { return nil }
      return valid(NovaSafeFirstRect(client, NSRange(location: selection.location, length: 0)))
    }

    let line = NovaSafeLineRect(client)
    // 优先用带行高的矩形；有的控件只能返回光标点，这也比鼠标位置准确。
    let measured = valid(line) ?? valid(beforeMark) ?? documentRect()
    if let found = measured ?? valid(line, allowPoint: true) ?? valid(beforeMark, allowPoint: true) {
      rect = found
      isFallback = false
      return
    }

    // 暂用第一次的鼠标位置，不能跟着鼠标跑，否则点不到候选。下一次拿到真坐标就替换。
    if isFallback, screens.contains(where: { $0.contains(rect.origin) }) { return }
    let pointer = mouse()
    let screen = screens.first { $0.contains(pointer) } ?? screens.first ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    let point = pointer != .zero && screen.contains(pointer) ? pointer : NSPoint(x: screen.midX, y: screen.midY)
    rect = NSRect(origin: point, size: .zero)
    isFallback = true
  }

  static func clamped(_ origin: NSPoint, size: NSSize, in screen: NSRect) -> NSPoint {
    NSPoint(x: max(screen.minX, min(origin.x, screen.maxX - size.width)),
            y: max(screen.minY, min(origin.y, screen.maxY - size.height)))
  }
}
