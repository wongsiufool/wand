import XCTest
import WandCore

/// ARCH-08: diagram scale formula, label placement, hit testing, keyboard navigation, window
/// breakpoints (design v23 §2 / §3 / §5).
final class PanelLayoutTests: XCTestCase {
    private let gen23 = RemoteGeometry.of(.gen23)
    private let gen1 = RemoteGeometry.of(.gen1)

    // MARK: Scale formula

    /// Default window: content 664 × 760 (1180 − sidebar 216 − inspector 300) → s = 1.
    func testDefaultWindowIsFullScale() {
        let layout = DiagramLayout(geometry: gen23, contentSize: CGSize(width: 664, height: 760))
        XCTAssertEqual(layout.scale, 1)
        XCTAssertFalse(layout.overflows)
        XCTAssertEqual(layout.remoteFrame.minY, 116, "toolbar 52 + 64")
        XCTAssertEqual(layout.remoteFrame.height, 520)
    }

    func testFormulaUsesHeightMinus52Minus44Minus48() {
        // Height-bound: (620 − 144) / 520.
        let layout = DiagramLayout(geometry: gen23, contentSize: CGSize(width: 900, height: 620))
        XCTAssertEqual(layout.scale, (620 - 144) / 520, accuracy: 1e-9)
        // Width-bound: (640 − 496) / 136.
        let narrow = DiagramLayout(geometry: gen23, contentSize: CGSize(width: 640, height: 900))
        XCTAssertEqual(narrow.scale, 1, "(640 − 496) / 136 > 1 → capped")
        let narrower = DiagramLayout(geometry: gen23, contentSize: CGSize(width: 600, height: 900))
        XCTAssertEqual(narrower.scale, (600 - 496) / 136, accuracy: 1e-9)
        // First generation is 140 × 470.
        XCTAssertEqual(DiagramLayout(geometry: gen1, contentSize: CGSize(width: 900, height: 560)).scale,
                       (560 - 144) / 470, accuracy: 1e-9)
    }

    func testScaleIsClamped() {
        let tiny = DiagramLayout(geometry: gen23, contentSize: CGSize(width: 580, height: 580))
        XCTAssertEqual(tiny.scale, 0.72)
    }

    /// v2.3 P4: the hint follows the laid-out bounds, not s.
    func testOverflowIsJudgedOnTheActualBounds() {
        // Minimum window (content 580 × 580): s = 0.72, everything still fits.
        let fits = DiagramLayout(geometry: gen23, contentSize: CGSize(width: 580, height: 580))
        XCTAssertEqual(fits.scale, 0.72)
        XCTAssertFalse(fits.overflows)
        XCTAssertFalse(DiagramLayout(geometry: gen23, contentSize: CGSize(width: 664, height: 760)).overflows)
        // Narrower than the label columns need: clipped.
        XCTAssertTrue(DiagramLayout(geometry: gen23, contentSize: CGSize(width: 480, height: 760)).overflows)
        // Too short: the remote runs into the legend.
        XCTAssertTrue(DiagramLayout(geometry: gen23, contentSize: CGSize(width: 700, height: 420)).overflows)
    }

    /// v2.3 P5: a second legend line reserves 18 more and s is recomputed.
    func testSecondLegendLineReservesHeight() {
        let one = DiagramLayout(geometry: gen23, contentSize: CGSize(width: 700, height: 620))
        let two = DiagramLayout(geometry: gen23, contentSize: CGSize(width: 700, height: 620), legendLines: 2)
        XCTAssertEqual(two.scale, (620 - 144 - 18) / 520, accuracy: 1e-9)
        XCTAssertLessThan(two.scale, one.scale)
        XCTAssertEqual(two.legendFrame.height, 36)
        XCTAssertLessThanOrEqual(two.remoteFrame.maxY, two.legendFrame.minY)
    }

