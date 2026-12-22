import Foundation
import Synchronization
import Testing
@testable import Bittern

struct PortfolioCacheWriterTests {
    private nonisolated final class Written: Sendable {
        private let snapshots = Mutex<[PortfolioSnapshot]>([])
        @MainActor var all: [String] { snapshots.withLock { $0 }.flatMap(\.accounts).map(\.name) }
        func append(_ snapshot: PortfolioSnapshot) {
            snapshots.withLock { $0.append(snapshot) }
        }
    }

    private func snapshot(_ name: String) -> PortfolioSnapshot {
        let account = PortfolioAccount(
            id: name,
            name: name,
            institutionName: "Broker",
            providerLogoURL: nil,
            isConnectionDisabled: false,
            currencyCode: "USD"
        )
        return .make(accounts: [account], holdings: [], lastUpdated: Date(timeIntervalSince1970: 1))
    }

    @Test func theFirstSnapshotIsWrittenWithoutWaitingAndTheLatestOfTheRestOnFlush() async throws {
        let written = Written()
        let writer = PortfolioCacheWriter(interval: .seconds(3_600)) { written.append($0) }

        writer.save(snapshot("1"))
        while written.all.isEmpty { try await Task.sleep(for: .milliseconds(5)) }

        writer.save(snapshot("2"))
        writer.save(snapshot("3"))
        #expect(written.all == ["1"])

        writer.flush()
        #expect(written.all == ["1", "3"])
        writer.flush()
        #expect(written.all == ["1", "3"])
    }

    @Test func snapshotsAreWrittenOnceTheIntervalHasPassed() async throws {
        let written = Written()
        let writer = PortfolioCacheWriter(interval: .milliseconds(30)) { written.append($0) }

        writer.save(snapshot("1"))
        writer.flush()
        writer.save(snapshot("2"))
        while written.all.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(written.all == ["1", "2"])
    }

    /// Clearing credentials deletes the holdings kept on disk; one still
    /// waiting to be written mustn't bring them back.
    @Test func nothingSavedBeforeADeletionIsWrittenAfterIt() throws {
        let written = Written()
        let writer = PortfolioCacheWriter(interval: .seconds(3_600)) { written.append($0) }
        writer.save(snapshot("1"))
        writer.flush()

        writer.save(snapshot("2"))
        var isDeleted = false
        writer.discard { isDeleted = true }
        writer.flush()

        #expect(isDeleted)
        #expect(written.all == ["1"])
    }
}
