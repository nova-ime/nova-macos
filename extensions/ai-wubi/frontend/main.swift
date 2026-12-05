import AppKit
let app=NSApplication.shared
let t=NSTextView(frame:.zero)
var state=NovaPairs()
let none=NSRange(location:NSNotFound,length:0)
func write(_ text:String){t.insertText(text,replacementRange:none)}
var canRead = true
func key(_ key:String,_ english:Bool=false)->Bool {
  state.handle(key:key,ascii:english,caret:{t.selectedRange()},read:{ r in
    guard canRead else { return nil }
    let s=t.string as NSString
    return NSMaxRange(r)<=s.length ? s.substring(with:r):nil
  },insert:write,move:{ from, to in
    guard t.selectedRange() == NSRange(location:from,length:0) else { return false }
    let events = NovaPairArrow.events(left: to < from)!
    precondition(events.count == 2 && events[0].type == .keyDown && events[1].type == .keyUp)
    for event in events {
      precondition(event.flags.isEmpty)
      precondition(event.getIntegerValueField(.eventSourceUserData) == NovaPairArrow.tag)
      precondition(event.getIntegerValueField(.keyboardEventKeycode) == (to < from ? 123 : 124))
    }
    // Model the host consuming the verified virtual key. This does not exercise TCC.
    if events[0].getIntegerValueField(.keyboardEventKeycode) == 123 {
      t.moveLeft(nil)
    } else {
      t.moveRight(nil)
    }
    return t.selectedRange() == NSRange(location:to,length:0)
  })
}
func begin(){state.reset();t.string="坝🟦";t.setSelectedRange(NSRange(location:3,length:0))}
for (ascii,items) in [(false,[("(",")","（）"),("[","]","【】"),("{","}","｛｝"),("<",">","《》"),("〈","〉","〈〉"),("\"","\"","“”"),("'","'","‘’")]),(true,[("(",")","()"),("[","]","[]"),("{","}","{}"),("<",">","<>"),("\"","\"","\"\""),("'","'","''")])] {
  for (left,right,expected) in items {
    begin()
    if ascii && left=="'" {write(" ")}
    let prefix=t.string
    let start=t.selectedRange().location
    precondition(key(left,ascii))
    precondition(t.string==prefix+expected && t.selectedRange().location==start+1)
    write("好")
    precondition(key(right,ascii))
    write("外")
    precondition(t.string==prefix+String(expected.first!)+"好"+String(expected.last!)+"外")
  }
}
begin();precondition(key("("));precondition(key("["));write("坝");precondition(key("]"));precondition(key(")"));precondition(t.string=="坝🟦（【坝】）")
begin();write("don");precondition(!key("'",true))
begin();precondition(!key(";",false))
begin();t.setSelectedRange(NSRange(location:0,length:1));precondition(!key("("))
begin();precondition(key("("));state.reset();precondition(!key(")"))
print("PASS: 13 pairs, inner typing, skipping closers, nesting, apostrophe, selection, separator and focus reset")

canRead=false;begin();precondition(key("<"));write("报告");precondition(t.string=="坝🟦《报告》");print("PASS: no document readback")