    /// The remote never runs into the legend (bottom 48) or above the context row (top 96).
    func testRemoteStaysBetweenContextRowAndLegend() {
        for height in stride(from: CGFloat(580), through: 900, by: 20) {
            let layout = DiagramLayout(geometry: gen23, contentSize: CGSize(width: 700, height: height))
            XCTAssertGreaterThanOrEqual(layout.remoteFrame.minY, 96, "\(height)")
            if !layout.overflows {
                XCTAssertLessThanOrEqual(layout.remoteFrame.maxY, height - 48 + 0.5, "\(height)")
            }
        }
    }

    // MARK: Labels and hit testing

    func testLabelsSitBesideTheRemote() {
        let layout = DiagramLayout(geometry: gen23, contentSize: CGSize(width: 664, height: 760))
        let left = gen23.callouts.first { $0.key == "menu" }!
        let right = gen23.callouts.first { $0.key == "tv" }!
        XCTAssertEqual(layout.labelFrame(left).maxX, layout.remoteFrame.minX - 24)
        XCTAssertGreaterThan(layout.labelFrame(right).minX, layout.remoteFrame.maxX)
        XCTAssertEqual(layout.labelFrame(left).width, 200)
        // Labels at 62 pt intervals never overlap (label height 42).
        let ys = gen23.callouts.filter { $0.side == .left }.map { layout.labelFrame($0).minY }.sorted()
        for (a, b) in zip(ys, ys.dropFirst()) { XCTAssertGreaterThanOrEqual(b - a, DiagramLayout.labelHeight) }
    }

    func testEveryKeyHasA44PointTargetAndHitTestingFindsIt() {
        for geometry in [gen23, gen1] {
            let layout = DiagramLayout(geometry: geometry, contentSize: CGSize(width: 664, height: 760))
            for shape in geometry.keys {
                let frames = layout.hitFrames(for: shape.key)
                XCTAssertGreaterThanOrEqual(frames[0].width, 44, shape.key)
                XCTAssertGreaterThanOrEqual(frames[0].height, 44, shape.key)
                let center = layout.point(shape.center)
                XCTAssertEqual(layout.key(at: center), shape.key, "\(geometry.outline) \(shape.key)")
            }
            for callout in geometry.callouts {
                let f = layout.labelFrame(callout)
                XCTAssertEqual(layout.key(at: CGPoint(x: f.midX, y: f.midY)), callout.key)
            }
            for (i, key) in RemoteGeometry.ringKeys.enumerated() {
                let f = layout.ringRowFrame(i)
                XCTAssertEqual(layout.key(at: CGPoint(x: f.midX, y: f.midY)), key)
            }
        }
    }

    func testHitTestingFollowsTheScale() {
        let layout = DiagramLayout(geometry: gen23, contentSize: CGSize(width: 664, height: 600))
        XCTAssertLessThan(layout.scale, 1)
        let mute = gen23.shape("mute")!
        XCTAssertEqual(layout.key(at: layout.point(mute.center)), "mute")
    }

    func testFirstGenerationHasNoPowerOrMute() {
        XCTAssertNil(gen1.shape("power"))
        XCTAssertNil(gen1.shape("mute"))
        XCTAssertEqual(RemoteOutline(model: .a1513), .gen1)
        XCTAssertEqual(RemoteOutline(model: .a2540), .gen23)
        XCTAssertEqual(RemoteOutline(model: .a2854), .gen23)
        XCTAssertEqual(RemoteOutline(model: .unknown), .gen23)
    }

    // MARK: Keyboard

    func testTabOrderIsFixedAndSkipsMissingKeys() {
        XCTAssertEqual(DiagramNavigation.keys(of: gen23),
                       ["playPause", "menu", "tv", "siri", "volumeUp", "volumeDown", "mute", "power",
                        "dpadUp", "dpadDown", "dpadLeft", "dpadRight", "select"])
        XCTAssertFalse(DiagramNavigation.keys(of: gen1).contains("power"))
        XCTAssertEqual(DiagramNavigation.step(from: nil, forward: true, in: gen23), "playPause")
        XCTAssertEqual(DiagramNavigation.step(from: "playPause", forward: true, in: gen23), "menu")
        XCTAssertEqual(DiagramNavigation.step(from: "menu", forward: false, in: gen23), "playPause")
        XCTAssertNil(DiagramNavigation.step(from: "select", forward: true, in: gen23), "focus leaves the view")
        XCTAssertNil(DiagramNavigation.step(from: "playPause", forward: false, in: gen23))
    }

