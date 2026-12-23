import XCTest
import UIKit

@MainActor
final class KeyboardPresentationTests: XCTestCase {
    private final class AttachedInputView: UIInputView {
        let keyboard: KeyboardView
        init(keyboard: KeyboardView) {
            self.keyboard = keyboard
            super.init(frame: keyboard.frame, inputViewStyle: .keyboard)
            allowsSelfSizing = true; addSubview(keyboard)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override var intrinsicContentSize: CGSize { keyboard.intrinsicContentSize }
        override func layoutSubviews() { super.layoutSubviews(); keyboard.frame = bounds }
    }
    private func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }
    private func button(_ id: String, in view: UIView) throws -> UIButton {
        try XCTUnwrap(descendants(view).first { $0.accessibilityIdentifier == id } as? UIButton)
    }
    private func capture(_ view: UIView, name: String) {
        let attachment = XCTAttachment(image: UIGraphicsImageRenderer(bounds: view.bounds).image {
            UIColor.systemBackground.setFill(); $0.fill(view.bounds); view.layer.render(in: $0.cgContext)
        })
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }

    func testInputRootRequestsPreferredHeightDespiteStaleHostProposal() throws {
        let keyboard = KeyboardView(frame: CGRect(x: 0, y: 0, width: 440, height: 224), session: KeyboardSession())
        defer { keyboard.stopInteractions() }
        let input = KeyboardInputView(keyboard: keyboard)
        input.frame = CGRect(x: 0, y: 0, width: 375, height: 224)
        for compact in [false, true, false] {
            keyboard.compact = compact
            for footer in [false, true] {
                keyboard.showsFooter = footer
                for factor in [CGFloat(0.85), 1, 1.6] {
                    keyboard.heightFactor = factor
                    let expected = keyboard.preferredHeight(for: 375)
                    XCTAssertEqual(input.intrinsicContentSize.height, expected, accuracy: 0.001,
                        "The root's width wins over the previous keyboard frame")
                    for staleHeight in [CGFloat(0), 224, 239, 500] {
                        let proposed = CGSize(width: 375, height: staleHeight)
                        XCTAssertEqual(input.systemLayoutSizeFitting(proposed).height, expected, accuracy: 0.001)
                        XCTAssertEqual(input.systemLayoutSizeFitting(proposed, withHorizontalFittingPriority: .required,
                            verticalFittingPriority: .required).height, expected, accuracy: 0.001)
                        XCTAssertEqual(input.systemLayoutSizeFitting(CGSize(width: 0, height: staleHeight)).height,
                            expected, accuracy: 0.001, "A compressed probe uses the root's current width")
                    }
                }
            }
        }
    }

    func testHeightPreferenceUpdatesOuterConstraintBeforeNextLayout() throws {
        let controller = KeyboardViewController()
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(x: 0, y: 0, width: 440, height: 224)
        let keyboard = try XCTUnwrap(descendants(controller.view).compactMap { $0 as? KeyboardView }.first)
        defer { keyboard.stopInteractions() }
        let height = try XCTUnwrap(controller.view.constraints.first { $0.identifier == "vime.keyboard.height" })
        for factor in [CGFloat(0.85), 1.6, 1] {
            keyboard.heightFactor = factor
            XCTAssertEqual(height.constant, keyboard.preferredHeight(for: 440), accuracy: 0.001,
                "Changing the preference must update the outer request synchronously")
        }
        controller.viewWillDisappear(false); controller.viewDidDisappear(false)
        controller.viewWillAppear(false)
        XCTAssertTrue(height.isActive)
        XCTAssertEqual(height.constant, keyboard.preferredHeight(for: 440), accuracy: 0.001)
    }

