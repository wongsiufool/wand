//
//  PanelDiagramView.swift
//  Wand
//
//  The remote diagram of the panel (design v23 ①, ARCH-08)
//

import AppKit
import WandCore

/// Draws the remote of the selected outline with a label per key (single and double click),
/// scaled by `DiagramLayout` to the space it gets. Mouse, keyboard (Tab / Shift-Tab in a fixed
/// order, arrows spatially, Space / Return to change the action) and VoiceOver (one button
/// element per key) all select keys through the same layout.
final class PanelDiagramView: NSView {
    /// What a key's label shows.
    struct Label {
        var single: String
        var double: String?
        var isEmpty: Bool
        /// FEAT-01: the click / double click is held ("Hold") or repeated ("Repeat").
        var singleTag: ActionHold.Tag? = nil
        var doubleTag: ActionHold.Tag? = nil
        /// FEAT-02, in an app profile: the key overrides something (accent dot), or inherits
        /// everything ("Inherited" tag); per chip, whether it shows an inherited value (dashed).
        var marker: Marker = .none
        var singleInherited = false
        var doubleInherited = false
        /// FEAT-10: a fixed value shown with a lock ("System Volume").
        var locked = false
    }

    enum Marker { case none, overridden, inherited }

    var outline: RemoteOutline = .gen23 { didSet { if outline != oldValue { relayout() } } }
    var selectedKey: String? { didSet { if selectedKey != oldValue { needsDisplay = true; announceSelection() } } }
    /// Key → label text; read on every draw.
    var labelProvider: ((String) -> Label)?
    var onSelect: ((String) -> Void)?
    /// Space / Return / double-click: change the selected key's action.
    var onActivate: ((String) -> Void)?

