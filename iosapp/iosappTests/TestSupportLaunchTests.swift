import Foundation
import LibGit2
import Synchronization
import Testing
@testable import iosapp

// Locks the UI-test launch contract: fixture setup must not finish before
// the caller returns. XCTest drops the launch when that work stays on the
// main thread long enough to miss the background assertion.
struct TestSupportLaunchTests {

    @Test func scheduleRepositoryPreparationReturnsBeforeTheWorkFinishes() async {
        let finished = Mutex(false)

        TestSupport.scheduleRepositoryPreparation {
            try? await Task.sleep(for: .milliseconds(400))
            finished.withLock { $0 = true }
        }

        #expect(finished.withLock { $0 } == false)

        await TestSupport.waitUntilRepositoryPrepared()
        #expect(finished.withLock { $0 })
    }

    // A simulator used for a real library keeps its tailnet config. The
    // launch join would drop the fixture LFS route, so UI-test setup has
    // to forget that config before any join starts.
    @Test func isolateUITestNetworkDropsAStoredTailnetBeforeTheJoin() async throws {
        let name = "replycant.tests.uitest-tailnet.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let configurations = TailnetConfigurationManager(defaults: defaults)
        configurations.save(
            try TailnetConfigurationManager.from(headscaleURL: "https://hs.example.com")
        )
        let router = TailnetSessionRouter()

        try TestSupport.isolateUITestNetwork(
            configurations: configurations,
            router: router
        )

        let bootstrap = TailnetBootstrap(configurations: configurations, router: router)
        try await bootstrap.ensureJoinedIfConfigured()

        #expect(configurations.load() == nil)
        let session = URLSessionConfiguration.ephemeral
        #expect(router.applySynchronously(to: session))
    }

    // Preferences written outside the app container, for example with
    // simctl, sit below the container domain. clear() only removes the
    // container copy, so the leftover would still start a join and the
    // later failures would not say why.
    //
    // register(defaults:) would reproduce that, but it is process-wide
    // and every other suite would then keep the value too. This defaults
    // object keeps it for this test alone.
    @Test func isolateUITestNetworkRefusesAConfigurationTheClearCannotRemove() throws {
        let encoded = try JSONEncoder().encode(
            TailnetConfigurationManager.from(headscaleURL: "https://hs.example.com")
        )
        let configurations = TailnetConfigurationManager(
            defaults: UnclearedTailnetDefaults(retained: encoded)
        )

        let error = #expect(throws: StaleTailnetPreferenceError.self) {
            try TestSupport.isolateUITestNetwork(
                configurations: configurations,
                router: TailnetSessionRouter()
            )
        }
        #expect(error?.localizedDescription.contains("simctl spawn defaults write") == true)
    }
}

// Returns the tailnet configuration even after removeObject. That is what
// a value in a lower preferences domain does: clear() succeeds and the
// next read still finds it.
private final class UnclearedTailnetDefaults: UserDefaults {
    private let retained: Data

    init(retained: Data) {
        self.retained = retained
        super.init(suiteName: "replycant.tests.uitest-tailnet.\(UUID().uuidString)")!
    }

    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    override func data(forKey defaultName: String) -> Data? {
        if defaultName == "replycant.tailnet.config" {
            return retained
        }
        return super.data(forKey: defaultName)
    }
}
