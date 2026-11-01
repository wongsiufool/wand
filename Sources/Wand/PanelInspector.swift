//
//  PanelInspector.swift
//  Wand
//
//  The panel's inspector: one key, its click and double-click actions, edited in place
//  (design v23 ①, ⑩; replaces the NSAlert dialogs)
//

import AppKit
import Carbon.HIToolbox
import WandCore

/// Click / double-click: the two triggers the inspector edits.
enum PanelTrigger {
    case single, double

    func target(_ key: String) -> MappingTarget { self == .single ? .button(key) : .doubleClick(key) }
}

extension MenuBarManager {
    /// Title of what a trigger is bound to ("Not set" for none).
    func panelTitle(_ target: MappingTarget) -> String {
        let action = mapping(for: target)
        if action == .none { return tr("mapping.none") }
        // D5: modifiers read as symbols in the diagram, the list and the inspector ("右 ⌘").
        return action.isModifierKey ? action.panelTitle : displayTitle(for: action, target: target)
    }

    /// What a key's label in the diagram and the list shows.
    func panelLabel(_ key: String) -> PanelDiagramView.Label {
        if PanelKeyName.isLocked(key) { return .init(single: tr("panel.select.fixed"), double: nil, isEmpty: false) }
        // FEAT-10: the volume keys adjust the Mac in every profile; their mappings are kept.
        if isVolumeLocked(key) { return .init(single: tr("volume.locked.chip"), double: nil, isEmpty: false, locked: true) }
        let single = mapping(for: .button(key))
        // FEAT-01: a held click has no double click (constraint 1): it is kept but not shown.
        let blocked = ActionHold.blocksDoubleClick(singleMode: triggerMode(for: .button(key)), singleAction: single)
        let double = blocked ? .none : mapping(for: .doubleClick(key))
        // FEAT-02: in an app profile, what is overridden and what is inherited.
        let inApp = editingProfile != nil
        let singleOverridden = isOverridden(.button(key)), doubleOverridden = isOverridden(.doubleClick(key))
        let marker: PanelDiagramView.Marker = !inApp ? .none : (singleOverridden || doubleOverridden) ? .overridden : .inherited
        return .init(single: panelTitle(.button(key)), double: double == .none ? nil : panelTitle(.doubleClick(key)),
                     isEmpty: single == .none,
                     singleTag: ActionHold.tag(triggerMode(for: .button(key)), for: single),
                     doubleTag: double == .none ? nil : ActionHold.tag(triggerMode(for: .doubleClick(key)), for: double),
                     marker: marker, singleInherited: inApp && !singleOverridden, doubleInherited: inApp && !doubleOverridden)
    }
}

final class PanelInspectorViewController: NSViewController {
    private weak var manager: MenuBarManager?
    private let stack = NSStackView()
    private var key: String?
    private var outline: RemoteOutline = .gen23
    /// A custom action picked whose data is not set yet (its editor shows, the mapping changes
    /// once the data is entered).
    private var pendingEditor: [MappingTarget: RemoteAction] = [:]
    /// Called after any mapping change, so the diagram and the list redraw.
    var onChange: (() -> Void)?
    /// The action buttons, for anchoring the picker.
    private var actionButtons: [PanelTrigger: NSView] = [:]
    private var popover: NSPopover?

    // Learning (⑩)
    private var learnTarget: MappingTarget?
    /// The target `learnField`'s state (recording, saved, cancelled) belongs to.
    private var learnFieldTarget: MappingTarget?
    private var learnField = ShortcutLearnField()
    private var learnCaps: [String] = []
    private var learnLabel = ""
    private var learningMonitor: Any?

