import ActionCable
import ActionCableTesting
import Foundation
import XCTest

/// A wait whose task is cancelled before the wait begins. The client races its
/// waits and cancels the loser, which on a busy machine may not have started.
final class CancellationTests: CableTestCase {
    func testWaitingUntilDoneReturnsWhenAlreadyCancelled() async throws {
        let client = newClient(FakeTransport())

        let outcome = await outcomeWhenCancelledFirst { await client.waitUntilDone() }

        XCTAssertNotNil(outcome, "waitUntilDone never returned")
    }

    func testConnectThrowsWhenAlreadyCancelled() async throws {
        let client = newClient(FakeTransport())

        let outcome = await outcomeWhenCancelledFirst { try await client.connect() }

        guard case .failure(let error) = outcome else {
            return XCTFail("expected connect to throw, got \(outcome as Any)")
        }
        assertCable(error, .connectCancelled)
    }

    func testFakeConnectionReadThrowsWhenAlreadyCancelled() async throws {
        let (_, connection) = try await dialed()

        let outcome = await outcomeWhenCancelledFirst { try await connection.read() }

        guard case .failure(let error) = outcome else {
            return XCTFail("expected read to throw, got \(outcome as Any)")
        }
        XCTAssertTrue(error is CancellationError, "\(error)")
    }

    func testFakeConnectionPushThrowsWhenAlreadyCancelled() async throws {
        let (_, connection) = try await dialed()

        let outcome = await outcomeWhenCancelledFirst { try await connection.push("{}") }

        guard case .failure = outcome else {
            return XCTFail("expected push to throw, got \(outcome as Any)")
        }
    }

    private func dialed() async throws -> (FakeTransport, FakeConnection) {
        let transport = FakeTransport()
        _ = try await transport.dial(url: "wss://cable.example.com/cable", options: DialOptions())

        return (transport, try await transport.accept())
    }
}
