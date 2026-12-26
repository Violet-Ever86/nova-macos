#import <InputMethodKit/InputMethodKit.h>

// Safely queries selectedRange() on an IMKTextInput proxy without letting third-party
// client NSExceptions (NSDistantObjectInvalidException / NSRangeException) crash Squirrel.
static inline NSRange NovaSafeSelectedRange(id<IMKTextInput> _Nullable client) {
  if (!client) return NSMakeRange(NSNotFound, 0);
  @try {
    return [client selectedRange];
  } @catch (NSException *exception) {
    return NSMakeRange(NSNotFound, 0);
  }
}

// IMK 代理可能只实现部分定位接口。每次查询单独保护，以便继续试下一种。
static inline NSRect NovaSafeLineRect(id<IMKTextInput> _Nullable client) {
  NSRect rect = NSZeroRect;
  @try {
    // 这里是相对组字区的下标；没有组字区时，0 表示当前选区。
    [client attributesForCharacterIndex:0 lineHeightRectangle:&rect];
    return rect;
  } @catch (NSException *exception) {
    return NSZeroRect;
  }
}

static inline NSRange NovaSafeMarkedRange(id<IMKTextInput> _Nonnull client) {
  @try {
    return [client markedRange];
  } @catch (NSException *exception) {
    return NSMakeRange(NSNotFound, 0);
  }
}

static inline NSRect NovaSafeFirstRect(id<IMKTextInput> _Nonnull client, NSRange range) {
  @try {
    NSRange actual = range;
    return [client firstRectForCharacterRange:range actualRange:&actual];
  } @catch (NSException *exception) {
    return NSZeroRect;
  }
}