    init(manager: MenuBarManager) {
        self.manager = manager
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func loadView() {
        let root = NSView()
        // macOS 14+ inspector items draw their own divider; 11–13 get this 1 pt line.
        let separator = HairlineView()
        if #available(macOS 14.0, *) { separator.isHidden = true }
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = true
        let document = FlippedView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        document.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = document
        for v in [separator, scroll] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        NSLayoutConstraint.activate([
            separator.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            separator.topAnchor.constraint(equalTo: root.topAnchor),
            separator.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            separator.widthAnchor.constraint(equalToConstant: 1),
            scroll.leadingAnchor.constraint(equalTo: separator.trailingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            stack.topAnchor.constraint(equalTo: document.topAnchor),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor),
        ])
        view = root
    }

    // MARK: Showing a key

    /// `force`: the edited profile changed, so editors of the old one are dropped too.
    func show(key: String?, outline: RemoteOutline, force: Bool = false) {
        if key != self.key || force {
            cancelLearning()
            learnField.reset()
            learnFieldTarget = nil
            pendingEditor.removeAll()
            popover?.close()
        }
        self.key = key
        self.outline = outline
        rebuild()
    }

    func rebuild() {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        actionButtons.removeAll()
        guard let manager = manager, let key = key else {
            let empty = label(tr("inspector.empty"), size: 13, color: .secondaryLabelColor)
            stack.addArrangedSubview(empty)
            return
        }
        let title = label(tr(PanelKeyName.stringKey(for: key, outline: outline)), size: 17, weight: .semibold)
        title.setAccessibilityRole(.staticText)
        let profileName = manager.editingProfile.flatMap { manager.configuration.app($0)?.name }
        let profileText = profileName.map { String(format: tr("inspector.profile.app"), $0) } ?? tr("inspector.profile.global")
        let subtitle = label(outline == .gen1 ? String(format: tr("inspector.profile.model"), tr("remote.name.a1513"), profileText)
                                              : profileText, size: 11.5, color: WandColors.secondaryText)
        let header = NSStackView(views: [title, subtitle])
        header.orientation = .vertical
        header.alignment = .leading
        header.spacing = 2
        stack.addArrangedSubview(header)

        if PanelKeyName.isLocked(key) {
            stack.addArrangedSubview(infoBox(tr("inspector.select.locked")))
            return
        }
        if manager.isVolumeLocked(key) {
            // FEAT-10: an explanation and the way back; no picker.
            let box = PanelGroupBox()
            // QA V1: a title, a secondary body, and the way back (no confirmation).
            let inner = NSStackView(views: [label(tr("volume.locked.title"), size: 13, weight: .semibold),
                                            label(tr("volume.locked.body"), size: 12, color: WandColors.secondaryText),
                                            linkButton(tr("volume.locked.revert"), action: #selector(useVolumeMappings))])
            inner.orientation = .vertical
            inner.alignment = .leading
            inner.spacing = 8
            box.setContent(inner)
            stack.addArrangedSubview(box)
            return
        }
        stack.addArrangedSubview(group(.single, key: key, manager: manager))
        stack.addArrangedSubview(group(.double, key: key, manager: manager))

        if profileName != nil {
            // FEAT-02: an app profile reverts to global, it has no factory default of its own.
            let revert = NSButton(title: tr("inspector.revertKey"), target: self, action: #selector(revertKey))
            revert.bezelStyle = .rounded
            revert.controlSize = .small
            revert.isEnabled = manager.isOverridden(.button(key)) || manager.isOverridden(.doubleClick(key))
            let footer = NSStackView(views: [NSView(), revert])
            footer.orientation = .horizontal
            stack.addArrangedSubview(footer)
            footer.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true
            return
        }
        let factory = MappingLayer.factoryAction(for: .button(key))
        let factoryTitle = factory == .none ? tr("mapping.none") : factory.panelTitle
        // D3: when only the trigger mode differs from the default, say which mode the default is.
        let onlyModeDiffers = manager.mapping(for: .button(key)) == factory && manager.effectiveMode(for: .button(key)) == .hold
        let defaultText = label(onlyModeDiffers ? String(format: tr("inspector.default.mode"), factoryTitle, tr("mode.tap"))
                                                : String(format: tr("inspector.default"), factoryTitle),
                                size: 11.5, color: WandColors.secondaryText)
        let reset = NSButton(title: tr("inspector.resetKey"), target: self, action: #selector(resetKey))
        reset.bezelStyle = .rounded
        reset.controlSize = .small
        // P10: nothing to reset when the key already has its defaults.
        reset.isEnabled = !(manager.mapping(for: .button(key)) == factory && manager.mapping(for: .doubleClick(key)) == .none
                            && manager.triggerMode(for: .button(key)) == .tap && manager.triggerMode(for: .doubleClick(key)) == .tap)
        let footer = NSStackView(views: [defaultText, NSView(), reset])
        footer.orientation = .horizontal
        footer.distribution = .fill
        stack.addArrangedSubview(footer)
        footer.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true
    }

    private func group(_ trigger: PanelTrigger, key: String, manager: MenuBarManager) -> NSView {
        let target = trigger.target(key)
        let action = pendingEditor[target] ?? manager.mapping(for: target)
        let box = PanelGroupBox()
        let inner = NSStackView()
        inner.orientation = .vertical
        inner.alignment = .leading
        inner.spacing = 8
        let title = label(tr(trigger == .single ? "trigger.single" : "trigger.double"), size: 11, weight: .semibold, color: WandColors.secondaryText)

        // FEAT-01 constraint 1: a held click fires on press, so no double click can be waited for.
        if trigger == .double,
           ActionHold.blocksDoubleClick(singleMode: manager.triggerMode(for: .button(key)), singleAction: manager.mapping(for: .button(key))) {
            inner.addArrangedSubview(title)
            inner.addArrangedSubview(label(tr("inspector.double.blocked"), size: 12.5, weight: .medium))
            inner.addArrangedSubview(label(tr("inspector.double.blocked.detail"), size: 11.5, color: WandColors.secondaryText))
            inner.addArrangedSubview(linkButton(tr("inspector.double.blocked.action"), action: #selector(switchClickToTap)))
            box.setContent(inner)
            return box
        }

        // FEAT-02, in an app profile: say whether this trigger is overridden or inherited.
        let profileName = manager.editingProfile.flatMap { manager.configuration.app($0)?.name }
        let overridden = manager.isOverridden(target)

        let mode = manager.triggerMode(for: target)
        let capability = ActionHold.capability(action)
        let modeControl = NSSegmentedControl(labels: [tr("mode.tap"), tr("mode.hold")],
                                             trackingMode: .selectOne, target: self, action: #selector(modeChanged(_:)))
        modeControl.controlSize = .small
        modeControl.tag = trigger == .single ? 0 : 1
        modeControl.selectedSegment = ActionHold.effectiveMode(mode, for: action) == .hold ? 1 : 0
        modeControl.setAccessibilityLabel(tr("inspector.mode.a11y"))
        if action == .none {
            // D4: nothing to trigger yet.
            modeControl.isEnabled = false
        } else if capability == .none {
            // Text and app actions cannot be held: only the Hold segment is off.
            modeControl.setEnabled(false, forSegment: 1)
            modeControl.setToolTip(tr("inspector.mode.unavailable"), forSegment: 1)
            modeControl.toolTip = tr("inspector.mode.unavailable")
        }
        let titleRow = NSStackView(views: [title, NSView(), modeControl])
        titleRow.orientation = .horizontal
        titleRow.distribution = .fill
        inner.addArrangedSubview(titleRow)
        titleRow.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true

        let buttonTitle = pendingEditor[target].map { $0.displayTitle } ?? manager.panelTitle(target)
        let button = ActionButton(cap: ActionCatalog.cap(action), title: buttonTitle)
        button.setAccessibilityLabel(String(format: tr(trigger == .single ? "inspector.a11y.single" : "inspector.a11y.double"), buttonTitle))
        button.onPress = { [weak self] in self?.openPicker(trigger) }
        actionButtons[trigger] = button
        inner.addArrangedSubview(button)
        button.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true

        if let name = profileName {
            inner.addArrangedSubview(profileRow(trigger, profile: name, overridden: overridden, target: target, manager: manager))
            inner.arrangedSubviews.last?.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true
        }

        switch action {
        case .learnedShortcut: addLearnEditor(to: inner, target: target, manager: manager)
        case .customText: addTextEditor(to: inner, target: target, manager: manager)
        case .openApp: addAppEditor(to: inner, target: target, manager: manager)
        default: break
        }

        let help: String
        if ActionHold.effectiveMode(mode, for: action) == .hold {
            help = String(format: tr(capability == .repeating ? "inspector.help.repeat" : "inspector.help.hold"), buttonTitle)
        } else if trigger == .single {
            help = manager.mapping(for: .doubleClick(key)) == .none ? tr("inspector.help.single") : tr("inspector.help.singleDelayed")
        } else {
            help = action == .none ? tr("inspector.help.doubleNone") : tr("inspector.help.double")
        }
        let helpLabel = label(help, size: 11.5, color: WandColors.secondaryText)
        inner.addArrangedSubview(helpLabel)
        box.setContent(inner)
        return box
    }

    // MARK: Picker

    /// Opens the action picker for a trigger of the shown key (also from the diagram and list:
    /// Space / Return there opens the click action's picker).
    func openPicker(_ trigger: PanelTrigger = .single) {
        guard let manager = manager, let key = key, !PanelKeyName.isLocked(key), !manager.isVolumeLocked(key),
              let anchor = actionButtons[trigger] else { return }
        let target = trigger.target(key)
        let name = tr(PanelKeyName.stringKey(for: key, outline: outline)) + " · " + tr(trigger == .single ? "trigger.single" : "trigger.double")
        // F4: below the button when 360 fit, else above, else left; never over the toolbar.
        let placement: PickerPlacement.Result
        var anchorRect = anchor.bounds
        if let content = anchor.window?.contentView {
            let inContent = anchor.convert(anchor.bounds, to: content)
            let flipped = content.isFlipped ? inContent : NSRect(x: inContent.minX, y: content.bounds.height - inContent.maxY,
                                                                   width: inContent.width, height: inContent.height)
            let toolbarBottom = content.bounds.height - (anchor.window?.contentLayoutRect.height ?? content.bounds.height)
            placement = PickerPlacement.place(button: flipped, toolbarBottom: max(toolbarBottom, 0), contentHeight: content.bounds.height)
            if placement.direction != .left {
                // v25: a 1 pt rect, so the centered popover stays inside the window.
                let x = PickerPlacement.arrowX(button: flipped, contentWidth: content.bounds.width)
                anchorRect = NSRect(x: x - flipped.minX, y: 0, width: 1, height: anchor.bounds.height)
            }
        } else {
            placement = PickerPlacement.Result(direction: .left, height: PickerPlacement.maximumHeight)
        }
        let picker = ActionPickerController(targetTitle: name, current: manager.mapping(for: target), mode: manager.triggerMode(for: target),
                                            height: max(placement.height, 200)) { [weak self] action, mode in
            self?.popover?.close()
            // The footer's mode is the inspector's: it lands with the action (FEAT-01, D1, F3).
            if let mode = mode { manager.setTriggerMode(mode, for: target) }
            self?.pick(action, for: target)
        }
        let popover = NSPopover()
        popover.contentViewController = picker
        popover.behavior = .transient
        // The anchor's own coordinates may be flipped: pick the edge that is visually below / above.
        let below: NSRectEdge = anchor.isFlipped ? .maxY : .minY
        let above: NSRectEdge = anchor.isFlipped ? .minY : .maxY
        let edge: NSRectEdge = placement.direction == .below ? below : placement.direction == .above ? above : .minX
        popover.show(relativeTo: anchorRect, of: anchor, preferredEdge: edge)
        self.popover = popover
    }

    private func pick(_ action: RemoteAction, for target: MappingTarget) {
        guard let manager = manager else { return }
        cancelLearning()
        pendingEditor[target] = nil
        switch action {
        case .learnedShortcut:
            pendingEditor[target] = .learnedShortcut
            rebuild()
            startLearning(target)
        case .customText:
            if manager.textAction(for: target) != nil { manager.setMapping(.customText, for: target) } else { pendingEditor[target] = .customText }
            rebuild()
            focusTextEditor()
        case .openApp:
            if manager.appAction(for: target) != nil { manager.setMapping(.openApp, for: target) } else { pendingEditor[target] = .openApp }
            rebuild()
        default:
            manager.setMapping(action, for: target)
            rebuild()
        }
        onChange?()
    }

    @objc private func resetKey() {
        guard let manager = manager, let key = key else { return }
        cancelLearning()
        pendingEditor.removeAll()
        manager.setMapping(MappingLayer.factoryAction(for: .button(key)), for: .button(key))
        manager.setMapping(.none, for: .doubleClick(key))
        manager.setTriggerMode(.tap, for: .button(key))
        manager.setTriggerMode(.tap, for: .doubleClick(key))
        rebuild()
        onChange?()
    }

    /// FEAT-10: "Use Mappings" from a locked volume key.
    @objc private func useVolumeMappings() {
        manager?.setVolumeKeys(.mappings)
        rebuild()
        onChange?()
    }

    // MARK: App profiles (FEAT-02)

    /// Under the action button (design ③, QA E1): overridden — "● Overridden in “Keynote” ·
    /// Global: Enter" with a Revert link; inherited — "Inherited from Global" with an Override…
    /// link. A long app name truncates the text, never the link.
    private func profileRow(_ trigger: PanelTrigger, profile: String, overridden: Bool, target: MappingTarget,
                            manager: MenuBarManager) -> NSView {
        var views: [NSView] = []
        let text: String
        let link: NSButton
        if overridden {
            let global = manager.globalItem(for: target)
            let globalTitle = global.action == .none ? tr("mapping.none")
                : global.action.isModifierKey ? global.action.panelTitle : manager.displayTitle(for: global.action, target: target, item: global)
            // QA v2.6: the subtitle already names the profile; only the global value truncates.
            text = String(format: tr("profile.overridden"), globalTitle)
            link = linkButton(tr("profile.revert"), action: trigger == .single ? #selector(revertSingle) : #selector(revertDouble))
            link.setAccessibilityLabel(String(format: tr("profile.revert.a11y"), tr(trigger == .single ? "trigger.single" : "trigger.double")))
            views.append(OverrideDotView())
        } else {
            text = tr("profile.inheritedGlobal")
            link = linkButton(String(format: tr(trigger == .single ? "profile.overrideLink.single" : "profile.overrideLink.double"), profile),
                              action: trigger == .single ? #selector(overrideSingle) : #selector(overrideDouble))
        }
        let field = NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: 12)
        field.textColor = WandColors.secondaryText
        field.lineBreakMode = .byTruncatingTail
        field.toolTip = text
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        views += [field, NSView(), link]
        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        return row
    }

    @objc private func revertSingle() { revert(.single) }
    @objc private func revertDouble() { revert(.double) }

    private func revert(_ trigger: PanelTrigger) {
        guard let key = key else { return }
        cancelLearning()
        pendingEditor[trigger.target(key)] = nil
        manager?.revert(trigger.target(key))
        rebuild()
        onChange?()
    }

    /// "Revert This Key to Global": both triggers inherit again.
    @objc private func revertKey() {
        guard let key = key else { return }
        cancelLearning()
        pendingEditor.removeAll()
        manager?.revert(.button(key))
        manager?.revert(.doubleClick(key))
        rebuild()
        onChange?()
    }

    @objc private func overrideSingle() { openPicker(.single) }
    @objc private func overrideDouble() { openPicker(.double) }

    // MARK: Trigger mode (FEAT-01)

    @objc private func modeChanged(_ sender: NSSegmentedControl) {
        guard let key = key else { return }
        setMode(sender.selectedSegment == 1 ? .hold : .tap, for: (sender.tag == 0 ? PanelTrigger.single : .double).target(key))
    }

    /// "Switch to Tap and enable double click": the click goes back to tap; a double-click
    /// action kept while it was held works again.
    @objc private func switchClickToTap() {
        guard let key = key else { return }
        setMode(.tap, for: .button(key))
    }

    @objc private func switchLearnedToHold(_ sender: NSButton) {
        guard let key = key else { return }
        setMode(.hold, for: (sender.tag == 0 ? PanelTrigger.single : .double).target(key))
    }

    private func setMode(_ mode: TriggerMode, for target: MappingTarget) {
        manager?.setTriggerMode(mode, for: target)
        rebuild()
        onChange?()
        if mode == .hold, case .button(let key) = target, manager?.mapping(for: .doubleClick(key)) != RemoteAction.none {
            announce(tr("inspector.double.blocked"))
        }
    }

    // MARK: Learn editor (⑩)

    private var learnFieldView: ShortcutFieldView?
    private var learnHelp: NSTextField?

    private func addLearnEditor(to stack: NSStackView, target: MappingTarget, manager: MenuBarManager) {
        let field = ShortcutFieldView()
        field.onRecordAgain = { [weak self] in self?.startLearning(target) }
        field.translatesAutoresizingMaskIntoConstraints = false
        field.heightAnchor.constraint(equalToConstant: ShortcutFieldView.size.height).isActive = true
        stack.addArrangedSubview(field)
        field.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        let help = label("", size: 11.5, color: .secondaryLabelColor)
        stack.addArrangedSubview(help)
        learnFieldView = field
        learnHelp = help
        // FEAT-01: a lone modifier saved as a tap — push-to-talk wants it held.
        if manager.mapping(for: target) == .learnedShortcut,
           ActionHold.suggestsHold(learnedKeyCode: manager.learnedShortcut(for: target)?.keyCode, mode: manager.triggerMode(for: target)) {
            // Design ⑩ "单修饰键提示": an info bar under the result.
            let hint = label(tr("learn.suggestHold"), size: 11.5, color: WandColors.secondaryText)
            hint.preferredMaxLayoutWidth = 170
            let switchButton = linkButton(tr("learn.suggestHold.action"), action: #selector(switchLearnedToHold(_:)))
            if case .doubleClick = target { switchButton.tag = 1 }
            let row = NSStackView(views: [hint, NSView(), switchButton])
            row.orientation = .horizontal
            row.spacing = 6
            let bar = PanelGroupBox()
            bar.setContent(row)
            stack.addArrangedSubview(bar)
            bar.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        if learnFieldTarget != target {
            // Nothing recorded here in this session: show what is saved.
            learnLabel = manager.learnedShortcut(for: target)?.label ?? ""
            learnCaps = learnLabel.isEmpty ? [] : [learnLabel]
        }
        renderLearnField(savedFallback: learnFieldTarget != target && !learnLabel.isEmpty)
    }

    private func startLearning(_ target: MappingTarget) {
        stopLearning()
        learnTarget = target
        learnFieldTarget = target
        view.window?.makeKey()
        learnLabel = manager?.learnedShortcut(for: target)?.label ?? ""
        learnField.start()
        learnCaps = []
        renderLearnField()
        announce(tr("learn.waiting"))
        let recorder = ShortcutRecorder()
        learningMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self = self else { return event }
            let modifiers = ShortcutLearning.modifiers(event.modifierFlags)
            let input: ShortcutRecorder.Event = event.type == .keyDown
                ? .keyDown(keyCode: event.keyCode, modifiers: modifiers, isRepeat: event.isARepeat)
                : .flagsChanged(keyCode: event.keyCode, modifiers: modifiers)
            if event.type == .flagsChanged { self.learnField.flagsChanged(keyCode: event.keyCode, modifiers: modifiers) }
            let outcome = recorder.handle(input)
            switch outcome {
            case .pending:
                self.renderLearnField()
            case .cancelled:
                self.learnField.finish(outcome)
                self.learnCaps = self.learnLabel.isEmpty ? [] : [self.learnLabel]
                self.stopLearning()
                self.pendingEditor[target] = nil
                self.rebuild()
                self.announce(self.learnHelp?.stringValue ?? "")
            case .recorded(let recorded):
                let shortcut = ShortcutLearning.learnedShortcut(recorded, event: event)
                self.manager?.setLearnedShortcut(shortcut, for: target)
                self.learnField.finish(outcome)
                self.learnCaps = ShortcutLearning.keyCaps(recorded, event: event)
                self.learnLabel = shortcut.label
                self.stopLearning()
                self.pendingEditor[target] = nil
                self.rebuild()
                self.onChange?()
                self.announce(String(format: tr("learn.saved"), shortcut.label))
            }
            return nil
        }
    }

    /// Esc, another key selected, the panel losing focus: nothing is saved.
    func cancelLearning() {
        guard learningMonitor != nil else { return }
        learnField.finish(.cancelled)
        learnCaps = learnLabel.isEmpty ? [] : [learnLabel]
        if let target = learnTarget, manager?.mapping(for: target) != .learnedShortcut { pendingEditor[target] = nil }
        stopLearning()
        rebuild()
    }

    private func stopLearning() {
        if let monitor = learningMonitor { NSEvent.removeMonitor(monitor) }
        learningMonitor = nil
        learnTarget = nil
    }

    /// `savedFallback`: no state of this session for the target, show the saved shortcut.
    private func renderLearnField(savedFallback: Bool = false) {
        guard let field = learnFieldView, let help = learnHelp else { return }
        let phase: ShortcutLearnField.Phase = savedFallback ? .saved : learnField.phase
        help.textColor = phase == .saved ? WandColors.okText : .secondaryLabelColor
        switch phase {
        case .hidden, .waiting:
            field.render(.waiting, caps: [], text: tr("learn.waiting"))
            help.stringValue = tr("learn.waiting.help")
        case .holding:
            field.render(.holding, caps: learnField.heldKeys.map(ShortcutLearning.heldKeyCap), text: tr("learn.plus"))
            let first = learnField.heldKeys.first.flatMap { ShortcutLearning.specialKeyNames[$0] } ?? ""
            help.stringValue = String(format: tr("learn.holding"), first)
        case .saved:
            field.render(.saved, caps: learnCaps, text: "")
            help.stringValue = String(format: tr("learn.saved"), learnLabel)
        case .cancelled:
            field.render(.cancelled, caps: learnCaps, text: "")
            help.stringValue = learnLabel.isEmpty ? tr("learn.cancelledNone") : String(format: tr("learn.cancelled"), learnLabel)
        }
    }

    private func announce(_ text: String) {
        guard !text.isEmpty else { return }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    // MARK: Text editor

    private var textView: NSTextView?

    private func addTextEditor(to stack: NSStackView, target: MappingTarget, manager: MenuBarManager) {
        let current = manager.textAction(for: target)
        let caption = label(tr("inspector.text.caption"), size: 11.5, color: .secondaryLabelColor)
        let scroll = NSTextView.scrollableTextView()
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.heightAnchor.constraint(equalToConstant: 64).isActive = true
        let text = scroll.documentView as! NSTextView
        text.string = current?.text ?? ""
        text.font = .systemFont(ofSize: 13)
        text.isRichText = false
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticTextReplacementEnabled = false
        text.setAccessibilityLabel(tr("inspector.text.caption"))
        textView = text

        let suffix = NSPopUpButton()
        suffix.controlSize = .small
        suffix.addItems(withTitles: [tr("alert.text.suffix.none"), tr("alert.text.suffix.space"), tr("alert.text.suffix.enter")])
        if let current = current { suffix.selectItem(at: current.suffix == .none ? 0 : current.suffix == .space ? 1 : 2) }
        let newline = NSPopUpButton()
        newline.controlSize = .small
        newline.addItems(withTitles: [tr("alert.text.newline.return"), tr("alert.text.newline.shiftReturn")])
        newline.selectItem(at: current?.newlineMode == .shiftReturn ? 1 : 0)
        func row(_ caption: String, _ popup: NSPopUpButton) -> NSStackView {
            let text = NSTextField(labelWithString: caption)
            text.font = .systemFont(ofSize: 11.5)
            text.textColor = .secondaryLabelColor
            text.setContentCompressionResistancePriority(.required, for: .horizontal)
            text.setContentHuggingPriority(.required, for: .horizontal)
            popup.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let r = NSStackView(views: [text, popup])
            r.distribution = .fill
            r.spacing = 8
            return r
        }
        let afterRow = row(tr("inspector.text.after"), suffix)
        let newlineRow = row(tr("inspector.text.newline"), newline)

        let commit: () -> Void = { [weak self, weak text, weak suffix, weak newline] in
            guard let self = self, let text = text, let suffix = suffix, let newline = newline,
                  let manager = self.manager, !text.string.isEmpty else { return }
            let ending: TextActionSuffix = suffix.indexOfSelectedItem == 1 ? .space : suffix.indexOfSelectedItem == 2 ? .enter : .none
            let mode: TextNewlineMode = newline.indexOfSelectedItem == 1 ? .shiftReturn : .return
            manager.setTextAction(TextActionSpec(text: text.string, suffix: ending, newlineMode: mode), for: target)
            self.pendingEditor[target] = nil
            self.onChange?()
        }
        let relay = TextEditorRelay(commit: commit)
        text.delegate = relay
        suffix.target = relay
        suffix.action = #selector(TextEditorRelay.changed)
        newline.target = relay
        newline.action = #selector(TextEditorRelay.changed)
        objc_setAssociatedObject(scroll, &TextEditorRelay.key, relay, .OBJC_ASSOCIATION_RETAIN)

        for v in [caption, scroll, afterRow, newlineRow] as [NSView] { stack.addArrangedSubview(v) }
        scroll.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    private func focusTextEditor() {
        if let text = textView { view.window?.makeFirstResponder(text) }
    }

    // MARK: App editor

    private func addAppEditor(to stack: NSStackView, target: MappingTarget, manager: MenuBarManager) {
        let popup = NSPopUpButton()
        popup.controlSize = .small
        popup.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let fill: () -> Void = { [weak popup] in
            guard let popup = popup else { return }
            let selected = manager.appAction(for: target)
            popup.removeAllItems()
            popup.addItem(withTitle: tr("inspector.app.choose"))
            popup.lastItem?.representedObject = nil
            let apps = InstalledApps.all()
            if apps.isEmpty {
                popup.addItem(withTitle: tr("alert.app.loading"))
                popup.lastItem?.isEnabled = false
            }
            for app in apps {
                popup.addItem(withTitle: app.name)
                popup.lastItem?.representedObject = app.bundleID
                popup.lastItem?.image = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleID).map {
                    let icon = NSWorkspace.shared.icon(forFile: $0.path)
                    icon.size = NSSize(width: 16, height: 16)
                    return icon
                }
            }
            popup.menu?.addItem(.separator())
            popup.addItem(withTitle: tr("alert.app.other"))
            popup.lastItem?.representedObject = "__other__"
            if let selected = selected, let index = popup.itemArray.firstIndex(where: { ($0.representedObject as? String) == selected }) {
                popup.selectItem(at: index)
            } else {
                popup.selectItem(at: 0)
            }
        }
        fill()
        if InstalledApps.all().isEmpty { InstalledApps.refresh() }
        let relay = AppEditorRelay { [weak self, weak popup] in
            guard let self = self, let popup = popup, let manager = self.manager else { return }
            switch popup.selectedItem?.representedObject as? String {
            case "__other__"?:
                if let id = Self.chooseAppFromDisk() {
                    manager.setAppAction(bundleID: id, for: target)
                    self.pendingEditor[target] = nil
                    self.rebuild()
                    self.onChange?()
                } else {
                    fill()
                }
            case let id?:
                manager.setAppAction(bundleID: id, for: target)
                self.pendingEditor[target] = nil
                self.rebuild()
                self.onChange?()
            case nil:
                break
            }
        }
        relay.observer = NotificationCenter.default.addObserver(forName: InstalledApps.didChangeNotification, object: nil, queue: .main) { _ in fill() }
        popup.target = relay
        popup.action = #selector(AppEditorRelay.changed)
        objc_setAssociatedObject(popup, &AppEditorRelay.key, relay, .OBJC_ASSOCIATION_RETAIN)
        stack.addArrangedSubview(popup)
        popup.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    private static func chooseAppFromDisk() -> String? {
        let panel = NSOpenPanel()
        panel.title = tr("alert.app.panelTitle")
        panel.prompt = tr("alert.app.panelPrompt")
        panel.allowedFileTypes = ["app"]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return Bundle(url: url)?.bundleIdentifier
    }

    // MARK: Pieces

    private func label(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor = .labelColor) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: text)
        l.font = .systemFont(ofSize: size, weight: weight)
        l.textColor = color
        // Wraps inside the fixed column (P2); never widens it.
        l.preferredMaxLayoutWidth = 210
        l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return l
    }

    /// A borderless accent-text button (design: "改为点按并启用双击", "改为按住").
    private func linkButton(_ title: String, action: Selector) -> NSButton {
        let b = NSButton(title: title, target: self, action: action)
        b.isBordered = false
        b.attributedTitle = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 12),
                                                                           .foregroundColor: WandColors.accentText])
        b.setContentHuggingPriority(.required, for: .horizontal)
        return b
    }

    private func infoBox(_ text: String) -> NSView {
        let box = PanelGroupBox()
        let l = label(text, size: 12, color: .secondaryLabelColor)
        box.setContent(l)
        return box
    }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// A rounded group box (design: radius 10, padding 12, card background, hairline border).
final class PanelGroupBox: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func setContent(_ content: NSView) {
        subviews.forEach { $0.removeFromSuperview() }
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            content.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            widthAnchor.constraint(greaterThanOrEqualToConstant: 220),
        ])
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if let stack = superview as? NSStackView {
            widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -(stack.edgeInsets.left + stack.edgeInsets.right)).isActive = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10)
        WandColors.cardBackground.setFill()
        path.fill()
        NSColor.separatorColor.setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}

/// The inspector's action button: key cap, action name, up/down chevron; Space or click opens
/// the picker (design §4).
final class ActionButton: NSButton {
    var onPress: (() -> Void)?

    init(cap: String, title: String) {
        super.init(frame: .zero)
        self.title = ""
        isBordered = false
        bezelStyle = .regularSquare
        setButtonType(.momentaryChange)
        target = self
        action = #selector(pressed)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 32).isActive = true
        let capView = KeyCapView(cap, dashed: false)
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let chevron = NSImageView(image: NSImage(systemSymbolName: "chevron.up.chevron.down", accessibilityDescription: nil) ?? NSImage())
        chevron.contentTintColor = .secondaryLabelColor
        for v in [capView, label, chevron] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            capView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            capView.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: capView.trailingAnchor, constant: 8),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            chevron.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 6),
            chevron.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            chevron.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityRole(.popUpButton)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func pressed() { onPress?() }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
        NSColor.controlColor.setFill()
        path.fill()
        (window?.firstResponder === self ? NSColor.controlAccentColor : NSColor.separatorColor).setStroke()
        path.lineWidth = window?.firstResponder === self ? 2 : 1
        path.stroke()
    }

    override func becomeFirstResponder() -> Bool { needsDisplay = true; return super.becomeFirstResponder() }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return super.resignFirstResponder() }
}

private final class TextEditorRelay: NSObject, NSTextViewDelegate {
    static var key = 0
    let commit: () -> Void
    init(commit: @escaping () -> Void) { self.commit = commit }
    func textDidChange(_ notification: Notification) { commit() }
    @objc func changed() { commit() }
}

private final class AppEditorRelay: NSObject {
    static var key = 0
    let onChange: () -> Void
    var observer: NSObjectProtocol?
    init(onChange: @escaping () -> Void) { self.onChange = onChange }
    @objc func changed() { onChange() }
    deinit { if let o = observer { NotificationCenter.default.removeObserver(o) } }
}

/// Recording helpers (⑩), shared names for key caps.
enum ShortcutLearning {
    static func modifiers(_ flags: NSEvent.ModifierFlags) -> ShortcutModifiers {
        let mods = flags.intersection(.deviceIndependentFlagsMask)
        var result: ShortcutModifiers = []
        if mods.contains(.control) { result.insert(.control) }
        if mods.contains(.option) { result.insert(.option) }
        if mods.contains(.shift) { result.insert(.shift) }
        if mods.contains(.command) { result.insert(.command) }
        if mods.contains(.function) { result.insert(.function) }
        return result
    }

    /// The stored form (unchanged format): key code, CGEventFlags, label. `event` is the one
    /// that completed the shortcut (the key's keyDown, or the lone modifier's release).
    static func learnedShortcut(_ shortcut: ShortcutRecorder.Shortcut, event: NSEvent) -> LearnedShortcut {
        var flags: CGEventFlags = []
        var parts: [String] = []
        if shortcut.modifiers.contains(.control) { flags.insert(.maskControl); parts.append("⌃") }
        if shortcut.modifiers.contains(.option) { flags.insert(.maskAlternate); parts.append("⌥") }
        if shortcut.modifiers.contains(.shift) { flags.insert(.maskShift); parts.append("⇧") }
        if shortcut.modifiers.contains(.command) { flags.insert(.maskCommand); parts.append("⌘") }
        if shortcut.modifiers.contains(.function) { flags.insert(.maskSecondaryFn); parts.append("Fn") }
        if shortcut.isModifierOnly {
            // Named by the physical key, so left and right stay distinct (Right Command).
            let name = specialKeyNames[shortcut.keyCode] ?? parts.last ?? tr("key.modifier")
            return LearnedShortcut(keyCode: shortcut.keyCode, flagsRawValue: flags.rawValue, label: name)
        }
        let keyName = specialKeyNames[shortcut.keyCode] ?? event.charactersIgnoringModifiers?.uppercased() ?? "Key \(shortcut.keyCode)"
        parts.append(keyName)
        return LearnedShortcut(keyCode: shortcut.keyCode, flagsRawValue: flags.rawValue, label: parts.joined())
    }

    /// A held modifier as a key cap: "Left ⌘", "Right ⇧", "Fn".
    static func heldKeyCap(_ keyCode: UInt16) -> String {
        let symbol: String
        switch ShortcutKeyCode.modifier(of: keyCode) {
        case .some(.command): symbol = "⌘"
        case .some(.shift): symbol = "⇧"
        case .some(.option): symbol = "⌥"
        case .some(.control): symbol = "⌃"
        default: return "Fn"
        }
        let right: Set<UInt16> = [ShortcutKeyCode.rightCommand, ShortcutKeyCode.rightShift,
                                  ShortcutKeyCode.rightOption, ShortcutKeyCode.rightControl]
        return String(format: tr(right.contains(keyCode) ? "learn.key.right" : "learn.key.left"), symbol)
    }

    /// Key caps of a recorded shortcut: one per modifier plus the key, or the lone modifier.
    static func keyCaps(_ shortcut: ShortcutRecorder.Shortcut, event: NSEvent) -> [String] {
        if shortcut.isModifierOnly { return [heldKeyCap(shortcut.keyCode)] }
        var caps: [String] = []
        if shortcut.modifiers.contains(.control) { caps.append("⌃") }
        if shortcut.modifiers.contains(.option) { caps.append("⌥") }
        if shortcut.modifiers.contains(.shift) { caps.append("⇧") }
        if shortcut.modifiers.contains(.command) { caps.append("⌘") }
        if shortcut.modifiers.contains(.function) { caps.append("Fn") }
        caps.append(specialKeyNames[shortcut.keyCode] ?? event.charactersIgnoringModifiers?.uppercased() ?? "Key \(shortcut.keyCode)")
        return caps
    }

    static let specialKeyNames: [UInt16: String] = [
        UInt16(kVK_Return): "Return", UInt16(kVK_Tab): "Tab", UInt16(kVK_Space): "Space",
        UInt16(kVK_Delete): "Delete", UInt16(kVK_ForwardDelete): "Forward Delete",
        UInt16(kVK_Home): "Home", UInt16(kVK_End): "End", UInt16(kVK_PageUp): "Page Up",
        UInt16(kVK_PageDown): "Page Down", UInt16(kVK_LeftArrow): "←", UInt16(kVK_RightArrow): "→",
        UInt16(kVK_UpArrow): "↑", UInt16(kVK_DownArrow): "↓",
        UInt16(kVK_Control): tr("key.leftControl"), UInt16(kVK_RightControl): tr("key.rightControl"),
        UInt16(kVK_Command): tr("key.leftCommand"), UInt16(kVK_RightCommand): tr("key.rightCommand"),
        UInt16(kVK_Shift): tr("key.leftShift"), UInt16(kVK_RightShift): tr("key.rightShift"),
        UInt16(kVK_Option): tr("key.leftOption"), UInt16(kVK_RightOption): tr("key.rightOption"),
    ]
}

/// The 6 pt accent dot of an override (design ③).
final class OverrideDotView: NSView {
    override var intrinsicContentSize: NSSize { NSSize(width: 6, height: 6) }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlAccentColor.setFill()
        NSBezierPath(ovalIn: bounds).fill()
    }
}
