import XCTest
@testable import MacGlassCore

final class SessionTests: XCTestCase {
    func testIPadGetsOneToOnePixels() {
        let g = DisplayGeometry(viewportWidth: 1180, viewportHeight: 788, scale: 2, density: 1)
        XCTAssertTrue(g.points == (1180, 788) && g.pixels == (2360, 1576))
        let more = DisplayGeometry(viewportWidth: 1180, viewportHeight: 788, scale: 2, density: 1.25)
        XCTAssertTrue(more.points == (1476, 986) && more.pixels == (2952, 1972), "nothing the Mac draws is thrown away before sending")
    }

    func testGeometrySurvivesNonsense() {
        let g = DisplayGeometry(viewportWidth: 0, viewportHeight: 99999, scale: 50, density: 0)
        XCTAssertLessThanOrEqual(max(g.pixels.w, g.pixels.h), 4096)
        XCTAssertGreaterThan(g.points.w, 0)
        XCTAssertEqual(g.pixels.w % 2, 0)
    }

    func testShortNetworkLossDoesNotTurnTheMacOff() {
        var s = SessionLifecycle()
        XCTAssertEqual(s.clientConnected(), [.activate])
        XCTAssertEqual(s.clientLost(now: 100), [])
        XCTAssertEqual(s.tick(now: 110), [])
        XCTAssertEqual(s.clientConnected(), [])
        XCTAssertEqual(s.tick(now: 500), [])
    }

    func testLongLossRestoresAndSleepsExactlyOnce() {
        var s = SessionLifecycle()
        s.endAction = .systemSleep
        _ = s.clientConnected()
        _ = s.clientLost(now: 100)
        XCTAssertEqual(s.tick(now: 120), [.deactivate(.systemSleep)])
        XCTAssertEqual(s.tick(now: 121), [])
        XCTAssertEqual(s.userEnded(), [])
    }

    func testDisconnectButtonActsImmediately() {
        var s = SessionLifecycle()
        _ = s.clientConnected()
        XCTAssertEqual(s.userEnded(), [.deactivate(.displaySleep)])
        XCTAssertEqual(s.clientLost(now: 1), [])
        XCTAssertEqual(s.clientConnected(), [.activate])
    }

    func testOnlyMyOwnIPadAndIPhoneAreAllowed() throws {
        let json = Data(#"{"Node":{"Name":"my-ipad.x.ts.net.","ComputedName":"my-ipad","Hostinfo":{"OS":"iOS"}},"UserProfile":{"LoginName":"me@x"}}"#.utf8)
        let ipad = try XCTUnwrap(AccessPolicy.peer(fromWhois: json))
        XCTAssertTrue(AccessPolicy.allows(ipad, owner: "me@x"))
        XCTAssertFalse(AccessPolicy.allows(ipad, owner: "other@x"))
        XCTAssertFalse(AccessPolicy.allows(ipad, owner: ""))
        XCTAssertFalse(AccessPolicy.allows(.init(name: "some-pc", login: "me@x", os: "windows", tagged: false), owner: "me@x"))
        XCTAssertFalse(AccessPolicy.allows(.init(name: "some-server", login: "me@x", os: "iOS", tagged: true), owner: "me@x"))
        XCTAssertNil(AccessPolicy.peer(fromWhois: Data("peer not found".utf8)))
    }

    func testTailnetAddresses() {
        XCTAssertTrue(AccessPolicy.isTailnetAddress("100.101.102.103"))
        XCTAssertTrue(AccessPolicy.isTailnetAddress("::ffff:100.101.102.103"))
        XCTAssertTrue(AccessPolicy.isTailnetAddress("fd7a:115c:a1e0::1%utun4"))
        XCTAssertFalse(AccessPolicy.isTailnetAddress("192.168.1.5"))
        XCTAssertFalse(AccessPolicy.isTailnetAddress("100.200.1.1"))
    }
}

final class WindowFitTests: XCTestCase {
    let area = CGRect(x: 0, y: 33, width: 1180, height: 700)

    func testAWindowThatFitsStaysWhereItIs() {
        let w = CGRect(x: 100, y: 100, width: 600, height: 400)
        XCTAssertEqual(WindowFit.fit(w, into: area), w)
    }

    func testALargeWindowIsShrunkAndMovedInside() {
        XCTAssertEqual(WindowFit.fit(CGRect(x: 0, y: 33, width: 1470, height: 923), into: area), area)
        XCTAssertEqual(WindowFit.fit(CGRect(x: 900, y: 500, width: 600, height: 400), into: area), CGRect(x: 580, y: 333, width: 600, height: 400))
    }
}
