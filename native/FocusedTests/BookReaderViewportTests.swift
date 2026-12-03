import WebKit
import XCTest
@testable import Still

@MainActor
final class BookReaderViewportTests: XCTestCase {
    func testNightEPUBInDuoSizedViewports() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let shelf = Bookshelf(root: directory)
        let resource = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Landscape", withExtension: "epub"))
        let book = try await shelf.importBook(resource)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }

        let portrait = CGSize(width: 669, height: 951)
        let landscape = CGSize(width: 951, height: 669)
        for fit in [ReadingPageFit.whole, .fill] {
            var ready: XCTestExpectation?
            var position = ReadingPosition()
            let options = ReadingOptions(theme: .night, font: .serif, fontSize: 21, lineHeight: 1.5,
                                         margin: 26, tool: .off, pageFit: fit)
            let syncRefresh = UUID()
            func input(_ command: ReadingCommand? = nil) -> FlowBookPages {
                FlowBookPages(shelf: shelf, book: book, options: options, command: command,
                              syncRefresh: syncRefresh,
                              positionChanged: { result, _ in
                                  position = result
                                  ready?.fulfill()
                                  ready = nil
                              }, toggleControls: {}, outlineChanged: { _ in }, searchAvailable: { _ in },
                              onError: { error in
                                  XCTFail(error)
                                  ready?.fulfill()
                                  ready = nil
                              })
            }
            let reader = FlowBookController(input())
            host.addChild(reader)
            reader.view.frame = CGRect(origin: .zero, size: portrait)
            host.view.addSubview(reader.view)
            reader.didMove(toParent: host)
            defer {
                reader.stop()
                reader.willMove(toParent: nil)
                reader.view.removeFromSuperview()
                reader.removeFromParent()
            }
            let web = try XCTUnwrap(reader.view.subviews.compactMap { $0 as? WKWebView }.first)
            func published(_ name: String, _ change: () -> Void) async {
                let event = expectation(description: "\(fit.rawValue): \(name)")
                ready = event
                change()
                await fulfillment(of: [event], timeout: 25)
                ready = nil
            }
            func resize(to size: CGSize) {
                reader.view.frame = CGRect(origin: .zero, size: size)
                reader.view.setNeedsLayout()
                reader.view.layoutIfNeeded()
            }
            await published("open") { resize(to: portrait) }
            let first = try await checkSurface(web, size: portrait)
            XCTAssertTrue(first.words.hasPrefix("Harbor"))
            await published("resize to landscape") { resize(to: landscape) }
            let wide = try await checkSurface(web, size: landscape)
            XCTAssertTrue(wide.words.hasPrefix("Harbor"))
            await published("turn page") { reader.update(input(ReadingCommand(action: .turn(1)))) }
            let next = try await checkSurface(web, size: landscape)
            XCTAssertEqual(next.scrollX, Double(landscape.width), accuracy: 1)
            XCTAssertGreaterThan(position.offset, 0)
            let anchor = position
            await published("rotate back in chapter") { resize(to: portrait) }
            _ = try await checkSurface(web, size: portrait)
            XCTAssertEqual(position, anchor)
            await published("last column") {
                reader.update(input(ReadingCommand(action: .jump(ReadingPosition(section: 0, offset: -1)))))
            }
            let last = try await checkSurface(web, size: portrait)
            XCTAssertGreaterThan(last.scrollX, Double(portrait.width))
            XCTAssertEqual(last.scrollX.truncatingRemainder(dividingBy: Double(portrait.width)), 0, accuracy: 1)
            XCTAssertTrue(last.words.hasSuffix("stars came into view."), last.words)
        }
    }

    private struct Surface: Decodable {
        let bodyWidth, bodyHeight, frameWidth, frameHeight, scrollX, left, right: Double
        let rootColor, bodyColor, pageColor, textColor, words: String
    }

    private func checkSurface(_ web: WKWebView, size: CGSize) async throws -> Surface {
        // Text ranges report the layout that WebKit actually drew, including the
        // horizontal scroll used to present a column. Ignore words on other pages.
        let script = #"""
        const frame = document.querySelector('iframe');
        const doc = frame.contentDocument, view = doc.defaultView;
        const flow = doc.getElementById('still-flow');
        const bounds = frame.getBoundingClientRect(), body = document.body.getBoundingClientRect();
        const walker = doc.createTreeWalker(flow, NodeFilter.SHOW_TEXT);
        const range = doc.createRange(), words = [];
        let left = bounds.width, right = 0;
        while (walker.nextNode()) {
            const node = walker.currentNode;
            for (const match of node.data.matchAll(/\S+/gu)) {
                range.setStart(node, match.index);
                range.setEnd(node, match.index + match[0].length);
                const r = range.getBoundingClientRect();
                if (r.width <= 0 || r.right <= 0 || r.left >= bounds.width ||
                    r.bottom <= 0 || r.top >= bounds.height) continue;
                left = Math.min(left, r.left);
                right = Math.max(right, r.right);
                words.push(match[0]);
            }
        }
        return {bodyWidth: body.width, bodyHeight: body.height, frameWidth: bounds.width,
                frameHeight: bounds.height, scrollX: view.scrollX, left, right,
                rootColor: getComputedStyle(document.documentElement).backgroundColor,
                bodyColor: getComputedStyle(document.body).backgroundColor,
                pageColor: view.getComputedStyle(doc.body).backgroundColor,
                textColor: view.getComputedStyle(flow).color, words: words.join(' ')};
        """#
        let raw = try await web.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)
        let data = try JSONSerialization.data(withJSONObject: try XCTUnwrap(raw))
        let page = try JSONDecoder().decode(Surface.self, from: data)
        XCTAssertEqual(web.bounds.size, size)
        XCTAssertEqual(page.frameWidth, Double(size.width), accuracy: 1)
        XCTAssertEqual(page.bodyWidth, Double(size.width), accuracy: 1)
        XCTAssertEqual(page.frameHeight, Double(size.height), accuracy: 1)
        XCTAssertEqual(page.bodyHeight, Double(size.height), accuracy: 1)
        for color in [page.rootColor, page.bodyColor, page.pageColor] {
            XCTAssertEqual(color, "rgb(34, 36, 32)")
        }
        XCTAssertEqual(page.textColor, "rgb(233, 232, 222)")
        XCTAssertFalse(page.words.isEmpty)
        XCTAssertGreaterThanOrEqual(page.left, 24)
        XCTAssertLessThanOrEqual(page.right, Double(size.width) - 24)
        return page
    }
}
