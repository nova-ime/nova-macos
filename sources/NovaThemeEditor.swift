//
//  NovaThemeEditor.swift
//  Nova Squirrel
//
//  设置面板的「外观」页和主题编辑器（AppKit）。字段的名字、分组、范围都来自 nova-ui（nova_ui_theme_fields），
//  Windows 的编辑器用同一张表，所以两边能改的东西一样。预览用的是真正的面板绘制代码（NovaLayout + NovaView）。
//

import AppKit
import Combine
import UniformTypeIdentifiers

// 预览用的内容：五种词块颜色、字母行、备选格都露出来。
enum NovaThemeSample {
  // 自然码：wo mf | mk tm | qu | gs yr | sj bu。焦点在最后一块，带备选。
  static var tree: NovaContent {
    let us = "\u{1f}"
    let lines = [
      ["0", "0", "4", "womf", "我们"],
      ["0c", "4", "8", "mktm", "明天"],
      ["0u", "8", "10", "qu", "去"],
      ["1", "10", "14", "gsyr", "公园"],
      ["0f", "14", "18", "sjbu", "散步" + us + "71", "散布" + us + "20", "三步"]
    ]
    var content = NovaContent()
    content.blocks = NovaBlock.parse(tree: lines.map { $0.joined(separator: "\t") + "\n" }.joined())
    content.letters = "womfmktmqugsyrsjbu"
    content.letterBreaks = [2, 4, 6, 8, 10, 12, 14, 16]
    content.cursor = 18
    return content
  }

  // 普通候选列表：底板、文字、次要文字。
  static var list: NovaContent {
    var content = NovaContent()
    content.preedit = "nihk"
    content.candidates = [
      NovaCandidate(label: "1", text: "你好", comment: ""),
      NovaCandidate(label: "2", text: "拟好", comment: ""),
      NovaCandidate(label: "3", text: "你", comment: "nǐ")
    ]
    return content
  }
}

// 用真正的面板代码画一个样子：词块树和普通候选列表各一个。
// 底色按主题的深浅给一个接近的颜色（面板浮在别的应用上面），和设置窗口本身的深浅无关。
final class NovaPreviewCard: NSView {
  private let tree = NovaView()
  private let list = NovaView()
  private var dark = false
  private static let padding: CGFloat = 14

  init(theme: NovaTheme) {
    super.init(frame: .zero)
    addSubview(tree)
    addSubview(list)
    update(theme)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  func update(_ theme: NovaTheme) {
    let style = NovaStyle(theme: theme)
    let skinAsset = theme.skinThemePath.flatMap { NovaSkinAsset.loadVerified(themePath: $0) }
    func apply(_ target: NovaView, _ layout: NovaLayout) {
      let skin = skinAsset?.arrange(regions: layout.regions)
      let extra = skin?.extra ?? NSEdgeInsets()
      target.contentOrigin = NSPoint(x: extra.left, y: extra.top)
      target.skinLayout = skin
      target.layoutResult = layout
    }
    apply(tree, NovaLayout(content: NovaThemeSample.tree, style: style, maxWidth: 520, upward: false))
    apply(list, NovaLayout(content: NovaThemeSample.list, style: style, maxWidth: 520, upward: false))
    dark = theme.dark
    invalidateIntrinsicContentSize()
    needsLayout = true
    needsDisplay = true
  }

  private func totalSize(_ target: NovaView) -> NSSize {
    let base = target.layoutResult?.size ?? .zero
    let extra = target.skinLayout?.extra ?? NSEdgeInsets()
    return NSSize(width: base.width + extra.left + extra.right, height: base.height + extra.top + extra.bottom)
  }
  private var treeSize: NSSize { totalSize(tree) }
  private var listSize: NSSize { totalSize(list) }

  override var intrinsicContentSize: NSSize {
    NSSize(width: NSView.noIntrinsicMetric, height: Self.padding * 3 + treeSize.height + listSize.height)
  }

  override func layout() {
    super.layout()
    tree.frame = NSRect(origin: NSPoint(x: Self.padding, y: Self.padding), size: treeSize)
    list.frame = NSRect(origin: NSPoint(x: Self.padding, y: Self.padding * 2 + treeSize.height), size: listSize)
  }

  override func draw(_ dirtyRect: NSRect) {
    NSColor(white: dark ? 0.18 : 0.93, alpha: 1).setFill()
    NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
  }
}

// MARK: - 外观页

final class NovaAppearancePane: NovaSettingsPane {
  private var entries = [NovaThemes.Entry]()
  private let selectionPopup = NSPopUpButton(frame: .zero, pullsDown: false)
  private let lightPopup = NSPopUpButton(frame: .zero, pullsDown: false)
  private let darkPopup = NSPopUpButton(frame: .zero, pullsDown: false)
  private var autoRow: NSView?
  private var preview: NovaPreviewCard?
  private let removeButton = NSButton(title: "删除", target: nil, action: nil)
  private let message = NovaUI.wrapping("", width: NovaUI.contentWidth)
  private var observer: NSObjectProtocol?
  private var appearanceObservation: NSKeyValueObservation?

