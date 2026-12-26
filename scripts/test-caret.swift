import InputMethodKit

// 仅模拟定位相关的 Objective-C 消息。传入普通 NSObject 则模拟代理抛出未识别选择器异常。
func proxy(_ object: NSObject) -> IMKTextInput {
  unsafeBitCast(object, to: IMKTextInput.self)
}

final class Client: NSObject {
  var line = NSRect.zero
  var marked = NSRange(location: NSNotFound, length: 0)
  var selected = NSRange(location: NSNotFound, length: 0)
  var positions: [Int: NSRect] = [:]
  var needsTextRange = false
  var lineQueries = 0
  var rangeQueries = 0

  @objc(attributesForCharacterIndex:lineHeightRectangle:)
  func attributes(_ index: UInt, rect: UnsafeMutablePointer<NSRect>) -> NSDictionary? {
    lineQueries += 1
    rect.pointee = index == 0 ? line : .zero
    return nil
  }

  @objc func markedRange() -> NSRange { rangeQueries += 1; return marked }
  @objc func selectedRange() -> NSRange { rangeQueries += 1; return selected }

  @objc(firstRectForCharacterRange:actualRange:)
  func firstRect(_ range: NSRange, actual: NSRangePointer?) -> NSRect {
    rangeQueries += 1
    if needsTextRange && range.length == 0 { return .zero }
    actual?.pointee = range
    return positions[range.location] ?? .zero
  }
}

let main = NSRect(x: 0, y: 0, width: 1440, height: 900)
let left = NSRect(x: -1280, y: -120, width: 1280, height: 800)
let screens = [main, left]
let mouse = NSPoint(x: 360, y: 300)
let insertion = NSRect(x: 840, y: 760, width: 0, height: 20)
let secondary = NSRect(x: -420, y: -40, width: 1, height: 17)

func locate(_ client: NSObject, before: NSRect = .zero) -> NovaCaret {
  var caret = NovaCaret()
  caret.update(client: proxy(client), beforeMark: before, screens: screens, mouse: mouse)
  return caret
}

let client = Client()
client.line = insertion
client.marked = NSRange(location: 71, length: 2)
client.selected = NSRange(location: 73, length: 0)
client.positions = [71: secondary, 73: insertion]
precondition(locate(client, before: secondary).rect == insertion, "优先使用行内下标 0，接受零宽光标")
client.line = .zero
precondition(locate(client).rect == secondary, "文档中的组字起点，允许副屏负坐标")
client.needsTextRange = true
precondition(locate(client).rect == secondary, "只响应非空范围的输入框")
client.needsTextRange = false
client.marked = NSRange(location: NSNotFound, length: 0)
precondition(locate(client).rect == insertion, "无组字范围时查询选区起点")

let bad = Client()
for rect in [NSRect.zero, NSRect(x: 0, y: 0, width: 1, height: 16),
             NSRect(x: 100, y: -9999, width: 1, height: 16),
             NSRect(x: CGFloat.nan, y: 250, width: 1, height: 16)] {
  bad.line = rect
  precondition(locate(bad, before: secondary).rect == secondary, "无效坐标改用组字前的位置")
  precondition(locate(bad).isFallback, "无效坐标不能锁定")
}
precondition(locate(NSObject()).isFallback, "代理异常不能导致崩溃")

bad.line = .zero
var caret = locate(bad)
let temporary = caret.rect
precondition(temporary.origin == mouse, "临时位置在鼠标所在屏内")
let ranges = bad.rangeQueries
let lines = bad.lineQueries
caret.update(client: proxy(bad), beforeMark: .zero, screens: screens, mouse: secondary.origin)
precondition(caret.isFallback && caret.rect == temporary, "临时位置不追随鼠标移动")
precondition(bad.rangeQueries == ranges && bad.lineQueries == lines + 1, "定位失败后不逐键重复查询文档范围")
var delayed = caret
bad.selected = NSRange(location: 93, length: 0)
bad.positions = [93: insertion]
delayed.update(client: proxy(bad), beforeMark: .zero, screens: screens, mouse: mouse, retry: true)
precondition(!delayed.isFallback && delayed.rect == insertion, "异步排版后按文档选区补查")
bad.line = secondary
caret.update(client: proxy(bad), beforeMark: .zero, screens: screens, mouse: mouse)
precondition(!caret.isFallback && caret.rect == secondary, "真实位置可取代临时位置")
bad.line = insertion
caret.update(client: proxy(bad), beforeMark: .zero, screens: screens, mouse: mouse)
precondition(caret.rect == secondary, "组字过程中不追随预编辑末尾")
caret.update(client: proxy(bad), beforeMark: .zero, screens: [main], mouse: mouse)
precondition(caret.rect == insertion, "拔掉副屏后重新定位")
bad.line = NSRect(origin: secondary.origin, size: .zero)
bad.positions = [:]
precondition(locate(bad).rect.origin == secondary.origin, "只有光标位置，没有行高")
bad.line = .zero
var pointOnly = locate(bad)
bad.line = NSRect(origin: secondary.origin, size: .zero)
pointOnly.update(client: proxy(bad), beforeMark: .zero, screens: screens, mouse: mouse, retry: true)
precondition(pointOnly.rect.origin == secondary.origin, "延迟返回的光标点也能替换鼠标位置")

let panel = NSSize(width: 410, height: 180)
precondition(NovaCaret.clamped(NSPoint(x: -2000, y: -300), size: panel, in: left) == left.origin)
precondition(NovaCaret.clamped(NSPoint(x: -1, y: 650), size: panel, in: left) == NSPoint(x: -410, y: 500))
precondition(NovaCaret.clamped(mouse, size: panel, in: main) == mouse)
print("PASS 候选窗定位：行内、文档范围、无效坐标、异常代理、临时位置恢复与副屏边界")
