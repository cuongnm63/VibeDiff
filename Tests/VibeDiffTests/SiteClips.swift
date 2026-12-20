import AppKit
import AVFoundation
import Testing
@testable import VibeDiff
@testable import VibeDiffCore
import VibeDiffTestSupport

/// Films the clips of the website in `website/` from the app's own window, drawn off screen, with an invented repository, `claude` and `gh`.
/// Runs only with VIBEDIFF_SITE_CLIPS=<folder>, best in release.
@Suite(.serialized) @MainActor
struct SiteClips {
    nonisolated static let out = ProcessInfo.processInfo.environment["VIBEDIFF_SITE_CLIPS"]
    nonisolated static var isOn: Bool { out != nil }

    // MARK: The clips

    @Test(.enabled(if: isOn)) func ask() async throws {
        let shop = try CoffeeShop(), claude = try TemporaryFolder()
        _ = try shop.fakeClaude().install(in: claude.url)
        let film = try await Film("ask", shop, size: NSSize(width: 1240, height: 775), claude: claude.url), controller = film.controller
        controller.split.splitView.setPosition(760, ofDividerAt: 1)
        let session = controller.chat.session, input = controller.chat.input
        #expect(await waitUntil { session.state == .running })
        controller.openFile("src/cart.ts", line: nil)
        #expect(await waitUntil { controller.code.isShowingCode })
        film.place(NSPoint(x: 1000, y: 640))
        await film.live(0.6)
        await film.type("The cart total ignores the coupon when an item is free. Can you fix it and run the tests?", into: input.textView, by: 3)
        await film.click(input.sendButton)
        var isEdited = false
        await film.live(14) {
            // What Claude's tool would do.
            if !isEdited, session.transcript.items.contains(where: { if case .tools(let calls) = $0.content { calls.contains { $0.name == "Edit" } } else { false } }) {
                isEdited = true
                shop.write("src/cart.ts", CoffeeShop.cartAfter)
                shop.write("test/cart.test.ts", CoffeeShop.test)
            }
            return session.hasOpenCard && controller.model.files.contains { $0.path == "src/cart.ts" }
        }
        controller.model.selection = controller.model.files.first { $0.path == "src/cart.ts" }
        await film.live(1.6)
        let card = try #require(film.find(PermissionCardView.self))
        await film.click(card.allowButton)
        await film.live(3.4)
        await film.hold(1.4)
        try await film.finish()
    }

    @Test(.enabled(if: isOn)) func read() async throws {
        let shop = try CoffeeShop()
        shop.change()
        let film = try await Film("read", shop, size: NSSize(width: 1120, height: 700)), controller = film.controller
        controller.split.sideItem.isCollapsed = true
        #expect(await waitUntil { controller.model.files.count >= 3 })
        controller.model.selection = controller.model.files.first { $0.path == "src/cart.ts" }
        #expect(await waitUntil { controller.code.headerPath == "src/cart.ts" && !controller.code.codeView.usageHints.isEmpty })
        film.place(NSPoint(x: 1010, y: 520))
        await film.live(0.9)
        for _ in 0..<4 {
            film.key = "\u{2325}\u{2193}"
            controller.nextChange(nil)
            await film.live(1)
        }
        film.key = nil
        controller.model.selection = controller.model.files.first { $0.path == "src/cart.ts" }
        await film.live(0.5)
        for mode in [DiffMode.split, .full, .unified] {
            await film.click(controller.modeControl.buttons[DiffMode.allCases.firstIndex(of: mode)!])
            await film.live(1.2)
        }
        try await film.finish()
    }