    func testHiddenInputRootKeepsPreferredHeightBeforeControllerReappears() throws {
        let controller = KeyboardViewController()
        controller.loadViewIfNeeded()
        let input = try XCTUnwrap(controller.view as? KeyboardInputView)
        let keyboard = try XCTUnwrap(input.keyboard)
        input.frame = CGRect(x: 0, y: 0, width: 440, height: 224)
        keyboard.heightFactor = 1.6
        controller.viewWillDisappear(false)
        controller.viewDidDisappear(false)
        XCTAssertNil(input.keyboard, "Releasing the hidden keyboard must remain possible")
        for width in [CGFloat(440), 375] {
            input.bounds.size = CGSize(width: width, height: 224)
            let expected = keyboard.preferredHeight(for: width)
            XCTAssertEqual(input.intrinsicContentSize.height, expected, accuracy: 0.001)
            XCTAssertEqual(input.systemLayoutSizeFitting(input.bounds.size).height, expected, accuracy: 0.001)
            XCTAssertEqual(input.systemLayoutSizeFitting(input.bounds.size,
                withHorizontalFittingPriority: .required, verticalFittingPriority: .required).height,
                expected, accuracy: 0.001)
        }
        controller.viewWillAppear(false)
        let height = try XCTUnwrap(input.constraints.first { $0.identifier == "vime.keyboard.height" })
        XCTAssertTrue(height.isActive)
        XCTAssertEqual(height.constant, keyboard.preferredHeight(for: input.bounds.width), accuracy: 0.001)
    }