  private var shownID: String {
    NovaThemes.selection == NovaThemes.auto ? (NovaThemes.systemDark ? NovaThemes.darkID : NovaThemes.lightID) : NovaThemes.selection
  }

  override func build() {
    selectionPopup.onAction { control in
      if let id = (control as? NSPopUpButton)?.selectedItem?.representedObject as? String, id != NovaThemes.selection {
        NovaThemes.selection = id
      }
    }
    lightPopup.onAction { control in
      if let id = (control as? NSPopUpButton)?.selectedItem?.representedObject as? String, id != NovaThemes.lightID {
        NovaThemes.lightID = id
      }
    }
    darkPopup.onAction { control in
      if let id = (control as? NSPopUpButton)?.selectedItem?.representedObject as? String, id != NovaThemes.darkID {
        NovaThemes.darkID = id
      }
    }
    stack.addArrangedSubview(NovaUI.hstack([NovaUI.fixedWidth(NovaUI.label("主题"), 60), NovaUI.fixedWidth(selectionPopup, 220)],
                                           alignment: .centerY))
    let autoRow = NovaUI.hstack([NovaUI.fixedWidth(NovaUI.label("浅色时"), 60), NovaUI.fixedWidth(lightPopup, 150),
                                 NovaUI.label("深色时"), NovaUI.fixedWidth(darkPopup, 150)], alignment: .centerY)
    autoRow.setCustomSpacing(20, after: autoRow.arrangedSubviews[1])
    stack.addArrangedSubview(autoRow)
    self.autoRow = autoRow
    let preview = NovaPreviewCard(theme: NovaThemes.theme(id: shownID))
    stack.addFullWidth(preview)
    self.preview = preview

    removeButton.bezelStyle = .rounded
    removeButton.onAction { [weak self] _ in self?.remove() }
    stack.addFullWidth(NovaUI.hstack([
      NovaUI.button("编辑…") { [weak self] _ in self?.edit() },
      NovaUI.button("复制成新主题…") { [weak self] _ in self?.duplicate() },
      removeButton,
      NovaUI.spacer(),
      NovaUI.button("导入…") { [weak self] _ in self?.importTheme() },
      NovaUI.button("导出…") { [weak self] _ in self?.exportTheme() }
    ], alignment: .centerY))
    message.isHidden = true
    stack.addArrangedSubview(message)
    stack.addArrangedSubview(NovaUI.wrapping("主题包括颜色、字体、字号和形状。主题文件在设置文件夹的 nova_themes 里，也可以直接用编辑器改。",
                                             width: NovaUI.contentWidth, font: NovaUI.calloutFont))
    refresh()
    // 主题列表只在主题变了（选、存、删、导入）时重读，切页时不读。
    observer = NotificationCenter.default.addObserver(forName: NovaThemes.changed, object: nil, queue: .main) { [weak self] _ in
      self?.refresh()
    }
    // 跟随系统时，系统深浅色变了换预览。
    appearanceObservation = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
      DispatchQueue.main.async { self?.refresh(reloadList: false) }
    }
  }

  override func willOpen() {
    message.stringValue = ""
    message.isHidden = true
    refresh()
  }