    @Test(.enabled(if: isOn)) func follow() async throws {
        let shop = try CoffeeShop()
        shop.change()
        let film = try await Film("follow", shop, size: NSSize(width: 1120, height: 700)), controller = film.controller, view = controller.code.codeView
        controller.split.sideItem.isCollapsed = true
        controller.showSidebar(.files)
        controller.openFile("src/cart.ts", line: nil)
        #expect(await waitUntil { controller.code.headerPath == "src/cart.ts" && view.usageHints.count >= 4 })
        await pump(0.5)
        film.place(NSPoint(x: 820, y: 560))
        await film.live(0.8)
        let column = view.columns.last!
        let row = try #require(view.gapRows.first { row in view.usageHint(row, in: column).map { controller.code.usageCounter.usages(atLine: $0.line)?.0.name } == "total" })
        let hint = try #require(view.usageHint(row, in: column))
        await film.click(at: view.convert(NSPoint(x: hint.area.midX, y: hint.area.midY), to: nil))
        controller.showUsages(line: hint.line, area: hint.area)
        await film.live(0.7)
        let list = try #require(controller.dropdown?.list)
        for index in 0..<min(3, list.rows.count) {
            let frame = list.table.convert(list.table.rect(ofRow: index), to: nil), panel = try #require(controller.dropdown)
            let point = panel.convertPoint(toScreen: NSPoint(x: frame.minX + 180 + CGFloat(index) * 24, y: frame.midY))
            await film.move(to: film.window.convertPoint(fromScreen: point), 0.35)
            list.hover(index)
            await film.live(0.45)
        }
        await film.press()
        list.onChoose(try #require(list.rows.dropFirst(2).first))
        await film.live(1.6)
        film.key = "\u{2325}\u{2318}\u{2190}"
        controller.goBack(nil)
        await film.live(1.6)
        film.key = nil
        await film.live(0.4)
        try await film.finish()
    }

    @Test(.enabled(if: isOn)) func search() async throws {
        let shop = try CoffeeShop()
        shop.change()
        let film = try await Film("search", shop, size: NSSize(width: 1120, height: 700)), controller = film.controller, panel = controller.searchPanel
        controller.split.sideItem.isCollapsed = true
        controller.openFile("src/menu.ts", line: nil)
        #expect(await waitUntil { controller.code.headerPath == "src/menu.ts" && controller.code.isShowingCode && !controller.code.codeView.usageHints.isEmpty })
        film.place(NSPoint(x: 980, y: 200))
        await film.live(0.6)
        film.key = "\u{21E7}\u{2318}F"
        controller.showSearchPanel(nil)
        await film.live(0.9)
        film.key = nil
        for letter in "discount" {
            panel.field.stringValue += String(letter)
            panel.field.onChange(panel.field.stringValue)
            await film.live(0.11)
        }
        await film.live(1.3)
        for _ in 0..<3 {
            film.key = "\u{2193}"
            _ = panel.field.onCommand(#selector(NSResponder.moveDown(_:)))
            await film.live(0.8)
        }
        film.key = "\u{21A9}"
        _ = panel.field.onCommand(#selector(NSResponder.insertNewline(_:)))
        await film.live(1.5)
        film.key = nil
        await film.live(0.4)
        try await film.finish()
    }

    @Test(.enabled(if: isOn)) func commit() async throws {
        let shop = try CoffeeShop()
        shop.change()
        let film = try await Film("commit", shop, size: NSSize(width: 1120, height: 700)), controller = film.controller, changes = controller.changes
        controller.split.sideItem.isCollapsed = true
        #expect(await waitUntil { controller.model.files.count >= 3 })
        controller.model.selection = controller.model.files.first { $0.path == "src/cart.ts" }
        #expect(await waitUntil { controller.code.headerPath == "src/cart.ts" })
        film.place(NSPoint(x: 700, y: 300))
        await film.live(0.7)
        film.key = "\u{2318}K"
        controller.openCommit(nil)
        await film.live(1)
        film.key = nil
        let row = try #require(changes.list.rows.firstIndex { $0.name == "receipt.ts" })
        let box = changes.list.table.convert(changes.list.table.rect(ofRow: row), to: nil)
        await film.click(at: NSPoint(x: box.minX + 53, y: box.midY))
        changes.list.onCheck(changes.list.rows[row].id)
        await film.live(0.6)
        await film.type("Keep the coupon when an item is free", into: changes.commitView.textView, by: 2)
        await film.click(changes.commitView.commitButton)
        await film.live(2.2)
        try await film.finish()
    }

    @Test(.enabled(if: isOn)) func review() async throws {
        let shop = try CoffeeShop(), gh = try FakeGitHub()
        try shop.answer(gh)
        shop.git(["remote", "add", "origin", "git@github.com:coffee/shop.git"])
        let film = try await Film("review", shop, size: NSSize(width: 1240, height: 775), appearance: .aqua, reviews: ReviewMonitors(make: { source in
            ReviewMonitor(source, pauses: .init(list: .seconds(5), open: .seconds(5), idle: .seconds(60)), isActive: { true }, connect: { GitHubClient(repositories: source.repositories, environment: gh.environment) })
        })), controller = film.controller
        controller.split.sideItem.isCollapsed = true
        controller.showReviews(nil)
        let list = controller.sidebar.reviews
        #expect(await waitUntil { list.rows.contains { $0.pull?.id.number == 128 } })
        film.place(NSPoint(x: 560, y: 260))
        await film.live(0.8)
        let index = try #require(list.rows.firstIndex { $0.pull?.id.number == 128 }), row = list.table.convert(list.table.rect(ofRow: index), to: nil)
        await film.click(at: NSPoint(x: row.minX + 130, y: row.midY))
        list.activate(index)
        await film.live(20) { controller.fileTabs.review?.fileList.arrangedSubviews.count ?? 0 > 2 }
        await film.live(1.4)
        let review = try #require(controller.fileTabs.review), file = try #require(review.fileList.arrangedSubviews[1] as? PullFileRow)
        await film.click(file)
        file.mouseDown(with: NSEvent())
        await film.live(2.6)
        controller.pullPanel?.close()
        await film.live(0.5)
        try shop.answer(gh, commented: "Good catch, and thanks for the test.")
        await film.type("Good catch, and thanks for the test.", into: review.composer.textView, by: 2)
        await film.click(review.composer.commentButton)
        await film.live(2.4)
        try await film.finish()
    }
}

// MARK: - The camera

/// Takes the window and what belongs to it, and draws a pointer and the keys on top.
@MainActor
private final class Film {
    private static let rate: Int32 = 24, width = 1680
    let window: NSWindow, controller: ProjectWindowController
    var key: String?
    private let name: String, pixels: CGSize, keep: [Any]
    private let writer: AVAssetWriter, input: AVAssetWriterInput, adaptor: AVAssetWriterInputPixelBufferAdaptor
    private var count: Int64 = 0, pointer = NSPoint.zero, press: CGFloat = 0, last: CGImage?

    init(_ name: String, _ shop: CoffeeShop, size: NSSize, appearance: NSAppearance.Name = .darkAqua, claude: URL? = nil, reviews: ReviewMonitors = ReviewMonitors()) async throws {
        PrivatePasteboard.install()
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApplication.shared.finishLaunching()
        self.name = name
        let storage = MemoryStorage(), root = shop.root, config = try TemporaryFolder()
        storage.write(NSStringFromRect(NSRect(x: 40, y: 40, width: size.width, height: size.height)), "VibeDiff.windowFrame")
        let environment = ["PATH": "/usr/bin:/bin", "CLAUDE_CONFIG_DIR": config.url.path]
        controller = ProjectWindowController(folder: root, startupCommand: nil, chat: { session in
            guard let claude else { return .failure(.notFound) }
            return ClaudeLaunch.prepare(folder: root, session: session, environment: environment, claudePath: claude.appendingPathComponent("claude").path)
        }, storage: storage, reviews: reviews)
        controller.accounts.home = root.path
        controller.runner.environment = { ["PATH": "/usr/bin:/bin", "HOME": "/var/empty"] }
        window = controller.window!
        keep = [shop, config]
        // Also for the windows that this one opens.
        NSApplication.shared.appearance = NSAppearance(named: appearance)
        window.appearance = NSAppearance(named: appearance)
        window.animationBehavior = .none
        window.setFrame(NSRect(x: 40, y: 40, width: size.width, height: size.height), display: true)
        controller.showWindow(nil)
        window.orderFrontRegardless()
        let height = Int(CGFloat(Self.width) * size.height / size.width) / 2 * 2
        pixels = CGSize(width: Self.width, height: height)
        let file = URL(fileURLWithPath: SiteClips.out!).appendingPathComponent(name + ".mp4")
        try? FileManager.default.removeItem(at: file)
        writer = try AVAssetWriter(outputURL: file, fileType: .mp4)
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Self.width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 1_500_000, AVVideoMaxKeyFrameIntervalKey: 240, AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel],
        ])
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: Self.width, kCVPixelBufferHeightKey as String: height,
        ])
        writer.shouldOptimizeForNetworkUse = true
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        #expect(await waitUntil { self.controller.model.hasList })
        await pump(0.6)
    }

    // MARK: Acting

    func place(_ point: NSPoint) { pointer = point }

    /// What happens in the window, for this long or until `done`.
    func live(_ seconds: Double, until done: () -> Bool = { false }) async {
        for _ in 0..<Int(seconds * Double(Self.rate)) {
            controller.chat.frameTick()
            take()
            await add()
            await pump(0.02)
            if done() { return }
        }
    }

    func hold(_ seconds: Double) async { for _ in 0..<Int(seconds * Double(Self.rate)) { await add() } }

    /// In the window's coordinates.
    func move(to target: NSPoint, _ seconds: Double = 0.55) async {
        let from = pointer, frames = max(1, Int(seconds * Double(Self.rate)))
        for frame in 1...frames {
            let t = CGFloat(frame) / CGFloat(frames), eased = t * t * (3 - 2 * t)
            pointer = NSPoint(x: from.x + (target.x - from.x) * eased, y: from.y + (target.y - from.y) * eased)
            await add()
        }
    }

    func press() async {
        for step in [0.35, 0.7, 1, 0.8, 0.4, 0] as [CGFloat] {
            press = step
            await add()
        }
    }

    func click(at point: NSPoint) async {
        await move(to: point)
        await press()
    }

    /// Moves there and clicks; a button does what it does.
    func click(_ view: NSView) async {
        await click(at: view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil))
        if let button = view as? NSButton { button.performClick(nil) }
    }

    func type(_ text: String, into view: NSTextView, by step: Int) async {
        await click(at: view.convert(NSPoint(x: 60, y: view.bounds.midY), to: nil))
        window.makeFirstResponder(view)
        var rest = Substring(text)
        while !rest.isEmpty {
            view.insertText(String(rest.prefix(step)), replacementRange: view.selectedRange())
            rest = rest.dropFirst(step)
            await live(0.045)
        }
        await live(0.3)
    }

    func find<View: NSView>(_ type: View.Type) -> View? {
        func look(_ view: NSView) -> View? { view as? View ?? view.subviews.lazy.compactMap(look).first }
        return window.contentView.flatMap(look)
    }

    // MARK: Taking pictures

    private func picture(of window: NSWindow) -> NSBitmapImageRep? {
        window.displayIfNeeded()
        guard let view = window.contentView?.superview, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    private var others: [NSWindow] {
        func below(_ window: NSWindow) -> [NSWindow] { ((window.childWindows ?? []) + window.sheets).filter(\.isVisible).flatMap { [$0] + below($0) } }
        return below(window)
    }

    private func take() {
        let scale = pixels.width / window.frame.width
        guard let context = CGContext(data: nil, width: Int(pixels.width), height: Int(pixels.height), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return }
        context.interpolationQuality = .high
        context.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        for shown in [window] + others {
            guard let image = picture(of: shown) else { continue }
            let frame = NSRect(x: shown.frame.minX - window.frame.minX, y: shown.frame.minY - window.frame.minY, width: shown.frame.width, height: shown.frame.height)
            context.saveGState()
            if shown !== window { context.setShadow(offset: CGSize(width: 0, height: -10), blur: 30, color: CGColor(gray: 0, alpha: 0.45)) }
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            context.addPath(CGPath(roundedRect: frame, cornerWidth: shown === window ? 0 : 10, cornerHeight: shown === window ? 0 : 10, transform: nil))
            context.clip()
            shown.effectiveAppearance.performAsCurrentDrawingAppearance {
                NSColor.windowBackgroundColor.setFill()
                frame.fill()
            }
            image.draw(in: frame)
            // The window that is filmed is never the active one, whose buttons have colors.
            for (kind, color) in [(NSWindow.ButtonType.closeButton, 0xFF5F57), (.miniaturizeButton, 0xFEBC2E), (.zoomButton, 0x28C840)] as [(NSWindow.ButtonType, Int)] {
                guard let button = shown.standardWindowButton(kind), !button.isHidden else { continue }
                let place = button.convert(button.bounds, to: nil), radius = 6.0
                NSColor(srgbRed: CGFloat(color >> 16) / 255, green: CGFloat(color >> 8 & 255) / 255, blue: CGFloat(color & 255) / 255, alpha: 1).setFill()
                NSBezierPath(ovalIn: NSRect(x: frame.minX + place.midX - radius, y: frame.minY + place.midY - radius, width: 2 * radius, height: 2 * radius)).fill()
            }
            context.endTransparencyLayer()
            context.restoreGState()
        }
        NSGraphicsContext.restoreGraphicsState()
        last = context.makeImage()
    }

    private func add() async {
        if last == nil { take() }
        while !input.isReadyForMoreMediaData { try? await Task.sleep(for: .milliseconds(5)) }
        var made: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &made)
        guard let buffer = made, let last else { return }
        CVPixelBufferLockBaseAddress(buffer, [])
        let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: Int(pixels.width), height: Int(pixels.height), bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        context.draw(last, in: CGRect(origin: .zero, size: pixels))
        let scale = pixels.width / window.frame.width
        context.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        if press > 0 {
            NSColor(srgbRed: 0.77, green: 0.23, blue: 0.87, alpha: 0.45 * press).setFill()
            let radius = 10 + 8 * press
            NSBezierPath(ovalIn: NSRect(x: pointer.x - radius, y: pointer.y - radius, width: 2 * radius, height: 2 * radius)).fill()
        }
        let arrow = NSCursor.arrow, size = NSSize(width: arrow.image.size.width * 1.25, height: arrow.image.size.height * 1.25)
        arrow.image.draw(in: NSRect(x: pointer.x - arrow.hotSpot.x * 1.25, y: pointer.y - size.height + arrow.hotSpot.y * 1.25, width: size.width, height: size.height))
        if let key {
            let text = NSAttributedString(string: key, attributes: [.font: NSFont.systemFont(ofSize: 25, weight: .medium), .foregroundColor: NSColor.white, .kern: 3]), width = text.size().width + 34
            let cap = NSRect(x: (window.frame.width - width) / 2, y: 30, width: width, height: 48)
            NSColor(srgbRed: 0.1, green: 0.1, blue: 0.14, alpha: 0.94).setFill()
            let path = NSBezierPath(roundedRect: cap, xRadius: 11, yRadius: 11)
            path.fill()
            NSColor(white: 1, alpha: 0.28).setStroke()
            path.stroke()
            text.draw(at: NSPoint(x: cap.minX + 18.5, y: cap.midY - text.size().height / 2))
        }
        NSGraphicsContext.restoreGraphicsState()
        CVPixelBufferUnlockBaseAddress(buffer, [])
        adaptor.append(buffer, withPresentationTime: CMTime(value: count, timescale: Self.rate))
        count += 1
    }

    func finish() async throws {
        input.markAsFinished()
        await writer.finishWriting()
        print("CLIP \(name) \(Double(count) / Double(Self.rate)) s, \(writer.status == .completed ? "ok" : String(describing: writer.error))")
        window.close()
    }
}