    func testHiddenRootKeepsAnExplicitHeightThroughoutHostMeasurement() throws {
        let controller = KeyboardViewController()
        controller.loadViewIfNeeded()
        let input = try XCTUnwrap(controller.view as? KeyboardInputView)
        let keyboard = try XCTUnwrap(input.keyboard)
        input.bounds.size = CGSize(width: 440, height: 224)
        keyboard.heightFactor = 1.6
        let expected = keyboard.preferredHeight(for: 440)
        let height = try XCTUnwrap(input.constraints.first { $0.identifier == "vime.keyboard.height" })
        controller.viewWillDisappear(false)
        controller.viewDidDisappear(false)
        // The host can lay out its retained root before sending another
        // appearance callback. Releasing the content must not release sizing.
        XCTAssertTrue(height.isActive, "A retained input must remain explicitly sized while hidden")
        XCTAssertEqual(height.constant, expected, accuracy: 0.001)
        let wrapper = UIView()
        input.translatesAutoresizingMaskIntoConstraints = false
        wrapper.addSubview(input)
        let previousHeight = wrapper.heightAnchor.constraint(equalToConstant: 224)
        previousHeight.priority = .init(751)
        NSLayoutConstraint.activate([
            input.topAnchor.constraint(equalTo: wrapper.topAnchor),
            input.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor),
            input.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor),
            input.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor), previousHeight
        ])
        let measured = wrapper.systemLayoutSizeFitting(CGSize(width: 440, height: 0),
            withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
        XCTAssertEqual(measured.height, expected, accuracy: 1 / input.traitCollection.displayScale,
            "A wrapper's old height must not outrank the hidden root's sizing contract")
        XCTAssertNil(input.keyboard)
    }

    func testPortraitFitsShortReconnectFrameAndKeepsBottomRowHittable() throws {
        let keyboard = KeyboardView(frame: .zero, session: KeyboardSession())
        defer { keyboard.stopInteractions() }
        keyboard.showsFooter = false
        keyboard.heightFactor = 1
        let preferred = keyboard.preferredHeight(for: 440)
        for height in [CGFloat(224), 239, preferred, preferred + 12] {
            keyboard.frame = CGRect(x: 0, y: 0, width: 440, height: height)
            keyboard.layoutIfNeeded()
            let surface = try XCTUnwrap(descendants(keyboard).compactMap { $0 as? KeyboardTouchSurface }.first)
            for region in surface.regions {
                XCTAssertTrue(keyboard.bounds.contains(region.body), "Every row must fit the host's actual portrait frame")
            }
            for id in ["vime.key.space", "vime.key.return"] {
                let key = try button(id, in: keyboard)
                XCTAssertGreaterThanOrEqual(key.bounds.height, 36)
                XCTAssertLessThan(key.frame.maxY, height)
                XCTAssertLessThan(height - key.frame.maxY, 2)
            }
            let emoji = try XCTUnwrap(descendants(keyboard).first { $0.accessibilityLabel == "表情" } as? UIButton)
            let center = emoji.convert(CGPoint(x: emoji.bounds.midX, y: emoji.bounds.midY), to: keyboard)
            XCTAssertTrue(keyboard.bounds.contains(center))
            XCTAssertNotNil(keyboard.hitTest(center, with: nil))
            XCTAssertTrue(surface.resolvedKey(at: surface.convert(center, from: keyboard)) === emoji)
            let space = try button("vime.key.space", in: keyboard)
            XCTAssertEqual(surface.regions.filter { $0.body.minY == space.frame.minY }.count, 6)
            XCTAssertEqual(keyboard.preferredHeight(for: 440), preferred,
                "An imposed short frame must never become the next preferred size")
            if height == 224 { capture(keyboard, name: "portrait-short-reconnect-complete-bottom-row") }
        }
    }

    func testLandscapeToolbarAndAllRowsStaySeparatedAcrossSizesAndPages() throws {
        let keyboard = KeyboardView(frame: .zero, session: KeyboardSession())
        defer { keyboard.stopInteractions() }
        keyboard.compact = true
        keyboard.showsFooter = false
        for width in [CGFloat(568), 680, 956] {
            for factor in [CGFloat(0.85), 1, 1.6] {
                keyboard.heightFactor = factor
                for type in [UIKeyboardType.default, .numberPad] {
                    keyboard.keyboardType = type
                    keyboard.frame = CGRect(x: 0, y: 0, width: width,
                        height: keyboard.preferredHeight(for: width))
                    keyboard.layoutIfNeeded()
                    let surface = try XCTUnwrap(descendants(keyboard).compactMap { $0 as? KeyboardTouchSurface }.first)
                    let firstKeyY = try XCTUnwrap(surface.regions.map { $0.body.minY }.min())
                    let controls = try [button("vime.brand.settings", in: keyboard),
                        button("vime.candidates.expand", in: keyboard),
                        XCTUnwrap(descendants(keyboard).first { $0.accessibilityLabel == "切换平假名和片假名" } as? UIButton)]
                    for control in controls {
                        let frame = control.convert(control.bounds, to: keyboard)
                        XCTAssertGreaterThanOrEqual(frame.minY, 8)
                        XCTAssertGreaterThanOrEqual(firstKeyY - frame.maxY, 8,
                            "The toolbar needs breathing room above the first key row")
                    }
                    let brand = controls[0].convert(controls[0].bounds, to: keyboard)
                    let arrow = controls[1].convert(controls[1].bounds, to: keyboard)
                    let mode = controls[2].convert(controls[2].bounds, to: keyboard)
                    XCTAssertEqual(arrow.minX - mode.maxX, max(8, 44 - mode.width), accuracy: 0.001,
                        "Trailing targets must have at least 44 points between their centers")
                    if type == .default {
                        let q = try button("vime.key.q", in: keyboard)
                        let p = try button("vime.key.p", in: keyboard)
                        XCTAssertEqual(brand.minX, q.frame.minX, accuracy: 0.001)
                        XCTAssertEqual(arrow.maxX, p.frame.maxX, accuracy: 0.001)
                    }
                    for region in surface.regions {
                        XCTAssertTrue(keyboard.bounds.contains(region.body))
                        XCTAssertGreaterThanOrEqual(keyboard.bounds.maxY - region.body.maxY, 1)
                        for other in surface.regions where other.key !== region.key {
                            XCTAssertFalse(region.body.intersects(other.body), "Painted keys must stay separated")
                        }
                    }
                    if factor == 0.85 {
                        capture(keyboard, name: "landscape-\(Int(width))-\(type.rawValue)-complete-layout")
                    }
                }
            }
        }
    }

    func testLandscapeHeadersAndPanelsShareKeyPlaneEdges() throws {
        for width in [CGFloat(568), 722, 956] {
            let session = KeyboardSession()
            let keyboard = KeyboardView(frame: .zero, session: session)
            defer { keyboard.stopInteractions() }
            keyboard.compact = true; keyboard.showsFooter = false
            keyboard.frame = CGRect(x: 0, y: 0, width: width, height: keyboard.preferredHeight(for: width))
            keyboard.layoutIfNeeded()
            let q = try button("vime.key.q", in: keyboard)
            let p = try button("vime.key.p", in: keyboard)
            let left = q.frame.minX, right = p.frame.maxX
            _ = session.type("nihongo"); session.onCandidatesChange?(); keyboard.layoutIfNeeded()
            let strip = try XCTUnwrap(descendants(keyboard).first { $0.accessibilityIdentifier == "vime.candidates" })
            let stripFrame = strip.convert(strip.bounds, to: keyboard)
            let arrow = try button("vime.candidates.expand", in: keyboard)
            XCTAssertEqual(stripFrame.minX, left, accuracy: 0.001)
            XCTAssertGreaterThanOrEqual(arrow.frame.midX - stripFrame.maxX, 22)
            capture(keyboard, name: "landscape-\(Int(width))-candidate-strip")
            arrow.sendActions(for: .touchUpInside); keyboard.layoutIfNeeded()
            let title = try XCTUnwrap(descendants(keyboard).first { $0.accessibilityIdentifier == "vime.candidates.title" })
            let close = try button("vime.panel.close", in: keyboard)
            let range = try [button("vime.segment.shorten", in: keyboard), button("vime.segment.lengthen", in: keyboard), button("vime.segment.whole", in: keyboard)]
            XCTAssertEqual(title.frame.minX, left, accuracy: 0.001)
            XCTAssertEqual(close.frame.maxX, right, accuracy: 0.001)
            if !range[0].isHidden {
                let controls = [title] + range + [close]
                for (first, second) in zip(controls, controls.dropFirst()) {
                    XCTAssertGreaterThanOrEqual(second.frame.minX - first.frame.maxX, 8)
                    XCTAssertEqual(first.frame.midY, second.frame.midY, accuracy: 0.001)
                }
            }
            capture(keyboard, name: "landscape-\(Int(width))-expanded-candidates")
            close.sendActions(for: .touchUpInside); session.reset(); session.onCandidatesChange?(); keyboard.layoutIfNeeded()
            try button("vime.brand.settings", in: keyboard).sendActions(for: .touchUpInside)
            keyboard.layoutIfNeeded()
            let settings = try XCTUnwrap(descendants(keyboard).first { $0.accessibilityIdentifier == "vime.settings" })
            settings.layoutIfNeeded()
            let stack = try XCTUnwrap(settings.subviews.compactMap { $0 as? UIStackView }.first)
            // Auto Layout rounds the stack to physical pixels; manual key
            // frames retain subpixel coordinates until rendering.
            let pixel = 1 / keyboard.traitCollection.displayScale
            XCTAssertEqual(stack.frame.minX, left, accuracy: pixel)
            XCTAssertEqual(stack.frame.maxX, right, accuracy: pixel)
            capture(keyboard, name: "landscape-\(Int(width))-settings")
            try button("vime.panel.close", in: keyboard).sendActions(for: .touchUpInside)
            let emoji = try XCTUnwrap(descendants(keyboard).first { $0.accessibilityLabel == "表情" } as? UIButton)
            emoji.sendActions(for: .touchUpInside); keyboard.layoutIfNeeded()
            let panel = try XCTUnwrap(descendants(keyboard).compactMap { $0 as? KeyboardSymbolPanel }.first)
            for mode in [KeyboardSymbolPanel.Mode.emoji, .kaomoji, .symbols] {
                panel.selectMode(mode); panel.layoutIfNeeded()
                let symbolClose = try button("vime.symbols.close", in: panel)
                let tabs = try XCTUnwrap(descendants(panel).first { $0.accessibilityIdentifier == "vime.symbols.mode" })
                let grid = try XCTUnwrap(descendants(panel).first { $0.accessibilityIdentifier == "vime.symbols.grid" })
                XCTAssertEqual(tabs.isHidden, mode == .symbols, "Only the emoji panel has the 表情 / 颜文字 slider")
                if mode != .symbols {
                    XCTAssertEqual(tabs.frame.minX, left, accuracy: 0.001)
                    XCTAssertLessThanOrEqual(tabs.frame.maxX + 8, symbolClose.frame.minX)
                }
                XCTAssertEqual(symbolClose.frame, close.frame)
                let viewport = try XCTUnwrap(descendants(panel).first { $0.accessibilityIdentifier == "vime.symbols.pages" })
                let viewportFrame = viewport.convert(viewport.bounds, to: keyboard)
                XCTAssertEqual(viewportFrame.minX, left, accuracy: 0.001)
                XCTAssertEqual(viewportFrame.maxX, right, accuracy: 0.001)
                let gridFrame = grid.convert(grid.bounds, to: keyboard)
                // UIScrollView rounds large page offsets to display pixels.
                // The viewport must align exactly; rendered cells within it
                // can differ by the subpixel remainder of that rounding.
                XCTAssertEqual(gridFrame.minX, left, accuracy: pixel)
                XCTAssertEqual(gridFrame.maxX, right, accuracy: pixel)
                capture(keyboard, name: "landscape-\(Int(width))-symbols-\(mode.rawValue)")
            }
        }
    }

    func testLandscapeMinimumFillsAvailableHeightWithoutDuplicatingSystemFooter() throws {
        let keyboard = KeyboardView(frame: .zero, session: KeyboardSession())
        defer { keyboard.stopInteractions() }
        keyboard.heightFactor = CGFloat(KeyboardPreferences.heightRange.lowerBound)
        for width in [CGFloat(568), 680, 956] {
            for footer in [false, true] {
                keyboard.compact = true
                keyboard.showsFooter = footer
                keyboard.frame = CGRect(x: 0, y: 0, width: width, height: keyboard.preferredHeight(for: width))
                keyboard.layoutIfNeeded()
                let space = try button("vime.key.space", in: keyboard)
                let enter = try button("vime.key.return", in: keyboard)
                for key in [space, enter] {
                    XCTAssertGreaterThanOrEqual(key.bounds.height, 39)
                    let remaining = keyboard.bounds.maxY - key.frame.maxY
                    if footer {
                        XCTAssertGreaterThanOrEqual(remaining, 36, "Our own globe needs its footer")
                    } else {
                        XCTAssertGreaterThanOrEqual(remaining, 1)
                        XCTAssertLessThanOrEqual(remaining, 2,
                            "System controls outside the input view must not leave a second empty footer inside it")
                    }
                    let point = key.convert(CGPoint(x: key.bounds.midX, y: key.bounds.midY), to: keyboard)
                    XCTAssertNotNil(keyboard.hitTest(point, with: nil))
                }
                let minimum = keyboard.bounds.height
                keyboard.heightFactor = 1
                XCTAssertEqual(keyboard.preferredHeight(for: width), minimum, accuracy: 0.001)
                keyboard.heightFactor = CGFloat(KeyboardPreferences.heightRange.lowerBound)
            }
        }
        keyboard.compact = false
        let shortPortrait = keyboard.preferredHeight(for: 440)
        keyboard.heightFactor = 1
        XCTAssertGreaterThan(keyboard.preferredHeight(for: 440), shortPortrait,
            "Rotating back must preserve the portrait height preference")
    }

    func testLandscapeFitsActualHostHeightWithoutGrowingIntrinsicSize() throws {
        let keyboard = KeyboardView(frame: .zero, session: KeyboardSession())
        defer { keyboard.stopInteractions() }
        keyboard.compact = true
        keyboard.heightFactor = 0.85
        for footer in [false, true] {
            keyboard.showsFooter = footer
            let preferred = keyboard.preferredHeight(for: 722)
            // UIKit keeps the input view's height through a rotation, so a
            // shorter portrait height can arrive here too (-12 on a 402 pt phone).
            for extra in [CGFloat(-12), 0, 9, 17] {
                keyboard.frame = CGRect(x: 0, y: 0, width: 722, height: preferred + extra)
                keyboard.layoutIfNeeded()
                let space = try button("vime.key.space", in: keyboard)
                let margin = keyboard.bounds.maxY - space.frame.maxY
                XCTAssertEqual(margin, footer ? 37.95 : 1.95, accuracy: 0.001,
                    "The actual host height belongs to the key plane: no blank band, no clipped row")
                let first = try button("vime.key.q", in: keyboard)
                let toolbar = try button("vime.brand.settings", in: keyboard)
                XCTAssertEqual(first.frame.minY - toolbar.frame.maxY, 8, accuracy: 0.001)
                XCTAssertEqual(keyboard.intrinsicContentSize.height, preferred, accuracy: 0.001,
                    "An imposed host height must not cause a growing height feedback loop")
            }
            keyboard.heightFactor = 1.6
            keyboard.frame.size.height = preferred
            keyboard.setNeedsLayout(); keyboard.layoutIfNeeded()
            let space = try button("vime.key.space", in: keyboard)
            XCTAssertEqual(keyboard.bounds.maxY - space.frame.maxY, footer ? 37.95 : 1.95, accuracy: 0.001,
                "A tall portrait preference must not overflow a smaller actual landscape view")
            XCTAssertGreaterThanOrEqual(space.bounds.height, 39)
            keyboard.heightFactor = 0.85
        }
    }

    func testHeldPreviewStaysAboveCandidatesAfterLayoutAndPublication() throws {
        let session = KeyboardSession()
        let keyboard = KeyboardView(frame: CGRect(x: 0, y: 0, width: 440, height: 350), session: session)
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = UIViewController()
        window.rootViewController?.view.addSubview(keyboard); window.isHidden = false
        defer { keyboard.stopInteractions(); window.isHidden = true }
        _ = session.type("nihongo"); session.onCandidatesChange?(); keyboard.layoutIfNeeded()
        let surface = try XCTUnwrap(descendants(keyboard).compactMap { $0 as? KeyboardTouchSurface }.first)
        let q = try XCTUnwrap(surface.regions.first { $0.key.accessibilityIdentifier == "vime.key.q" })
        q.key.showsPreview = true
        q.key.previewHold = 0 // Released, it goes at once; the hold has its own test.
        let p = CGPoint(x: q.body.midX, y: q.body.midY)
        surface.beginPress(id: 1, at: p)
        // Reproduce a candidate publication and keyboard relayout while held.
        session.onCandidatesChange?(); keyboard.setNeedsLayout(); keyboard.layoutIfNeeded()
        let bubble = try XCTUnwrap(descendants(keyboard).first { $0.accessibilityIdentifier == "vime.swipe.preview" })
        let strip = try XCTUnwrap(descendants(keyboard).first { $0.accessibilityIdentifier == "vime.candidates" })
        var ancestor = strip
        while ancestor.superview !== keyboard { ancestor = try XCTUnwrap(ancestor.superview) }
        var previewRoot = bubble
        while previewRoot.superview !== keyboard { previewRoot = try XCTUnwrap(previewRoot.superview) }
        XCTAssertGreaterThan(try XCTUnwrap(keyboard.subviews.firstIndex(of: previewRoot)),
            try XCTUnwrap(keyboard.subviews.firstIndex(of: ancestor)), "A held preview must stay above header/candidates after any layout")
        XCTAssertEqual(bubble.alpha, 1)
        XCTAssertEqual(try XCTUnwrap(bubble.layer.backgroundColor).alpha, 1, "The preview fill is opaque; it sits on the layer under the shadow")
        XCTAssertFalse(previewRoot.isUserInteractionEnabled, "Preview must not intercept keyboard/candidate touches")
        capture(keyboard, name: "opaque-key-preview-over-candidates")
        surface.endPress(id: 1, at: p)
        XCTAssertFalse(descendants(keyboard).contains { $0.accessibilityIdentifier == "vime.swipe.preview" })
        XCTAssertEqual(session.raw, "nihongoq")
    }

    func testReleasedPreviewStaysForTheChosenTimeThenHides() throws {
        let session = KeyboardSession()
        let keyboard = KeyboardView(frame: CGRect(x: 0, y: 0, width: 440, height: 350), session: session)
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = UIViewController()
        window.rootViewController?.view.addSubview(keyboard); window.isHidden = false
        defer { keyboard.stopInteractions(); window.isHidden = true }
        keyboard.layoutIfNeeded()
        let surface = try XCTUnwrap(descendants(keyboard).compactMap { $0 as? KeyboardTouchSurface }.first)
        let regions = surface.regions
        let q = try XCTUnwrap(regions.first { $0.key.accessibilityIdentifier == "vime.key.q" })
        let w = try XCTUnwrap(regions.first { $0.key.accessibilityIdentifier == "vime.key.w" })
        let previews = { self.descendants(keyboard).filter { $0.accessibilityIdentifier == "vime.swipe.preview" } }
        for key in [q.key, w.key] { key.showsPreview = true; key.previewHold = 0.2 }
        let p = CGPoint(x: q.body.midX, y: q.body.midY)
        surface.beginPress(id: 1, at: p)
        surface.endPress(id: 1, at: p)
        XCTAssertEqual(session.raw, "q", "the character is typed on release, not delayed")
        XCTAssertEqual(previews().count, 1, "the bubble stays after a quick tap")
        XCTAssertTrue(q.key.isHoldingPreview)
        // Pressing the same key again reuses the bubble.
        surface.beginPress(id: 2, at: p)
        XCTAssertEqual(previews().count, 1)
        XCTAssertFalse(q.key.isHoldingPreview)
        surface.endPress(id: 2, at: p)
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        XCTAssertTrue(previews().isEmpty, "the bubble hides once the time is up")
        XCTAssertFalse(q.key.isHoldingPreview)
        // A cancelled press hides at once.
        let wp = CGPoint(x: w.body.midX, y: w.body.midY)
        surface.beginPress(id: 3, at: wp)
        keyboard.stopInteractions()
        XCTAssertTrue(previews().isEmpty)
        // 0 keeps the old behaviour: gone on release.
        q.key.previewHold = 0
        surface.beginPress(id: 4, at: p)
        surface.endPress(id: 4, at: p)
        XCTAssertTrue(previews().isEmpty)
    }

    func testLetterKeysHoldTheirPreviewBriefly() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "PreviewHold-\(UUID().uuidString)"))
        let prefs = KeyboardPreferences(defaults: defaults)
        prefs.previewHold = 0.3 // An earlier version's setting no longer counts.
        let keyboard = KeyboardView(frame: CGRect(x: 0, y: 0, width: 440, height: 350), session: KeyboardSession(), preferences: prefs)
        defer { keyboard.stopInteractions() }
        XCTAssertFalse(keyboard.letterKeys.isEmpty)
        XCTAssertTrue(keyboard.letterKeys.allSatisfy { $0.previewHold == 0.07 })
    }

    func testSymbolTopSpacingInInputViewSurvivesReopenAndResize() throws {
        let keyboard = KeyboardView(frame: CGRect(x: 0, y: 0, width: 440, height: 350), session: KeyboardSession())
        let input = AttachedInputView(keyboard: keyboard)
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = UIViewController(); window.makeKeyAndVisible()
        input.frame.origin.y = window.bounds.height - input.bounds.height
        window.rootViewController?.view.addSubview(input)
        defer { keyboard.stopInteractions(); window.isHidden = true }
        keyboard.layoutIfNeeded()
        let emoji = try XCTUnwrap(descendants(keyboard).first { $0.accessibilityLabel == "表情" } as? UIButton)
        emoji.sendActions(for: .touchUpInside); keyboard.layoutIfNeeded()
        let panel = try XCTUnwrap(descendants(keyboard).compactMap { $0 as? KeyboardSymbolPanel }.first)
        panel.layoutIfNeeded()
        let close = try button("vime.symbols.close", in: panel)
        let modes = try XCTUnwrap(descendants(panel).first { $0.accessibilityIdentifier == "vime.symbols.mode" })
        let categories = try XCTUnwrap(descendants(panel).first { $0.accessibilityIdentifier == "vime.symbols.categories" })
        capture(input, name: "symbol-top-spacing")
        // Portrait: categories on top, ABC and the mode slider in a bottom bar.
        let initial = categories.frame.minY
        func bottomBarHolds() {
            XCTAssertEqual(close.frame.maxY, panel.bounds.height - KeyboardSymbolPanel.bottomGap, accuracy: 0.001)
            XCTAssertEqual(modes.frame.midY, close.frame.midY, accuracy: 0.001)
        }
        bottomBarHolds()
        XCTAssertGreaterThan(initial, 0, "Own a fixed top inset instead of allowing edge-flush controls")
        let controller = KeyboardViewController()
        controller.loadViewIfNeeded()
        let initialKeyboard = try XCTUnwrap(descendants(controller.view).compactMap { $0 as? KeyboardView }.first)
        let height = try XCTUnwrap(controller.view.constraints.first { $0.identifier == "vime.keyboard.height" })
        XCTAssertEqual(height.constant, initialKeyboard.preferredHeight(for: controller.view.bounds.width), accuracy: 0.001,
            "The very first height must match loaded preferences/footer, not a temporary default")
        let beforeLayout = height.constant
        controller.viewWillLayoutSubviews(); controller.viewWillLayoutSubviews()
        XCTAssertEqual(height.constant, beforeLayout, accuracy: 0.001)
        for factor in [CGFloat(1.3), 1] {
            keyboard.heightFactor = factor
            input.frame.size.height = keyboard.preferredHeight(for: input.bounds.width)
            input.setNeedsLayout()
            input.layoutIfNeeded(); keyboard.layoutIfNeeded(); panel.layoutIfNeeded()
            XCTAssertEqual(categories.frame.minY, initial, accuracy: 0.001)
            XCTAssertEqual(panel.frame, keyboard.bounds)
            bottomBarHolds()
        }
        close.sendActions(for: .touchUpInside)
        emoji.sendActions(for: .touchUpInside); keyboard.layoutIfNeeded(); panel.layoutIfNeeded()
        XCTAssertEqual(categories.frame.minY, initial, accuracy: 0.001)
        bottomBarHolds()
    }
}
