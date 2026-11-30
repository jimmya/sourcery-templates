import XCTest

final class DefaultMockProtocolWithDeferredAsyncClosureMockTests: XCTestCase {

    @MainActor
    func test_schedule_whenCalled_shouldCaptureTheAsyncClosure() async throws {
        let sut = DefaultMockProtocolWithDeferredAsyncClosureMock()
        sut.schedule { 42 }

        let operation: @MainActor @Sendable () async -> Int = try XCTUnwrap(sut.invokedScheduleParameters?.operation)
        let result = await operation()

        XCTAssertEqual(result, 42)
    }
}