// MARK: - The scene

/// An invented repository.
private final class CoffeeShop {
    private let folder: TemporaryFolder
    let root: URL

    init() throws {
        folder = try TemporaryFolder()
        root = folder.url.appendingPathComponent("coffee-shop", isDirectory: true)
        git(["init", "-q", "-b", "main"])
        for (path, text) in Self.files { write(path, text) }
        git(["add", "-A"])
        git(["commit", "-q", "-m", "Add the menu, the cart and the checkout"])
    }

    func write(_ path: String, _ text: String) {
        let file = root.appendingPathComponent(path)
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? text.write(to: file, atomically: true, encoding: .utf8)
    }

    func git(_ arguments: [String]) {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-c", "user.name=Mai", "-c", "user.email=mai@example.com", "-c", "commit.gpgsign=false"] + arguments
        process.currentDirectoryURL = root
        process.environment = ["PATH": "/usr/bin:/bin", "GIT_CONFIG_GLOBAL": "/dev/null", "HOME": "/var/empty"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
        process.waitUntilExit()
        // The app commits with the repository's own settings.
        if arguments.first == "init" {
            git(["config", "user.name", "Mai"])
            git(["config", "user.email", "mai@example.com"])
        }
    }

    /// The change that the clips without a chat are about.
    func change() {
        write("src/cart.ts", Self.cartAfter)
        write("src/coupon.ts", Self.couponAfter)
        write("src/receipt.ts", Self.receiptAfter)
        write("test/cart.test.ts", Self.test)
        git(["add", "-N", "test/cart.test.ts"])
    }

    static let cart = """
    import { Coupon, discountFor } from "./coupon";

    export type Line = { name: string; price: number; quantity: number };

    export function subtotal(lines: Line[]): number {
      let sum = 0;
      for (const line of lines) sum += line.price * line.quantity;
      return sum;
    }

    export function total(lines: Line[], coupon?: Coupon): number {
      const amount = subtotal(lines);
      const paid = lines.every((line) => line.price > 0);
      if (coupon && paid) {
        return amount - discountFor(coupon, amount);
      }
      return amount;
    }

    export function count(lines: Line[]): number {
      return lines.reduce((sum, line) => sum + line.quantity, 0);
    }

    """

    static let cartAfter = """
    import { Coupon, discountFor } from "./coupon";

    export type Line = { name: string; price: number; quantity: number };

    export function subtotal(lines: Line[]): number {
      return lines.reduce((sum, line) => sum + line.price * line.quantity, 0);
    }

    export function total(lines: Line[], coupon?: Coupon): number {
      const amount = subtotal(lines);
      if (!coupon) {
        return amount;
      }
      const discount = discountFor(coupon, amount);
      return Math.max(0, amount - discount);
    }

    export function count(lines: Line[]): number {
      return lines.reduce((sum, line) => sum + line.quantity, 0);
    }

    """

    static let coupon = """
    export type Coupon = { code: string; percent: number };

    const coupons: Coupon[] = [
      { code: "WELCOME", percent: 10 },
      { code: "STUDENT", percent: 15 },
    ];

    export function findCoupon(code: string): Coupon | undefined {
      return coupons.find((coupon) => coupon.code === code);
    }

    export function discountFor(coupon: Coupon, amount: number): number {
      return Math.round(amount * coupon.percent) / 100;
    }

    """

    static let couponAfter = coupon.replacingOccurrences(of: "coupon.code === code", with: "coupon.code === code.trim().toUpperCase()")

    static let receipt = """
    import { Line, subtotal, total } from "./cart";
    import { Coupon } from "./coupon";

    /** What the printer at the counter gets. */
    export function receipt(lines: Line[], coupon?: Coupon): string {
      const rows = lines.map((line) => `${line.quantity} x ${line.name}`);
      rows.push(`Subtotal ${subtotal(lines).toFixed(2)}`);
      rows.push(`Total ${total(lines, coupon).toFixed(2)}`);
      return rows.join("\\n");
    }

    """

    static let receiptAfter = receipt.replacingOccurrences(of: "  rows.push(`Total", with: "  if (coupon) {\n    const discount = subtotal(lines) - total(lines, coupon);\n    rows.push(`${coupon.code} -${discount.toFixed(2)}`);\n  }\n  rows.push(`Total")

    static let test = """
    import { total } from "../src/cart";

    test("a free item keeps the coupon", () => {
      const lines = [
        { name: "Flat white", price: 4, quantity: 2 },
        { name: "Cookie", price: 0, quantity: 1 },
      ];
      expect(total(lines, { code: "WELCOME", percent: 10 })).toBe(7.2);
    });

    """

    private static let files = [
        "src/cart.ts": cart, "src/coupon.ts": coupon, "src/receipt.ts": receipt,
        "src/menu.ts": """
        export type Drink = { name: string; price: number; sizes: string[] };

        export const menu: Drink[] = [
          { name: "Espresso", price: 2.2, sizes: ["single", "double"] },
          { name: "Flat white", price: 4, sizes: ["small", "large"] },
          { name: "Cold brew", price: 4.5, sizes: ["small", "large"] },
        ];

        export function drink(name: string): Drink | undefined {
          return menu.find((item) => item.name === name);
        }

        """,
        "src/checkout.ts": """
        import { Line, total } from "./cart";
        import { findCoupon } from "./coupon";
        import { receipt } from "./receipt";

        export async function checkout(lines: Line[], code: string) {
          const coupon = findCoupon(code);
          // The discount is shown before the customer pays.
          const amount = total(lines, coupon);
          await pay(amount);
          return receipt(lines, coupon);
        }

        async function pay(amount: number) {
          await fetch("/api/pay", { method: "POST", body: String(amount) });
        }

        """,
        "src/components/CartView.tsx": """
        import { Line, count, total } from "../cart";

        export function CartView({ lines }: { lines: Line[] }) {
          return (
            <aside className="cart">
              <h2>{count(lines)} items</h2>
              <strong>{total(lines).toFixed(2)}</strong>
            </aside>
          );
        }

        """,
        "package.json": "{\n  \"name\": \"coffee-shop\",\n  \"scripts\": {\n    \"dev\": \"vite\",\n    \"test\": \"vitest\"\n  }\n}\n",
        "README.md": "# Coffee shop\n\nA small ordering app.\n",
        "scripts/deploy.sh": "#!/usr/bin/env bash\nset -euo pipefail\nnpm run build\n",
    ]

    // MARK: Claude

    private var made = 0

    func fakeClaude() -> FakeClaude {
        let session = "0b9c8d7e-6f5a-4b3c-9d2e-1f0a9b8c7d6e", root = root.path
        func json(_ value: [String: Any]) -> String { String(decoding: try! JSONSerialization.data(withJSONObject: value, options: [.withoutEscapingSlashes, .sortedKeys]), as: UTF8.self) }
        func line(_ value: [String: Any]) -> String {
            made += 1
            return json(value.merging(["session_id": session, "parent_tool_use_id": NSNull(), "uuid": String(format: "00000000-0000-4000-8000-%012d", made)]) { $1 })
        }
        func assistant(_ id: String, _ block: [String: Any]) -> String {
            line(["type": "assistant", "message": ["id": id, "type": "message", "role": "assistant", "model": "claude-opus-5-5", "content": [block]]])
        }
        func say(_ id: String, _ text: String) -> [String] {
            func event(_ event: [String: Any]) -> String { line(["type": "stream_event", "event": event, "api_message_id": id]) }
            var lines = [event(["type": "message_start", "message": ["id": id, "type": "message", "role": "assistant", "content": []]]), event(["type": "content_block_start", "index": 0, "content_block": ["type": "text", "text": ""]])]
            var rest = Substring(text)
            while !rest.isEmpty {
                lines.append(event(["type": "content_block_delta", "index": 0, "delta": ["type": "text_delta", "text": String(rest.prefix(14))]]))
                rest = rest.dropFirst(14)
            }
            return lines + [assistant(id, ["type": "text", "text": text]), event(["type": "content_block_stop", "index": 0]), event(["type": "message_stop"])]
        }
        func result(_ id: String, _ text: String) -> String { line(["type": "user", "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": id, "content": text, "is_error": false]]]]) }
        func tool(_ id: String, _ name: String, _ input: [String: Any], _ text: String) -> [String] { [assistant("msg_" + id, ["type": "tool_use", "id": id, "name": name, "input": input]), result(id, text)] }
        let run: [String: Any] = ["command": "npm test", "description": "Run the unit tests"]
        var lines = [json(["type": "system", "subtype": "init", "cwd": root, "session_id": session, "model": "claude-opus-5-5", "permissionMode": "default", "claude_code_version": "2.1.352", "tools": ["Bash", "Edit", "Read", "Write"]])]
        lines += say("msg_a", "I'll look at the cart and the coupon code first.")
        lines += tool("t1", "Read", ["file_path": root + "/src/cart.ts"], "1") + tool("t2", "Read", ["file_path": root + "/src/coupon.ts"], "1")
        lines += say("msg_b", "Found it. `total` only applies the coupon when **every** line has a price, so one free cookie drops the discount:\n\n```ts\nconst paid = lines.every((line) => line.price > 0);\n```\n\nThe coupon now goes on the whole subtotal, and the total never falls below zero.")
        lines += tool("t3", "Edit", ["file_path": root + "/src/cart.ts", "old_string": "if (coupon && paid) {", "new_string": "if (!coupon) {"], "Updated.")
        lines += tool("t4", "Write", ["file_path": root + "/test/cart.test.ts", "content": Self.test], "Created.")
        lines.append(assistant("msg_c", ["type": "tool_use", "id": "t5", "name": "Bash", "input": run]))
        lines.append(json(["type": "control_request", "request_id": "req_1", "request": ["subtype": "can_use_tool", "tool_name": "Bash", "display_name": "Bash", "tool_use_id": "t5", "input": run, "description": "Run the unit tests",
                                                                                          "permission_suggestions": [["type": "addRules", "rules": [["toolName": "Bash", "ruleContent": "npm test"]], "behavior": "allow", "destination": "localSettings"]]] as [String: Any]]))
        var after = [result("t5", "Tests  12 passed (12)")] + say("msg_d", "All 12 tests pass. A free item keeps the coupon now, in the cart and at the checkout.")
        after.append(line(["type": "result", "subtype": "success", "is_error": false, "duration_ms": 18400, "num_turns": 6, "result": "Done.", "total_cost_usd": 0.04]))
        return FakeClaude(steps: [.init(output: lines, pause: 0.045), .init(output: after, pause: 0.045)])
    }

    // MARK: GitHub

    private static func comment(_ author: String, _ text: String, _ date: String) -> [String: Any] { ["id": author, "author": ["login": author], "body": text, "createdAt": date] }

    func answer(_ gh: FakeGitHub, commented comment: String? = nil) throws {
        let base = String(repeating: "c", count: 40), head = String(repeating: "a", count: 40), repository = "coffee/shop"
        let pull = FakeGitHub.pull(128, "Keep the coupon when an item is free", repository: repository, author: "mai")
        try gh.answer("--method POST", "{}")
        try gh.answerInbox(waiting: [pull, FakeGitHub.pull(126, "Sizes for cold brew", repository: repository, author: "an", ["statusCheckRollup": ["state": "PENDING"]])],
                           own: [FakeGitHub.pull(124, "Print the receipt twice", repository: repository, author: "linh", ["reviewDecision": "APPROVED"])])
        try gh.answerDetails(FakeGitHub.details(pull, [
            "body": "One free cookie in the cart dropped the whole discount. `total` now takes the coupon off the subtotal, and never falls below zero.\n\n- The receipt shows the coupon\n- A test for a free item",
            "headRefName": "coupon-free-item", "changedFiles": 3, "additions": 18, "deletions": 7,
            "comments": ["nodes": [("an", "Tried it at the counter, the receipt is right now.", "2026-12-20T08:30:00Z")].map(Self.comment) + (comment.map { [Self.comment("linh", $0, Date.now.ISO8601Format())] } ?? [])],
        ]))
        let names = [("src/cart.ts", "modified", 5, 7), ("src/receipt.ts", "modified", 4, 0), ("test/cart.test.ts", "added", 9, 0)]
        try gh.answer("/pulls/128/files", names.map { "{\"filename\":\"\($0.0)\",\"status\":\"\($0.1)\",\"additions\":\($0.2),\"deletions\":\($0.3)}\n" }.joined())
        try gh.answer("/compare/", base)
        for (path, old, new) in [("cart.ts", Self.cart, Self.cartAfter), ("receipt.ts", Self.receipt, Self.receiptAfter)] {
            try gh.answer("src/\(path)?ref=\(base)", old)
            try gh.answer("src/\(path)?ref=\(head)", new)
        }
        try gh.answer("cart.test.ts?ref=\(head)", Self.test)
    }
}