    func testArrowKeysMoveSpatially() {
        XCTAssertEqual(DiagramNavigation.move(from: "menu", .right, in: gen23), "tv")
        XCTAssertEqual(DiagramNavigation.move(from: "tv", .left, in: gen23), "menu")
        XCTAssertEqual(DiagramNavigation.move(from: "menu", .down, in: gen23), "playPause")
        XCTAssertEqual(DiagramNavigation.move(from: "playPause", .down, in: gen23), "mute")
        XCTAssertEqual(DiagramNavigation.move(from: "volumeUp", .down, in: gen23), "volumeDown")
        XCTAssertEqual(DiagramNavigation.move(from: "dpadUp", .down, in: gen23), "select")
        XCTAssertEqual(DiagramNavigation.move(from: "select", .left, in: gen23), "dpadLeft")
        XCTAssertNil(DiagramNavigation.move(from: "power", .up, in: gen23), "nothing above: stay")
        XCTAssertEqual(DiagramNavigation.move(from: "menu", .up, in: gen23), "dpadDown")
    }

    // MARK: Window

    func testWindowFitsTheScreen() {
        XCTAssertEqual(PanelWindowMetrics.initialSize(visibleFrame: CGSize(width: 1920, height: 1080)), CGSize(width: 1180, height: 760))
        // 13" MacBook Air default 1470 × 956 (minus menu bar): fits as is.
        XCTAssertEqual(PanelWindowMetrics.initialSize(visibleFrame: CGSize(width: 1470, height: 919)), CGSize(width: 1180, height: 760))
        // 1280 × 800 class: height shrinks.
        XCTAssertEqual(PanelWindowMetrics.initialSize(visibleFrame: CGSize(width: 1280, height: 775)), CGSize(width: 1180, height: 735))
        // Never below the minimum.
        XCTAssertEqual(PanelWindowMetrics.initialSize(visibleFrame: CGSize(width: 800, height: 500)), PanelWindowMetrics.minimumSize)
    }

    func testBreakpoints() {
        XCTAssertEqual(PanelWindowMetrics.columns(forWindowWidth: 1180), .init(sidebarVisible: true, sidebarWidth: 216, inspectorWidth: 300))
        XCTAssertEqual(PanelWindowMetrics.columns(forWindowWidth: 1000), .init(sidebarVisible: true, sidebarWidth: 200, inspectorWidth: 280))
        XCTAssertEqual(PanelWindowMetrics.columns(forWindowWidth: 900), .init(sidebarVisible: false, sidebarWidth: 200, inspectorWidth: 280))
    }
}

/// ARCH-08: names, VoiceOver items, diagram remote selection, the action catalog.
final class PanelPresentationTests: XCTestCase {
    func testKeyNamesDependOnTheModel() {
        XCTAssertEqual(PanelKeyName.stringKey(for: "siri", outline: .gen23), "button.siri")
        XCTAssertEqual(PanelKeyName.stringKey(for: "siri", outline: .gen1), "button.siri.gen1")
        XCTAssertEqual(PanelKeyName.stringKey(for: "menu", outline: .gen1), "button.menu.gen1")
        XCTAssertEqual(PanelKeyName.stringKey(for: "tv", outline: .gen1), "button.tv")
        XCTAssertTrue(PanelKeyName.isLocked("select"))
        XCTAssertFalse(PanelKeyName.isLocked("playPause"))
    }