  private func refresh(reloadList: Bool = true) {
    if reloadList { entries = NovaThemes.list() }
    let selection = NovaThemes.selection
    fill(selectionPopup, [(NovaThemes.auto, "跟随系统")], entries.map { ($0.id, $0.name) }, selected: selection)
    fill(lightPopup, entries.filter { !$0.dark }.map { ($0.id, $0.name) }, entries.filter(\.dark).map { ($0.id, $0.name) },
         selected: NovaThemes.lightID)
    fill(darkPopup, entries.filter(\.dark).map { ($0.id, $0.name) }, entries.filter { !$0.dark }.map { ($0.id, $0.name) },
         selected: NovaThemes.darkID)
    let id = shownID
    preview?.update(NovaThemes.theme(id: id))
    if let entry = entries.first(where: { $0.id == id }), entry.user {
      removeButton.title = entry.overridesBuiltIn ? "恢复自带" : "删除"
      removeButton.isHidden = false
    } else {
      removeButton.isHidden = true
    }
    autoRow?.isHidden = selection != NovaThemes.auto
    refit()
  }

  /// 下拉菜单：上面一组、分隔线、下面一组。
  private func fill(_ popup: NSPopUpButton, _ first: [(String, String)], _ second: [(String, String)], selected: String) {
    popup.removeAllItems()
    for (index, group) in [first, second].enumerated() where !group.isEmpty {
      if index == 1 && !first.isEmpty { popup.menu?.addItem(.separator()) }
      for (id, name) in group {
        let item = NSMenuItem(title: name, action: nil, keyEquivalent: "")
        item.representedObject = id
        popup.menu?.addItem(item)
      }
    }
    if let item = popup.itemArray.first(where: { $0.representedObject as? String == selected }) { popup.select(item) }
  }

  private func show(_ text: String) {
    if message.currentEditor() != nil { message.abortEditing() }
    message.stringValue = text
    message.isHidden = text.isEmpty
    refit()
  }

  private func edit() {
    let id = shownID
    NovaThemeEditorWindow.open(theme: NovaThemes.theme(id: id).copy(), id: id)
  }

  private func duplicate() {
    let theme = NovaThemes.theme(id: shownID).copy()
    theme["name"] = theme.name + " 副本"
    theme["author"] = ""
    NovaThemeEditorWindow.open(theme: theme, id: NovaThemes.freeID(base: "custom"))
  }

  private func remove() {
    guard let entry = entries.first(where: { $0.id == shownID }), entry.user else { return }
    let alert = NSAlert()
    alert.messageText = entry.overridesBuiltIn ? "把「\(entry.name)」恢复成自带的样子？" : "删除主题「\(entry.name)」？"
    alert.informativeText = "会删掉设置文件夹里的 nova_themes/\(entry.id).yaml。"
    alert.addButton(withTitle: entry.overridesBuiltIn ? "恢复" : "删除").hasDestructiveAction = true
    alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
    // 挂在设置窗口上的 sheet：输入法进程里 runModal 的对话框不会到最前面。
    guard let window = view.window else { return }
    alert.beginSheetModal(for: window) { response in
      if response == .alertFirstButtonReturn { NovaThemes.delete(id: entry.id) }
    }
  }

  private func importTheme() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [UTType(filenameExtension: "yaml") ?? .plainText, UTType(filenameExtension: "yml") ?? .plainText]
    panel.message = "选一个 Nova 星语的主题文件（.yaml）"
    guard panel.runModal() == .OK, let url = panel.url else { return }
    guard let theme = NovaTheme.load(path: url.path) else {
      show("读不了 \(url.lastPathComponent)。")
      return
    }
    let id = NovaThemes.freeID(base: url.deletingPathExtension().lastPathComponent)
    NovaThemes.save(theme, id: id)
    NovaThemes.selection = id
    let skipped = theme.parseProblems
    show("已导入「\(theme.name)」并选用。" + (skipped.isEmpty ? "" : "跳过了 \(skipped.count) 行不认识的设置。"))
  }

  private func exportTheme() {
    let id = shownID
    let theme = NovaThemes.theme(id: id)
    let panel = NSSavePanel()
    panel.nameFieldStringValue = "\(id).yaml"
    panel.allowedContentTypes = [UTType(filenameExtension: "yaml") ?? .plainText]
    guard panel.runModal() == .OK, let url = panel.url else { return }
    show(theme.save(path: url.path) ? "已导出到 \(url.path)。" : "导出失败。")
  }
}

// MARK: - 编辑器

