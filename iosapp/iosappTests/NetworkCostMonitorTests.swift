import Network
import Testing
@testable import iosapp

// Locks the metered-network rule so cellular, hotspot, and Low Data Mode
// all warn before a full-size transfer, while ordinary Wi-Fi does not.
@Suite("Network Cost Monitor Tests")
struct NetworkCostMonitorTests {
    @Test func expensivePathIsMetered() {
        #expect(NetworkCostMonitor.isMetered(isExpensive: true, isConstrained: false))
    }

    @Test func constrainedPathIsMetered() {
        #expect(NetworkCostMonitor.isMetered(isExpensive: false, isConstrained: true))
    }

    @Test func unconstrainedWifiIsNotMetered() {
        #expect(!NetworkCostMonitor.isMetered(isExpensive: false, isConstrained: false))
    }

    // A charging wake's first sample is often still unsatisfied. That is
    // not a decision yet. Cellular and Low Data Mode are, and Low Data
    // is the phrase even when the path is also expensive. The grace
    // ending on a path that never comes up is Wi-Fi not being connected.
    @Test func unsatisfiedPathWaitsAndMeteredPathRefuses() {
        #expect(NetworkCostMonitor.automaticUploadDecision(
            status: .unsatisfied,
            isExpensive: false,
            isConstrained: false
        ) == .waitForSatisfiedPath)
        #expect(NetworkCostMonitor.automaticUploadDecision(
            status: .satisfied,
            isExpensive: true,
            isConstrained: false
        ) == .notOnWiFi)
        #expect(NetworkCostMonitor.automaticUploadDecision(
            status: .satisfied,
            isExpensive: false,
            isConstrained: true
        ) == .lowData)
        #expect(NetworkCostMonitor.automaticUploadDecision(
            status: .unsatisfied,
            isExpensive: true,
            isConstrained: false
        ) == .notOnWiFi)
        #expect(NetworkCostMonitor.automaticUploadDecision(
            status: .unsatisfied,
            isExpensive: true,
            isConstrained: true
        ) == .lowData)
        #expect(NetworkCostMonitor.automaticUploadDecision(
            status: .satisfied,
            isExpensive: true,
            isConstrained: true
        ) == .lowData)
        #expect(NetworkCostMonitor.automaticUploadDecision(
            status: .satisfied,
            isExpensive: false,
            isConstrained: false
        ) == .allow)
        #expect(NetworkCostMonitor.outcomeAfterGrace(.waitForSatisfiedPath) ==
            .wiFiNotConnected)
    }

    // Averages group by radio. A path that lists both is the cell radio's
    // transfer, and a path that is not up yet is not wifi just because an
    // interface flag is still set.
    @Test func connectionKindPrefersCellularAndIgnoresAnUnsatisfiedPath() {
        #expect(NetworkCostMonitor.connectionKind(for: NetworkPathSnapshot(
            isSatisfied: true,
            usesCellular: true,
            usesWifi: true,
            usesWired: false,
            isExpensive: true,
            isConstrained: false
        )) == "cellular")
        #expect(NetworkCostMonitor.connectionKind(for: NetworkPathSnapshot(
            isSatisfied: true,
            usesCellular: false,
            usesWifi: true,
            usesWired: false,
            isExpensive: false,
            isConstrained: false
        )) == "wifi")
        #expect(NetworkCostMonitor.connectionKind(for: NetworkPathSnapshot(
            isSatisfied: false,
            usesCellular: false,
            usesWifi: true,
            usesWired: false,
            isExpensive: false,
            isConstrained: false
        )) == "unknown")
    }

    // Hotspot and Low Data Mode are often still wifi. The kind stays wifi
    // so those flags can be filtered on their own.
    @Test func connectionKindIgnoresExpensiveAndConstrained() {
        let snapshot = NetworkPathSnapshot(
            isSatisfied: true,
            usesCellular: false,
            usesWifi: true,
            usesWired: false,
            isExpensive: true,
            isConstrained: true
        )
        #expect(NetworkCostMonitor.connectionKind(for: snapshot) == "wifi")
    }

    @Test func connectionKindNamesWiredAndAnythingElse() {
        #expect(NetworkCostMonitor.connectionKind(for: NetworkPathSnapshot(
            isSatisfied: true,
            usesCellular: false,
            usesWifi: false,
            usesWired: true,
            isExpensive: false,
            isConstrained: false
        )) == "wired")
        #expect(NetworkCostMonitor.connectionKind(for: NetworkPathSnapshot(
            isSatisfied: true,
            usesCellular: false,
            usesWifi: false,
            usesWired: false,
            isExpensive: false,
            isConstrained: false
        )) == "other")
    }
}