    /// The VoiceOver element tree: one button per key, in Tab order, labelled with both
    /// bindings; the center press disabled with its reason; frames inside the view.
    func testAccessibilityElementTree() {
        let layout = DiagramLayout(geometry: RemoteGeometry.of(.gen23), contentSize: CGSize(width: 664, height: 760))
        let strings = DiagramAccessibilityStrings(single: "%1$@，单击 %2$@", singleAndDouble: "%1$@，单击 %2$@，双击 %3$@",
                                                  locked: "%@，不可用：固定为鼠标点击 / 拖拽")
        let items = DiagramAccessibility.items(layout: layout, strings: strings, name: { "名\($0)" }) { key in
            key == "playPause" ? PanelBindingText(single: "Enter", double: "Shift+Tab") : PanelBindingText(single: "Esc")
        }
        XCTAssertEqual(items.map(\.key), DiagramNavigation.keys(of: layout.geometry))
        XCTAssertEqual(items.first { $0.key == "playPause" }?.label, "名playPause，单击 Enter，双击 Shift+Tab")
        XCTAssertEqual(items.first { $0.key == "menu" }?.label, "名menu，单击 Esc")
        let center = items.first { $0.key == "select" }!
        XCTAssertFalse(center.isEnabled)
        XCTAssertEqual(center.label, "名select，不可用：固定为鼠标点击 / 拖拽")
        let bounds = CGRect(origin: .zero, size: layout.contentSize)
        for item in items {
            XCTAssertTrue(bounds.intersects(item.frame), item.key)
            XCTAssertGreaterThanOrEqual(item.frame.width, 44)
        }
    }

    // MARK: Which remote the diagram shows

    private let a = DeviceID("A"), b = DeviceID("B")

    func testFollowsThePressedRemoteUntilChosen() {
        var s = DiagramRemoteSelector()
        s.update(connected: [.init(id: a, model: .a2540, lastUsed: 1), .init(id: b, model: .a1513, lastUsed: 2)])
        XCTAssertEqual(s.shownDevice, b, "most recently used first")
        XCTAssertEqual(s.outline, .gen1)
        s.pressed(a)
        XCTAssertEqual(s.shownDevice, a)
        XCTAssertEqual(s.outline, .gen23)
        s.choose(.device(b))
        s.pressed(a)
        XCTAssertEqual(s.shownDevice, b, "locked by the user")
        s.panelClosed()
        s.pressed(a)
        XCTAssertEqual(s.shownDevice, a)
    }

    func testShownRemoteDisconnectingSwitchesAndReports() {
        var s = DiagramRemoteSelector()
        s.update(connected: [.init(id: a, model: .a2540, lastUsed: 5), .init(id: b, model: .a1513, lastUsed: 1)])
        s.choose(.device(a))
        let change = s.update(connected: [.init(id: b, model: .a1513, lastUsed: 1)])
        XCTAssertEqual(change, DiagramRemoteSelector.Switch(from: a, to: b))
        XCTAssertEqual(s.outline, .gen1)
        // Another one leaving does not move the diagram.
        s.update(connected: [.init(id: b, model: .a1513, lastUsed: 1), .init(id: a, model: .a2540, lastUsed: 9)])
        XCTAssertNil(s.update(connected: [.init(id: b, model: .a1513, lastUsed: 1)]))
        XCTAssertEqual(s.shownDevice, b)
    }

    func testAllDisconnectedKeepsTheLastOutline() {
        var s = DiagramRemoteSelector()
        s.update(connected: [.init(id: b, model: .a1513, lastUsed: 1)])
        XCTAssertNil(s.update(connected: []))
        XCTAssertNil(s.shownDevice)
        XCTAssertEqual(s.outline, .gen1)
        s.update(connected: [.init(id: a, model: .a2854, lastUsed: 3)])
        XCTAssertEqual(s.shownDevice, a)
    }

    func testPreviewChoice() {
        var s = DiagramRemoteSelector()
        s.update(connected: [])
        s.choose(.preview(.gen1))
        XCTAssertEqual(s.outline, .gen1)
        s.update(connected: [.init(id: a, model: .a2540, lastUsed: 1)])
        XCTAssertEqual(s.outline, .gen1, "a preview chosen by the user stays")
    }