    private(set) var layout = DiagramLayout(geometry: RemoteGeometry.of(.gen23), contentSize: .zero)
    /// "The window is small — switch to the list" leads the legend.
    private var showsHint = false
    private var elements: [String: DiagramKeyElement] = [:]

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        relayout()
    }

    func relayout() {
        // P5: the legend wraps to a second line when the hint plus the items do not fit, which
        // reserves 18 more and recomputes s; P4: the hint shows only when the result overflows.
        let geometry = RemoteGeometry.of(outline)
        var candidate = DiagramLayout(geometry: geometry, contentSize: bounds.size)
        var hint = candidate.overflows
        if legendLines(for: candidate, hint: hint).count > 1 {
            candidate = DiagramLayout(geometry: geometry, contentSize: bounds.size, legendLines: 2)
            hint = candidate.overflows
        }
        layout = candidate
        showsHint = hint
        needsDisplay = true
        NSAccessibility.post(element: self, notification: .layoutChanged)
    }

    /// Labels changed (a hold tag may add or remove a legend entry, so the legend is re-fitted).
    func reload() {
        relayout()
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        let g = layout.geometry
        drawRemote(g)
        for callout in g.callouts { drawCallout(callout) }
        drawRingGroup()
        drawLegend()
        if window?.firstResponder === self, let key = selectedKey {
            NSColor.keyboardFocusIndicatorColor.setStroke()
            let path = NSBezierPath(roundedRect: layout.accessibilityFrame(for: key).insetBy(dx: -3, dy: -3), xRadius: 8, yRadius: 8)
            path.lineWidth = 2
            path.setLineDash([3, 3], count: 2, phase: 0)
            path.stroke()
        }
    }

    private func drawRemote(_ g: RemoteGeometry) {
        let body = layout.remoteFrame
        let radius = g.cornerRadius * layout.scale
        let shape = NSBezierPath(roundedRect: body, xRadius: radius, yRadius: radius)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(isDark ? 0.5 : 0.16)
        shadow.shadowBlurRadius = 18
        shadow.shadowOffset = NSSize(width: 0, height: -8)
        shadow.set()
        if g.outline == .gen1 {
            NSColor(srgbRed: 0.09, green: 0.09, blue: 0.10, alpha: 1).setFill()
            shape.fill()
        } else {
            let top = isDark ? NSColor(srgbRed: 0.78, green: 0.78, blue: 0.80, alpha: 1) : NSColor(srgbRed: 0.89, green: 0.90, blue: 0.91, alpha: 1)
            let bottom = isDark ? NSColor(srgbRed: 0.68, green: 0.69, blue: 0.71, alpha: 1) : NSColor(srgbRed: 0.80, green: 0.81, blue: 0.82, alpha: 1)
            NSGradient(starting: top, ending: bottom)?.draw(in: shape, angle: -90)
        }
        NSGraphicsContext.restoreGraphicsState()
        // The remote keeps its real colors in dark mode; the dark 1st gen gets a 1 pt edge.
        let edge = g.outline == .gen1 ? NSColor(white: isDark ? 0.30 : 0.18, alpha: 1) : NSColor(srgbRed: 0.64, green: 0.65, blue: 0.67, alpha: 1)
        edge.setStroke()
        shape.lineWidth = 1
        shape.stroke()

        if g.outline == .gen1 {
            NSColor(white: 0.17, alpha: 1).setFill()
            NSBezierPath(roundedRect: layout.rect(g.touchArea), xRadius: 20 * layout.scale, yRadius: 20 * layout.scale).fill()
        } else {
            NSColor(white: 0.08, alpha: 1).setFill()
            NSBezierPath(ovalIn: layout.rect(g.touchArea)).fill()
        }
        for key in g.keys { drawKey(key) }
    }

    private func drawKey(_ shape: RemoteKeyShape) {
        let rect = layout.rect(shape.rect)
        let selected = shape.key == selectedKey
        let keyFill = layout.geometry.outline == .gen1 ? NSColor(white: 0.05, alpha: 1) : NSColor(white: 0.11, alpha: 1)
        let glyphColor = NSColor(white: 0.96, alpha: 1)
        var outlinePath: NSBezierPath?
        switch shape.kind {
        case .round:
            keyFill.setFill()
            let path = NSBezierPath(ovalIn: rect)
            path.fill()
            outlinePath = path
            drawGlyph(for: shape.key, in: rect, color: glyphColor)
        case .side:
            NSColor(srgbRed: 0.64, green: 0.65, blue: 0.67, alpha: 1).setFill()
            let path = NSBezierPath(roundedRect: rect, xRadius: rect.width / 2, yRadius: rect.width / 2)
            path.fill()
            outlinePath = path
        case .rockerTop, .rockerBottom:
            let pill = layout.rect(shape.kind == .rockerTop
                ? CGRect(x: shape.rect.minX, y: shape.rect.minY, width: shape.rect.width, height: shape.rect.height * 2)
                : CGRect(x: shape.rect.minX, y: shape.rect.minY - shape.rect.height, width: shape.rect.width, height: shape.rect.height * 2))
            let pillPath = NSBezierPath(roundedRect: pill, xRadius: pill.width / 2, yRadius: pill.width / 2)
            if shape.kind == .rockerTop {
                keyFill.setFill()
                pillPath.fill()
            }
            if selected {
                NSGraphicsContext.saveGraphicsState()
                pillPath.addClip()
                NSColor.controlAccentColor.setFill()
                rect.fill()
                NSGraphicsContext.restoreGraphicsState()
            }
            drawText(shape.kind == .rockerTop ? "+" : "−", in: rect, size: 22 * max(layout.scale, 0.8), weight: .light, color: glyphColor)
        case .ring:
            if selected {
                NSColor.controlAccentColor.setFill()
                NSBezierPath(ovalIn: rect).fill()
            }
            let arrow = ["dpadUp": "▲", "dpadDown": "▼", "dpadLeft": "◀", "dpadRight": "▶"][shape.key] ?? ""
            drawText(arrow, in: rect, size: 9, weight: .regular, color: NSColor.white.withAlphaComponent(selected ? 1 : 0.55))
        case .center:
            if layout.geometry.outline == .gen1 {
                NSColor.white.withAlphaComponent(0.28).setStroke()
                let path = NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5))
                path.setLineDash([3, 3], count: 2, phase: 0)
                path.stroke()
            } else {
                NSColor(white: 0.14, alpha: 1).setFill()
                NSBezierPath(ovalIn: rect).fill()
            }
            drawText(tr("canvas.click"), in: rect, size: 10, weight: .regular, color: NSColor.white.withAlphaComponent(0.6))
            outlinePath = NSBezierPath(ovalIn: rect)
        }
        // Selection: a 3 pt accent ring (the rocker halves and ring clicks are filled instead).
        if selected, let path = outlinePath {
            NSColor.controlAccentColor.setStroke()
            path.lineWidth = 3
            path.stroke()
        }
    }

    private func drawGlyph(for key: String, in rect: CGRect, color: NSColor) {
        let symbols = ["power": "power", "menu": layout.geometry.outline == .gen1 ? "" : "chevron.left",
                       "tv": "tv", "playPause": "playpause.fill", "mute": "speaker.slash.fill",
                       "siri": "mic.fill"]
        if key == "menu", layout.geometry.outline == .gen1 {
            drawText("MENU", in: rect, size: 8.5, weight: .semibold, color: color)
            return
        }
        guard let name = symbols[key], !name.isEmpty,
              let image = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return }
        let side = key == "power" ? rect.width * 0.5 : min(18, rect.width * 0.4)
        let config = NSImage.SymbolConfiguration(pointSize: side, weight: .medium)
        guard let symbol = image.withSymbolConfiguration(config) else { return }
        let tinted = NSImage(size: symbol.size, flipped: false) { r in
            symbol.draw(in: r)
            color.set()
            r.fill(using: .sourceAtop)
            return true
        }
        let size = symbol.size
        tinted.draw(in: CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height),
                    from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    private func drawCallout(_ callout: RemoteCallout) {
        let selected = callout.key == selectedKey
        let leader = layout.leader(callout)
        drawLeader(from: leader.from, to: leader.to, selected: selected)
        let frame = layout.labelFrame(callout)
        let label = labelProvider?(callout.key) ?? Label(single: "", double: nil, isEmpty: true)
        drawLabelBlock(name: keyName(callout.key), label: label, in: frame, alignRight: callout.side == .left, selected: selected)
    }

    private func drawRingGroup() {
        let block = layout.ringLabelFrame
        let selected = RemoteGeometry.ringKeys.contains(selectedKey ?? "")
        let leader = layout.ringLeader
        drawLeader(from: leader.from, to: leader.to, selected: selected)
        let bracket = NSBezierPath()
        let bx = layout.leftLabelEdge + 4, by = leader.from.y - 50
        bracket.move(to: CGPoint(x: bx, y: by))
        bracket.line(to: CGPoint(x: bx + 6, y: by))
        bracket.line(to: CGPoint(x: bx + 6, y: by + 100))
        bracket.line(to: CGPoint(x: bx, y: by + 100))
        (selected ? NSColor.controlAccentColor : NSColor.tertiaryLabelColor).setStroke()
        bracket.lineWidth = 1
        bracket.stroke()
        let title = tr(layout.geometry.outline == .gen1 ? "panel.ring.gen1" : "panel.ring")
        drawString(title, at: CGRect(x: block.minX, y: block.minY, width: block.width, height: 16), size: 11.5,
                   weight: .medium, color: WandColors.secondaryText, alignRight: true)
        let arrows = ["↑", "↓", "←", "→"]
        for (i, key) in RemoteGeometry.ringKeys.enumerated() {
            let row = layout.ringRowFrame(i)
            let label = labelProvider?(key) ?? Label(single: "", double: nil, isEmpty: true)
            let isSel = key == selectedKey
            let chipWidth = chipSize(label.single, tag: label.singleTag).width
            let chip = CGRect(x: row.maxX - chipWidth, y: row.minY, width: chipWidth, height: 22)
            drawChip(label.single, prefix: nil, tag: label.singleTag, in: chip,
                     style: label.isEmpty ? .empty : label.singleInherited ? .inherited : (isSel ? .selected : .normal))
            let name = "\(arrows[i]) \(keyName(key))"
            let nameRect = CGRect(x: row.minX, y: row.minY + 3, width: chip.minX - row.minX - 6, height: 16)
            drawString(name, at: nameRect, size: 11.5,
                       weight: isSel ? .semibold : .medium, color: isSel ? WandColors.accentText : WandColors.secondaryText, alignRight: true)
            if label.marker == .overridden {
                let w = (name as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11.5, weight: isSel ? .semibold : .medium)]).width
                drawOverrideDot(at: CGPoint(x: nameRect.maxX - w - 9, y: nameRect.midY))
            }
        }
    }

    private func drawLeader(from: CGPoint, to: CGPoint, selected: Bool) {
        let color = selected ? NSColor.controlAccentColor : NSColor.tertiaryLabelColor
        color.setFill()
        let x0 = min(from.x, to.x), x1 = max(from.x, to.x)
        CGRect(x: x0, y: from.y - (selected ? 1 : 0.5), width: x1 - x0, height: selected ? 2 : 1).fill()
        let dot = NSBezierPath(ovalIn: CGRect(x: to.x - 3, y: to.y - 3, width: 6, height: 6))
        NSColor.windowBackgroundColor.setStroke()
        dot.lineWidth = 1.5
        dot.stroke()
        dot.fill()
    }

    private enum ChipStyle { case normal, selected, empty, inherited, locked }

    private static let inheritedTagFont = NSFont.systemFont(ofSize: 10)

    /// Design ③: a 6 pt accent dot before the name of a key with an override.
    private func drawOverrideDot(at center: CGPoint) {
        NSColor.controlAccentColor.setFill()
        NSBezierPath(ovalIn: CGRect(x: center.x - 3, y: center.y - 3, width: 6, height: 6)).fill()
    }

    /// Design ③: the small bordered "Inherited" tag before the name of a key that overrides
    /// nothing. Returns its width.
    @discardableResult
    private func drawInheritedTag(x: CGFloat, midY: CGFloat) -> CGFloat {
        let text = tr("profile.inherited") as NSString
        let attrs: [NSAttributedString.Key: Any] = [.font: Self.inheritedTagFont, .foregroundColor: WandColors.secondaryText]
        let size = text.size(withAttributes: attrs)
        let rect = CGRect(x: x, y: midY - 7, width: ceil(size.width + 6), height: 14)
        let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4)
        NSColor.separatorColor.setStroke()
        path.lineWidth = 1
        path.stroke()
        text.draw(at: CGPoint(x: rect.minX + 3, y: rect.midY - size.height / 2), withAttributes: attrs)
        return rect.width
    }

    private static func inheritedTagWidth() -> CGFloat {
        ceil((tr("profile.inherited") as NSString).size(withAttributes: [.font: inheritedTagFont]).width + 6)
    }

    private func drawLabelBlock(name: String, label: Label, in frame: CGRect, alignRight: Bool, selected: Bool) {
        let nameFont = NSFont.systemFont(ofSize: 11.5, weight: selected ? .semibold : .medium)
        let nameWidth = min((name as NSString).size(withAttributes: [.font: nameFont]).width, frame.width)
        // The marker sits before the name, on the leader's side (left of it either way).
        let markerWidth: CGFloat = label.marker == .overridden ? 11 : label.marker == .inherited ? Self.inheritedTagWidth() + 5 : 0
        let nameRect = alignRight
            ? CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: 16)
            : CGRect(x: frame.minX + markerWidth, y: frame.minY, width: frame.width - markerWidth, height: 16)
        drawString(name, at: nameRect, size: 11.5,
                   weight: selected ? .semibold : .medium, color: selected ? WandColors.accentText : WandColors.secondaryText,
                   alignRight: alignRight)
        let markerX = alignRight ? frame.maxX - nameWidth - markerWidth : frame.minX
        switch label.marker {
        case .overridden: drawOverrideDot(at: CGPoint(x: markerX + 3, y: frame.minY + 8.5))
        case .inherited: drawInheritedTag(x: markerX, midY: frame.minY + 8.5)
        case .none: break
        }
        let style: ChipStyle = label.locked ? .locked : label.isEmpty ? .empty : label.singleInherited ? .inherited : (selected ? .selected : .normal)
        var chips: [(String, String?, ActionHold.Tag?, ChipStyle)] = [(label.single, nil, label.singleTag, style)]
        if let double = label.double {
            chips.append((double, tr("trigger.double"), label.doubleTag, label.doubleInherited ? .inherited : (selected ? .selected : .normal)))
        }
        var widths = chips.map { chipSize($0.0, prefix: $0.1, tag: $0.2, locked: $0.3 == .locked).width }
        let total = widths.reduce(0, +) + CGFloat(widths.count - 1) * 4
        if total > frame.width, widths.count == 2 { widths[1] = max(40, frame.width - widths[0] - 4) }
        var x = alignRight ? frame.maxX - min(frame.width, widths.reduce(0, +) + CGFloat(widths.count - 1) * 4) : frame.minX
        for (i, chip) in chips.enumerated() {
            let rect = CGRect(x: x, y: frame.minY + 20, width: min(widths[i], frame.width), height: 22)
            drawChip(chip.0, prefix: chip.1, tag: chip.2, in: rect, style: chip.3)
            x += widths[i] + 4
        }
    }

    private func chipSize(_ text: String, prefix: String? = nil, tag: ActionHold.Tag? = nil, locked: Bool = false) -> CGSize {
        let w = (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium)]).width + (locked ? 13 : 0)
        let p = prefix.map { ($0 as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 10)]).width + 4 } ?? 0
        let t = tag.map { HoldTagStyle.size(HoldTagStyle.title($0)).width + 5 } ?? 0
        return CGSize(width: ceil(w + p + t + 14), height: 22)
    }

    /// `tag` (FEAT-01) sits at the chip's trailing end; the action title truncates before it.
    private func drawChip(_ text: String, prefix: String?, tag: ActionHold.Tag? = nil, in rect: CGRect, style: ChipStyle) {
        let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        switch style {
        case .normal:
            NSColor.controlBackgroundColor.setFill(); path.fill()
            NSColor.separatorColor.setStroke()
        case .selected:
            NSColor.controlAccentColor.withAlphaComponent(0.12).setFill(); path.fill()
            NSColor.controlAccentColor.setStroke()
        case .empty, .inherited:
            NSColor.separatorColor.setStroke()
            path.setLineDash([3, 2], count: 2, phase: 0)
        case .locked:
            NSColor.separatorColor.setStroke()
        }
        path.lineWidth = 1
        path.stroke()
        var x = rect.minX + 7
        if style == .locked, #available(macOS 11.0, *),
           let lock = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: nil)?
               .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold)) {
            let tinted = NSImage(size: lock.size, flipped: false) { r in
                lock.draw(in: r)
                WandColors.secondaryText.set()
                r.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: CGRect(x: x, y: rect.midY - lock.size.height / 2, width: lock.size.width, height: lock.size.height),
                        from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            x += lock.size.width + 4
        }
        if let prefix = prefix {
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: WandColors.secondaryText]
            let w = (prefix as NSString).size(withAttributes: attrs).width
            (prefix as NSString).draw(at: CGPoint(x: x, y: rect.minY + 5), withAttributes: attrs)
            x += w + 4
        }
        var textEnd = rect.maxX - 6
        if let tag = tag {
            let title = HoldTagStyle.title(tag)
            let tagX = rect.maxX - 4 - HoldTagStyle.size(title).width
            HoldTagStyle.draw(title, x: tagX, midY: rect.midY)
            textEnd = tagX - 5
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let color: NSColor = style == .empty || style == .inherited || style == .locked ? WandColors.secondaryText : .labelColor
        (text as NSString).draw(in: CGRect(x: x, y: rect.minY + 3, width: max(textEnd - x, 0), height: 17),
                                withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: color,
                                                 .paragraphStyle: paragraph])
    }

    private static let legendFont = NSFont.systemFont(ofSize: 11)
    private static let hintFont = NSFont.systemFont(ofSize: 11, weight: .semibold)

    /// One legend entry: text, optionally led by a hold tag; the "too small" hint is bold accent.
    private struct LegendItem {
        var text: String
        var isHint = false
        var tag: ActionHold.Tag?
        /// FEAT-02: led by the override dot.
        var dot = false

        var width: CGFloat {
            let t = (text as NSString).size(withAttributes: [.font: isHint ? PanelDiagramView.hintFont : PanelDiagramView.legendFont]).width
            return t + (tag.map { HoldTagStyle.size(HoldTagStyle.title($0)).width + 4 } ?? 0) + (dot ? 11 : 0)
        }
    }

    private func legendItems() -> [LegendItem] {
        var parts: [LegendItem] = []
        let keys = RemoteGeometry.of(outline).callouts.map(\.key) + RemoteGeometry.ringKeys
        let labels = keys.filter { !PanelKeyName.isLocked($0) }.compactMap { labelProvider?($0) }.filter { !$0.locked }
        // FEAT-02, in an app profile: how many keys it overrides and how many it inherits.
        if labels.contains(where: { $0.marker != .none }) {
            let overridden = labels.filter { $0.marker == .overridden }.count
            parts.append(LegendItem(text: String(format: tr("panel.legend.overrides"), overridden), dot: true))
            parts.append(LegendItem(text: String(format: tr("panel.legend.inherits"), labels.count - overridden)))
        }
        parts.append(LegendItem(text: tr("panel.legend.center")))
        if outline == .gen1 { parts.append(LegendItem(text: tr("panel.legend.gen1"))) }
        // FEAT-01: the tags are explained once a key uses them.
        let tags = Set(labels.flatMap { [$0.singleTag, $0.doubleTag].compactMap { $0 } })
        if tags.contains(.hold) { parts.append(LegendItem(text: tr("panel.legend.hold"), tag: .hold)) }
        if tags.contains(.repeating) { parts.append(LegendItem(text: tr("panel.legend.repeat"), tag: .repeating)) }
        parts.append(LegendItem(text: tr("panel.legend.keys")))
        return parts
    }

    /// The legend split into lines (at most two) that fit `layout`'s width, hint first.
    private func legendLines(for layout: DiagramLayout, hint: Bool) -> [[LegendItem]] {
        var items = legendItems()
        if hint { items.insert(LegendItem(text: tr("panel.legend.tooSmall"), isHint: true), at: 0) }
        let width = layout.legendFrame.width
        var lines: [[LegendItem]] = [[]]
        var used: CGFloat = 0
        for item in items {
            let w = item.width + (lines[lines.count - 1].isEmpty ? 0 : 24)
            if used + w > width, !lines[lines.count - 1].isEmpty, lines.count < 2 {
                lines.append([])
                used = 0
            }
            lines[lines.count - 1].append(item)
            used += item.width + (lines[lines.count - 1].count > 1 ? 24 : 0)
        }
        return lines
    }

    private func drawLegend() {
        let frame = layout.legendFrame
        for (index, line) in legendLines(for: layout, hint: showsHint).prefix(layout.legendLines).enumerated() {
            var x = frame.minX
            let y = frame.minY + CGFloat(index) * DiagramLayout.legendLineHeight
            for item in line {
                let attrs: [NSAttributedString.Key: Any] = [.font: item.isHint ? Self.hintFont : Self.legendFont,
                                                            .foregroundColor: item.isHint ? WandColors.accentText : WandColors.secondaryText]
                let textHeight = (item.text as NSString).size(withAttributes: attrs).height
                var textX = x
                if item.dot {
                    drawOverrideDot(at: CGPoint(x: x + 3, y: y + textHeight / 2))
                    textX += 11
                }
                if let tag = item.tag {
                    let title = HoldTagStyle.title(tag)
                    HoldTagStyle.draw(title, x: x, midY: y + textHeight / 2)
                    textX += HoldTagStyle.size(title).width + 4
                }
                (item.text as NSString).draw(at: CGPoint(x: textX, y: y), withAttributes: attrs)
                x += item.width + 24
            }
        }
    }

    private func drawString(_ text: String, at rect: CGRect, size: CGFloat, weight: NSFont.Weight, color: NSColor, alignRight: Bool) {
        let style = NSMutableParagraphStyle()
        style.alignment = alignRight ? .right : .left
        style.lineBreakMode = .byTruncatingTail
        (text as NSString).draw(in: rect, withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: weight),
                                                           .foregroundColor: color, .paragraphStyle: style])
    }

    private func drawText(_ text: String, in rect: CGRect, size: CGFloat, weight: NSFont.Weight, color: NSColor) {
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color]
        let s = (text as NSString).size(withAttributes: attrs)
        (text as NSString).draw(at: CGPoint(x: rect.midX - s.width / 2, y: rect.midY - s.height / 2), withAttributes: attrs)
    }

    private var isDark: Bool {
        effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    private func keyName(_ key: String) -> String {
        tr(PanelKeyName.stringKey(for: key, outline: outline))
    }

    // MARK: Mouse and keyboard

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        guard let key = layout.key(at: point) else { return }
        onSelect?(key)
        if event.clickCount == 2, !PanelKeyName.isLocked(key) { onActivate?(key) }
    }

    override func becomeFirstResponder() -> Bool {
        needsDisplay = true
        if selectedKey == nil, let first = DiagramNavigation.step(from: nil, forward: true, in: layout.geometry) { onSelect?(first) }
        return true
    }

    override func resignFirstResponder() -> Bool {
        needsDisplay = true
        return true
    }

    override func keyDown(with event: NSEvent) {
        let g = layout.geometry
        switch Int(event.keyCode) {
        case 48:   // Tab
            let forward = !event.modifierFlags.contains(.shift)
            if let next = DiagramNavigation.step(from: selectedKey, forward: forward, in: g) {
                onSelect?(next)
            } else if forward {
                window?.selectNextKeyView(nil)
            } else {
                window?.selectPreviousKeyView(nil)
            }
        case 123: move(.left)
        case 124: move(.right)
        case 125: move(.down)
        case 126: move(.up)
        case 36, 49, 76:   // Return, Space, Enter
            if let key = selectedKey, !PanelKeyName.isLocked(key) { onActivate?(key) }
        default:
            super.keyDown(with: event)
        }
    }

    private func move(_ direction: DiagramNavigation.Direction) {
        guard let key = selectedKey else {
            if let first = DiagramNavigation.step(from: nil, forward: true, in: layout.geometry) { onSelect?(first) }
            return
        }
        if let next = DiagramNavigation.move(from: key, direction, in: layout.geometry) { onSelect?(next) }
    }

    // MARK: Accessibility

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }

    override func accessibilityLabel() -> String? {
        String(format: tr("panel.a11y.diagram"), tr(outline == .gen1 ? "remote.name.a1513" : "remote.name.a2540"))
    }

    override func accessibilityChildren() -> [Any]? {
        let strings = DiagramAccessibilityStrings(single: tr("panel.a11y.single"), singleAndDouble: tr("panel.a11y.double"),
                                                  locked: tr("panel.a11y.locked"))
        let items = DiagramAccessibility.items(layout: layout, strings: strings, name: keyName) { [weak self] key in
            let label = self?.labelProvider?(key)
            return PanelBindingText(single: Self.spoken(label?.single ?? "", tag: label?.singleTag),
                                    double: label?.double.map { Self.spoken($0, tag: label?.doubleTag) })
        }
        return items.map { item in
            let element = elements[item.key] ?? DiagramKeyElement(key: item.key, owner: self)
            elements[item.key] = element
            element.update(item, in: self)
            return element
        }
    }

    /// "Right ⌘ (Hold)" for VoiceOver (FEAT-01).
    static func spoken(_ title: String, tag: ActionHold.Tag?) -> String {
        guard let tag = tag else { return title }
        return String(format: tr("panel.a11y.tagged"), title, HoldTagStyle.title(tag))
    }

    private func announceSelection() {
        guard let key = selectedKey, let element = elements[key] else { return }
        NSAccessibility.post(element: element, notification: .focusedUIElementChanged)
    }

    fileprivate func press(_ key: String) {
        onSelect?(key)
        if !PanelKeyName.isLocked(key) { onActivate?(key) }
    }
}

/// One key of the diagram for VoiceOver: a button whose press selects the key and opens the
/// action picker.
final class DiagramKeyElement: NSAccessibilityElement {
    let key: String
    private weak var owner: PanelDiagramView?
    private var enabled = true

    init(key: String, owner: PanelDiagramView) {
        self.key = key
        self.owner = owner
        super.init()
        setAccessibilityRole(.button)
    }

    func update(_ item: DiagramAccessibilityItem, in view: PanelDiagramView) {
        setAccessibilityLabel(item.label)
        setAccessibilityParent(view)
        enabled = item.isEnabled
        setAccessibilityEnabled(item.isEnabled)
        setAccessibilitySelected(view.selectedKey == key)
        // The view is flipped; parent space is the view's own (unflipped) frame space.
        let r = item.frame
        setAccessibilityFrameInParentSpace(NSRect(x: r.minX, y: view.bounds.height - r.maxY, width: r.width, height: r.height))
    }

    override func accessibilityPerformPress() -> Bool {
        owner?.press(key)
        return true
    }
}
