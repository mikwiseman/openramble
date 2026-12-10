import Darwin
import XCTest

/// A take tells the kernel the app is in front, and gives the role back.
final class TakeTaskRoleTests: XCTestCase {
    private var original: task_role_t?

    override func setUp() {
        super.setUp()
        original = TakeTaskRole.current
    }

    override func tearDown() {
        if let original { TakeTaskRole.set(original) }
        super.tearDown()
    }

    /// The reason it exists: during a take the engine's threads belong to a
    /// foreground application, which keeps them on performance cores.
    func testATakeRunsAsTheForegroundApplication() {
        var role = TakeTaskRole()
        role.begin()
        XCTAssertEqual(TakeTaskRole.current, TASK_FOREGROUND_APPLICATION)
        role.end(appIsActive: false)
    }

    /// A menu bar app is not in front, so after the take it must not go on
    /// claiming to be.
    func testTheRoleGoesBackWhenTheTakeEnds() {
        TakeTaskRole.set(TASK_DEFAULT_APPLICATION)
        var role = TakeTaskRole()
        role.begin()
        role.end(appIsActive: false)
        XCTAssertEqual(TakeTaskRole.current, TASK_DEFAULT_APPLICATION)
    }

    /// If the person brought the app to the front during the take, the
    /// foreground role is the true one, so it stays.
    func testAnAppThatCameToTheFrontKeepsTheForegroundRole() {
        TakeTaskRole.set(TASK_BACKGROUND_APPLICATION)
        var role = TakeTaskRole()
        role.begin()
        role.end(appIsActive: true)
        XCTAssertEqual(TakeTaskRole.current, TASK_FOREGROUND_APPLICATION)
    }

    /// An app already in front is left to LaunchServices: the take changes
    /// nothing, at its start or its end.
    func testAnAppAlreadyInFrontIsLeftAlone() {
        TakeTaskRole.set(TASK_FOREGROUND_APPLICATION)
        var role = TakeTaskRole()
        role.begin()
        TakeTaskRole.set(TASK_BACKGROUND_APPLICATION)  // LaunchServices, when the app loses the front mid-take
        role.end(appIsActive: false)
        XCTAssertEqual(TakeTaskRole.current, TASK_BACKGROUND_APPLICATION)
    }

    /// Ending twice, or ending a take that never began, does nothing.
    func testEndWithoutBeginChangesNothing() {
        TakeTaskRole.set(TASK_DEFAULT_APPLICATION)
        var role = TakeTaskRole()
        role.end(appIsActive: false)
        role.begin()
        role.end(appIsActive: false)
        TakeTaskRole.set(TASK_BACKGROUND_APPLICATION)
        role.end(appIsActive: false)
        XCTAssertEqual(TakeTaskRole.current, TASK_BACKGROUND_APPLICATION)
    }
}