    // MARK: Action catalog

    func testCategoryCountsMatchTheDesign() {
        let counts = ActionCatalog.Category.allCases.map { ActionCatalog.actions(in: $0).count }
        XCTAssertEqual(counts, [9, 6, 6, 9, 6, 12, 23, 4])
        // Every action is reachable from some category.
        let all = Set(ActionCatalog.Category.allCases.flatMap(ActionCatalog.actions(in:)))
        XCTAssertEqual(all, Set(RemoteAction.allCases))
    }

    func testSearchMatchesTitleUseAndAliasesGroupedByHomeCategory() {
        let text: (RemoteAction) -> ActionCatalog.Text = { action in
            switch action {
            case .space: return .init(title: "Space", use: "空格 · Claude 语音听写")
            case .rightCmd: return .init(title: "右 Cmd", use: "第三方语音输入")
            case .rightOpt: return .init(title: "右 Opt", use: "第三方语音输入")
            case .fn: return .init(title: "Fn", use: "微信 / 第三方语音输入")
            case .enter: return .init(title: "Enter", use: "提交输入", aliases: ["return"])
            default: return .init(title: action.rawValue)
            }
        }
        let results = ActionCatalog.search("语音", text: text)
        XCTAssertEqual(results.map(\.category), [.functionKeys, .modifiers])
        XCTAssertEqual(results[1].actions, [.rightCmd, .rightOpt, .fn])
        XCTAssertEqual(ActionCatalog.search("RETURN", text: text).first?.actions, [.enter])
        XCTAssertTrue(ActionCatalog.search("  ", text: text).isEmpty)
    }

    func testCapsAreShort() {
        for action in RemoteAction.allCases {
            XCTAssertFalse(ActionCatalog.cap(action).isEmpty)
            XCTAssertLessThanOrEqual(ActionCatalog.cap(action).count, 5, "\(action)")
        }
        XCTAssertEqual(ActionCatalog.cap(.cmdF12), "⌘F12")
        XCTAssertEqual(ActionCatalog.home(of: .ctrlC), .combos)
    }
}

final class RemoteNamingTests: XCTestCase {
    func testSameModelGetsANumber() {
        let ordinals = RemoteNaming.ordinals([(DeviceID("a"), .a2540), (DeviceID("b"), .a1513), (DeviceID("c"), .a2540), (DeviceID("d"), .a2540)])
        XCTAssertEqual(ordinals, [DeviceID("c"): 2, DeviceID("d"): 3])
    }
}

/// v2.3 F4: picker direction and height.
final class PickerPlacementTests: XCTestCase {
    /// Acceptance: in a 1180 × 760 window the click row's picker opens below at full 540.
    func testClickRowInTheDefaultWindowOpensBelowAtFullHeight() {
        // The click action button: toolbar 52 + inspector header and group title ≈ 156…188.
        let r = PickerPlacement.place(button: CGRect(x: 900, y: 156, width: 234, height: 32), toolbarBottom: 52, contentHeight: 760)
        XCTAssertEqual(r, .init(direction: .below, height: 540))
    }

    func testBelowShrinksDownTo360ThenGoesAbove() {
        XCTAssertEqual(PickerPlacement.place(button: CGRect(x: 0, y: 300, width: 10, height: 32), toolbarBottom: 52, contentHeight: 760),
                       .init(direction: .below, height: 760 - 332 - 12))
        XCTAssertEqual(PickerPlacement.place(button: CGRect(x: 0, y: 500, width: 10, height: 32), toolbarBottom: 52, contentHeight: 760),
                       .init(direction: .above, height: 500 - 52 - 12))
    }

    func testNeitherWayGoesLeft() {
        let r = PickerPlacement.place(button: CGRect(x: 0, y: 300, width: 10, height: 32), toolbarBottom: 52, contentHeight: 580)
        XCTAssertEqual(r.direction, .left)
        XCTAssertEqual(r.height, 580 - 64)
        XCTAssertLessThanOrEqual(PickerPlacement.place(button: CGRect(x: 0, y: 400, width: 10, height: 32), toolbarBottom: 52,
                                                       contentHeight: 2000).height, 540)
    }
}