final class NovaThemeEditorWindow: NSObject, NSWindowDelegate {
  private static var open = [NovaThemeEditorWindow]()
  private let window: NSWindow
  private let model: NovaThemeModel
  private let preview: NovaPreviewCard
  private let problems = NovaUI.vstack([], spacing: 4)
  private var rows = [NovaThemeFieldRow]()
  private static let rightWidth: CGFloat = 440

  static func open(theme: NovaTheme, id: String) {
    let window = prepare(theme: theme, id: id)
    NSApp.activate(ignoringOtherApps: true)
    window.makeKeyAndOrderFront(nil)
  }

  /// 建好编辑器窗口，不显示。--settings-preview editor 也用它。
  static func prepare(theme: NovaTheme, id: String) -> NSWindow {
    let editor = NovaThemeEditorWindow(theme: theme, id: id)
    open.append(editor)
    return editor.window
  }

  private static let groups: [(String, [NovaUIThemeField])] = {
    var order = [String]()
    var map = [String: [NovaUIThemeField]]()
    for field in NovaTheme.fields {
      let group = String(cString: field.group)
      if map[group] == nil { order.append(group) }
      map[group, default: []].append(field)
    }
    return order.map { ($0, map[$0]!) }
  }()

  private init(theme: NovaTheme, id: String) {
    model = NovaThemeModel(theme: theme, id: id)
    preview = NovaPreviewCard(theme: theme)
    window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 640),
                      styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    super.init()
    window.title = "编辑主题"
    window.isReleasedWhenClosed = false
    window.level = .floating
    window.delegate = self
    window.contentMinSize = NSSize(width: 860, height: 600)
    window.contentView = makeContent()
    updatePreview()
    window.center()
  }

  private func makeContent() -> NSView {
    let root = NSView()
    // 左边：按分组列出全部字段，滚动。
    let fields = NovaUI.vstack([], spacing: 18)
    fields.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
    for (group, items) in Self.groups {
      let rows = items.map { NovaThemeFieldRow(model: model, field: $0) { [weak self] in self?.updatePreview() } }
      self.rows += rows
      fields.addArrangedSubview(NovaUI.vstack([NovaUI.headline(group)] + rows, spacing: 8))
    }
    let left = NovaUI.scrolling(fields)
    let divider = NSBox()
    divider.boxType = .separator
    // 右边：预览、颜色检查、存放位置，底部是按钮。
    let right = NovaUI.vstack([NovaUI.headline("预览")], spacing: 12)
    right.addFullWidth(preview)
    right.addArrangedSubview(problems)
    right.addArrangedSubview(NovaUI.wrapping("存在设置文件夹的 nova_themes/\(model.id).yaml。", width: Self.rightWidth, font: NovaUI.calloutFont))
    let cancel = NovaUI.button("取消") { [weak self] _ in self?.window.close() }
    cancel.keyEquivalent = "\u{1b}"
    let save = NovaUI.button("存储并使用") { [weak self] _ in self?.save() }
    save.keyEquivalent = "\r"
    let buttons = NovaUI.hstack([cancel, save], alignment: .centerY)
    for view in [left, divider, right, buttons] {
      view.translatesAutoresizingMaskIntoConstraints = false
      root.addSubview(view)
    }
    NSLayoutConstraint.activate([
      left.topAnchor.constraint(equalTo: root.topAnchor), left.bottomAnchor.constraint(equalTo: root.bottomAnchor),
      left.leadingAnchor.constraint(equalTo: root.leadingAnchor), left.widthAnchor.constraint(equalToConstant: 420),
      divider.topAnchor.constraint(equalTo: root.topAnchor), divider.bottomAnchor.constraint(equalTo: root.bottomAnchor),
      divider.leadingAnchor.constraint(equalTo: left.trailingAnchor), divider.widthAnchor.constraint(equalToConstant: 1),
      right.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
      right.leadingAnchor.constraint(equalTo: divider.trailingAnchor, constant: 16),
      right.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
      right.bottomAnchor.constraint(lessThanOrEqualTo: buttons.topAnchor, constant: -12),
      buttons.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
      buttons.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16)
    ])
    return root
  }

  private func updatePreview() {
    preview.update(model.theme)
    problems.arrangedSubviews.forEach { $0.removeFromSuperview() }
    if model.problems.isEmpty {
      problems.addArrangedSubview(NovaUI.hstack([NovaUI.symbol("checkmark.circle", color: .secondaryLabelColor),
                                                 NovaUI.label("颜色都看得清。", color: .secondaryLabelColor)], spacing: 6))
    } else {
      for problem in model.problems {
        problems.addArrangedSubview(NovaUI.hstack([NovaUI.symbol("exclamationmark.triangle", color: .systemOrange),
                                                   NovaUI.wrapping(problem, width: Self.rightWidth - 24, color: .systemOrange)], spacing: 6))
      }
    }
  }

  private func save() {
    guard NovaThemes.save(model.theme, id: model.id) else {
      let alert = NSAlert()
      alert.messageText = "存不了主题文件"
      alert.informativeText = NovaThemes.userPath(id: model.id)
      alert.beginSheetModal(for: window)
      return
    }
    // 跟随系统时，存到和主题深浅对应的那一边；否则直接选用它。
    if NovaThemes.selection == NovaThemes.auto {
      if model.theme.dark { NovaThemes.darkID = model.id } else { NovaThemes.lightID = model.id }
    } else {
      NovaThemes.selection = model.id
    }
    window.close()
  }

  func windowWillClose(_ notification: Notification) {
    Self.open.removeAll { $0 === self }
  }
}