/// Design QA P3: the pointer icon reaches the remote that drives the cursor.
final class PanelRemoteRowTests: XCTestCase {
    private func roster(_ ids: [(String, AppleRemoteModel, Bool)]) -> [RemoteRoster.Entry] {
        var r = RemoteRoster()
        r.update(connected: ids.filter(\.2).map { (id: DeviceID($0.0), model: $0.1) }, primary: nil, now: 10)
        return r.rows
    }

    func testCursorIconOnTheDrivingRemoteWithTwoConnected() {
        let entries = roster([("a", .a2540, true), ("b", .a1513, true)])
        let rows = PanelRemoteRow.rows(entries: entries, lastPress: [DeviceID("b"): 9], now: 10,
                                       cursorDevice: DeviceID("a"), shown: DeviceID("b"))
        XCTAssertEqual(rows.first { $0.id == DeviceID("a") }?.drivesCursor, true)
        XCTAssertEqual(rows.first { $0.id == DeviceID("b") }?.drivesCursor, false)
        XCTAssertEqual(rows.first { $0.id == DeviceID("b") }?.justUsed, true)
        XCTAssertEqual(rows.first { $0.id == DeviceID("b") }?.isShown, true)
    }

    func testNoCursorIconWithOneRemote() {
        let rows = PanelRemoteRow.rows(entries: roster([("a", .a2540, true)]), lastPress: [:], now: 10,
                                       cursorDevice: DeviceID("a"), shown: nil)
        XCTAssertEqual(rows.first?.drivesCursor, false)
    }

    /// The end-to-end mapping: a digitizer LocationID (the MT deviceID) to its remote.
    func testDigitizerLocationReachesTheRow() {
        let registry = DeviceRegistry(strategy: .default)
        let g = registry.start()
        _ = registry.interfaceAdded(DeviceInterfaceInfo(interfaceID: 1, vendorID: 0x4C, productID: 0x026D, locationID: 0xA8,
                                                        serialNumber: "x", primaryUsagePage: 0x0D, primaryUsage: 1), generation: g)
        _ = registry.interfaceAdded(DeviceInterfaceInfo(interfaceID: 2, vendorID: 0x4C, productID: 0x0266, locationID: 0xB8,
                                                        serialNumber: "y", primaryUsagePage: 0x0D, primaryUsage: 1), generation: g)
        let cursor = registry.device(ofDigitizerLocation: 0xB8)
        var r = RemoteRoster()
        r.update(connected: registry.devices.map { (id: $0.id, model: $0.model) }, primary: nil, now: 1)
        let rows = PanelRemoteRow.rows(entries: r.rows, lastPress: [:], now: 1, cursorDevice: cursor, shown: nil)
        XCTAssertEqual(rows.filter(\.drivesCursor).map(\.model), [.a1513])
    }

    /// v25: the popover stays 8 pt inside the window horizontally; the arrow stays on the button.
    func testArrowXKeepsThePopoverInsideTheWindow() {
        for inspector in [CGFloat(300), 280] {
            let content: CGFloat = 1180
            // The action button spans the inspector minus 20 (stack) + 12 (group box) each side.
            let button = CGRect(x: content - inspector + 32, y: 156, width: inspector - 64, height: 32)
            let x = PickerPlacement.arrowX(button: button, contentWidth: content)
            XCTAssertEqual(x, content - 210 - 8, "inspector \(inspector)")
            XCTAssertTrue(button.minX < x && x < button.maxX, "arrow on the button (inspector \(inspector))")
            XCTAssertLessThanOrEqual(x + 210, content - 8)
        }
        // A button with room to spare keeps its middle.
        let roomy = CGRect(x: 300, y: 100, width: 200, height: 32)
        XCTAssertEqual(PickerPlacement.arrowX(button: roomy, contentWidth: 1180), roomy.midX)
    }
}