final class NovaThemeModel: ObservableObject {
  let theme: NovaTheme
  let id: String
  @Published var revision = 0
  @Published var problems: [String]

  init(theme: NovaTheme, id: String) {
    self.theme = theme
    self.id = id
    problems = theme.problems
  }

  func value(_ key: String) -> String { theme[key] }

  func set(_ key: String, _ value: String) {
    guard theme[key] != value else { return }
    theme[key] = value
    problems = theme.problems
    revision += 1
  }
}

// 编辑器里的一个字段：名字、控件（滑块、分段、颜色、文字）、说明。
private final class NovaThemeFieldRow: NSStackView, NSMenuDelegate {
  private let model: NovaThemeModel
  private let field: NovaUIThemeField
  private let changed: () -> Void
  private var key: String { String(cString: field.key) }
  private var valueLabel: NSTextField?
  private var textField: NSTextField?
  private var fontsLoaded = false
  private var observer: NSObjectProtocol?

  init(model: NovaThemeModel, field: NovaUIThemeField, changed: @escaping () -> Void) {
    self.model = model
    self.field = field
    self.changed = changed
    super.init(frame: .zero)
    orientation = .horizontal
    alignment = .firstBaseline
    spacing = 10
    let note = String(cString: field.note)
    var column: [NSView] = [control()]
    if !note.isEmpty { column.append(NovaUI.wrapping(note, width: 270, font: NovaUI.captionFont)) }
    addArrangedSubview(NovaUI.fixedWidth(NovaUI.label(String(cString: field.label)), 96))
    addArrangedSubview(NovaUI.vstack(column, spacing: 2))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  private func set(_ value: String) {
    model.set(key, value)
    changed()
  }

  private func control() -> NSView {
    let key = self.key
    switch field.kind {
    case NOVA_THEME_NUMBER:
      let slider = NSSlider(value: Double(model.value(key)) ?? field.min, minValue: field.min, maxValue: field.max, target: nil, action: nil)
      slider.isContinuous = true
      let value = NovaUI.label(model.value(key), font: .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular))
      value.alignment = .right
      valueLabel = value
      let step = field.step
      slider.onAction { [weak self] control in
        let raw = (control as? NSSlider)?.doubleValue ?? 0
        self?.set(Self.format((raw / step).rounded() * step))
        self?.valueLabel?.stringValue = self?.model.value(key) ?? ""
      }
      return NovaUI.hstack([NovaUI.fixedWidth(slider, 200), NovaUI.fixedWidth(value, 40)], alignment: .centerY)
    case NOVA_THEME_CHOICE:
      let choices = String(cString: field.choices).split(separator: ",").map(String.init)
      let control = NSSegmentedControl(labels: choices.map(Self.choiceName), trackingMode: .selectOne, target: nil, action: nil)
      control.selectedSegment = choices.firstIndex(of: model.value(key)) ?? -1
      control.onAction { [weak self] control in
        let index = (control as? NSSegmentedControl)?.selectedSegment ?? -1
        if choices.indices.contains(index) { self?.set(choices[index]) }
      }
      return NovaUI.fixedWidth(control, CGFloat(max(160, choices.count * 64)))
    case NOVA_THEME_COLOR:
      let well = NSColorWell()
      if #available(macOS 14.0, *) { well.supportsAlpha = false }
      well.color = Self.color(model.value(key))
      let hex = NovaUI.label(model.value(key), font: .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular),
                             color: .secondaryLabelColor)
      well.onAction { [weak self] control in
        guard let color = (control as? NSColorWell)?.color else { return }
        self?.set(Self.hex(color))
        hex.stringValue = self?.model.value(key) ?? ""
      }
      well.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([well.widthAnchor.constraint(equalToConstant: 44), well.heightAnchor.constraint(equalToConstant: 24)])
      return NovaUI.hstack([well, hex], alignment: .centerY)
    default:
      let text = NSTextField(string: model.value(key))
      textField = text
      observer = NotificationCenter.default.addObserver(forName: NSControl.textDidChangeNotification, object: text, queue: .main) { [weak self] _ in
        self?.set(text.stringValue)
      }
      var views: [NSView] = [NovaUI.fixedWidth(text, key.hasPrefix("font/") ? 200 : 270)]
      if key.hasPrefix("font/") {
        // 「选…」菜单：系统字体和本机的全部字体家族，第一次打开时才列。
        let menu = NSPopUpButton(frame: .zero, pullsDown: true)
        menu.addItem(withTitle: "选…")
        menu.menu?.delegate = self
        views.append(menu)
      }
      return NovaUI.hstack(views, alignment: .centerY)
    }
  }

  func menuNeedsUpdate(_ menu: NSMenu) {
    guard !fontsLoaded else { return }
    fontsLoaded = true
    let items = [NSMenuItem(title: "系统字体", action: nil, keyEquivalent: "")]
      + NSFontManager.shared.availableFontFamilies.map { NSMenuItem(title: $0, action: nil, keyEquivalent: "") }
    for (index, item) in items.enumerated() {
      item.target = self
      item.action = #selector(pickFont(_:))
      item.representedObject = index == 0 ? "" : item.title
      menu.addItem(item)
      if index == 0 { menu.addItem(.separator()) }
    }
  }

  @objc private func pickFont(_ item: NSMenuItem) {
    let family = item.representedObject as? String ?? ""
    textField?.stringValue = family
    set(family)
  }

  private static func choiceName(_ choice: String) -> String {
    switch choice {
    case "dark": "深色"
    case "light": "浅色"
    case "auto": "自动"
    case "panel": "整窗"
    case "main_row": "主行"
    case "top": "固定在上"
    case "bar": "粗条"
    case "line": "细线"
    case "dot": "圆点"
    case "none": "无"
    case "rounded": "圆角"
    case "square": "直角"
    case "space": "空白"
    case "apostrophe": "撇号"
    case "invert": "反色"
    case "underline": "下划线"
    case "dashed": "虚线框"
    case "solid": "无虚线"
    default: choice
    }
  }

  private static func format(_ value: Double) -> String {
    String(format: "%g", (value * 100).rounded() / 100)
  }

  private static func color(_ hex: String) -> NSColor {
    var value: UInt64 = 0
    let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
    guard Scanner(string: digits).scanHexInt64(&value), digits.count == 6 || digits.count == 8 else { return .black }
    let rgba = digits.count == 8 ? value : (value << 8) | 0xff
    return NSColor(srgbRed: CGFloat((rgba >> 24) & 0xff) / 255, green: CGFloat((rgba >> 16) & 0xff) / 255,
                   blue: CGFloat((rgba >> 8) & 0xff) / 255, alpha: CGFloat(rgba & 0xff) / 255)
  }

  private static func hex(_ color: NSColor) -> String {
    guard let srgb = color.usingColorSpace(.sRGB) else { return "#000000" }
    func byte(_ value: CGFloat) -> Int { Int((max(0, min(1, value)) * 255).rounded()) }
    return String(format: "#%02x%02x%02x", byte(srgb.redComponent), byte(srgb.greenComponent), byte(srgb.blueComponent))
  }
}
