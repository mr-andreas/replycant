import CryptoKit
import Foundation
import LibGit2
import Testing
@testable import GitDB

// Proves a library member is added or removed as one file change, and
// that the new member can open every key set the library already has.
struct LibraryMembershipTests {
    // A real P-256 line so the key set parser accepts the fixture.
    // The blob is not this test's identity; age keys are.
    private let ssh = "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBHRl+gi7RtSRc6vdZ+Yi9UDbHAjG6AU7bGguZE6PrPipUw+vUZxniQRRaMy/rwuKaIM/KRmDaslS/CpN5+1NvJE= phone"

    // The first commit has to be a library this client will open.
    // A missing or unaccepted gitdb/version would reject the device
    // before it could push.
    @Test func firstMemberFilesProduceALibraryThisClientAccepts() throws {
        let founder = Curve25519.KeyAgreement.PrivateKey()
        let (repo, root) = try makeRepo("membership-first")
        defer { try? FileManager.default.removeItem(atPath: root) }
        let epochs = KEKEpochManager(repository: repo, ageIdentityLoader: { founder })
        let files = try LibraryMembership.firstMemberFiles(
            epochs: epochs,
            member: member(name: "phone-one", age: founder, shownName: "Phone One")
        )
        try repo.createCommit(message: "bootstrap", files: files)

        let head = try #require(repo.headOID())
        try DatabaseVersion.requireSupported(in: repo, commitOid: head)
        let stored = try KeySet.parse(repo.readFile(at: KeySet.path(name: "phone-one")))
        #expect(stored.spec.type == KeySet.typeDevice)
        #expect(stored.spec.agePublicKey == agePublic(founder))
        let kek = try #require(epochs.cachedKEK(epoch: 1))
        #expect(try stored.decryptDisplayName(kek: kek) == "Phone One")
        let recipients = try #require(try RecipientList.read(in: repo, root: EncryptionLayout.globalRoot))
        #expect(recipients.members == ["phone-one"])
        #expect(try epochs.loadKEK(epoch: 1) == kek)
    }

    // Adding a member publishes their key set and lists them, so the
    // server can authorize the device and the next wrap includes them.
    @Test func addMemberWritesTheKeySetAndRecipientList() throws {
        let founder = Curve25519.KeyAgreement.PrivateKey()
        let joiner = Curve25519.KeyAgreement.PrivateKey()
        let (repo, root) = try makeRepo("membership-add")
        defer { try? FileManager.default.removeItem(atPath: root) }
        let epochs = try commitFirstMember(founder, name: "phone-one", in: repo)

        let change = try LibraryMembership.addMemberChange(
            repository: repo,
            epochs: epochs,
            member: member(name: "phone-two", age: joiner, shownName: "Phone Two")
        )
        try repo.createCommit(
            message: "add phone-two",
            files: change.files,
            deletions: change.deletions
        )

        let stored = try KeySet.parse(repo.readFile(at: KeySet.path(name: "phone-two")))
        #expect(stored.spec.agePublicKey == agePublic(joiner))
        let kek = try epochs.loadCurrentKEK().kek
        #expect(try stored.decryptDisplayName(kek: kek) == "Phone Two")
        let recipients = try #require(try RecipientList.read(in: repo, root: EncryptionLayout.globalRoot))
        #expect(recipients.members == ["phone-one", "phone-two"])
    }

    // A space with its own key set is re-wrapped too. Otherwise the new
    // device could read the library and still not open that space.
    @Test func addedMemberCanOpenASpaceKeySet() throws {
        let founder = Curve25519.KeyAgreement.PrivateKey()
        let joiner = Curve25519.KeyAgreement.PrivateKey()
        let (repo, root) = try makeRepo("membership-space")
        defer { try? FileManager.default.removeItem(atPath: root) }
        let epochs = try commitFirstMember(founder, name: "phone-one", in: repo)

        let spaceKEK = Data(repeating: 0x22, count: 32)
        let spaceRoot = EncryptionLayout.spaceKeySetRoot("album")
        let spaceEpoch = try AgeCrypto.encrypt(
            plaintext: spaceKEK,
            recipients: [founder.publicKey]
        )
        let spaceEpochText = try #require(String(data: spaceEpoch, encoding: .utf8))
        try repo.createCommit(
            message: "space key set",
            files: [
                ("\(spaceRoot)/current", "1\n"),
                ("\(spaceRoot)/epochs/1.age", spaceEpochText),
            ]
        )

        let change = try LibraryMembership.addMemberChange(
            repository: repo,
            epochs: epochs,
            member: member(name: "phone-two", age: joiner, shownName: "Phone Two")
        )
        try repo.createCommit(
            message: "add phone-two",
            files: change.files,
            deletions: change.deletions
        )

        let joinerEpochs = KEKEpochManager(repository: repo, ageIdentityLoader: { joiner })
        #expect(try joinerEpochs.loadKEK(epoch: 1) == epochs.cachedKEK(epoch: 1))
        #expect(try joinerEpochs.loadKEK(epoch: 1, root: spaceRoot) == spaceKEK)
        #expect(try epochs.loadKEK(epoch: 1, root: spaceRoot) == spaceKEK)
    }

    // Removal takes the key set off the branch, drops the member from
    // the list, and starts an epoch that identity can no longer open.
    @Test func removeMemberDropsTheKeyAndLocksTheNextEpoch() throws {
        let founder = Curve25519.KeyAgreement.PrivateKey()
        let removed = Curve25519.KeyAgreement.PrivateKey()
        let (repo, root) = try makeRepo("membership-remove")
        defer { try? FileManager.default.removeItem(atPath: root) }
        let epochs = try commitFirstMember(founder, name: "phone-one", in: repo)
        let joining = try LibraryMembership.addMemberChange(
            repository: repo,
            epochs: epochs,
            member: member(name: "phone-two", age: removed, shownName: "Phone Two")
        )
        try repo.createCommit(
            message: "add phone-two",
            files: joining.files,
            deletions: joining.deletions
        )

        let path = KeySet.path(name: "phone-two")
        let change = try LibraryMembership.removeMemberChange(repository: repo, path: path)
        #expect(change.deletions == [path])
        let recipientsFile = try #require(
            change.files.first { $0.path == "\(EncryptionLayout.globalRoot)/recipients.yaml" }
        )
        #expect(try RecipientList.parse(recipientsFile.content).members == ["phone-one"])
        let nextEpoch = try #require(
            change.files.first { $0.path == "\(EncryptionLayout.globalRoot)/epochs/2.age" }
        )
        let nextEpochData = Data(nextEpoch.content.utf8)
        let opened = try AgeCrypto.decrypt(ciphertext: nextEpochData, identity: founder)
        #expect(opened.count == 32)
        #expect(throws: (any Error).self) {
            _ = try AgeCrypto.decrypt(ciphertext: nextEpochData, identity: removed)
        }

        try repo.createCommit(
            message: "remove phone-two",
            files: change.files,
            deletions: change.deletions
        )
        #expect(!repo.fileExists(at: path))
    }

    private func commitFirstMember(
        _ identity: Curve25519.KeyAgreement.PrivateKey,
        name: String,
        in repo: Repository
    ) throws -> KEKEpochManager {
        let epochs = KEKEpochManager(repository: repo, ageIdentityLoader: { identity })
        let files = try LibraryMembership.firstMemberFiles(
            epochs: epochs,
            member: member(name: name, age: identity, shownName: name)
        )
        try repo.createCommit(message: "bootstrap", files: files)
        return epochs
    }

    private func member(
        name: String,
        age: Curve25519.KeyAgreement.PrivateKey,
        shownName: String
    ) -> LibraryMembership.NewMember {
        LibraryMembership.NewMember(
            name: name,
            type: KeySet.typeDevice,
            mtlsPublicKey: ssh,
            agePublicKey: agePublic(age),
            shownName: shownName
        )
    }

    private func agePublic(_ key: Curve25519.KeyAgreement.PrivateKey) -> String {
        (try? Bech32.encode(hrp: "age", data: key.publicKey.rawRepresentation)) ?? ""
    }

    private func makeRepo(_ name: String) throws -> (Repository, String) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(name)-\(UUID().uuidString)")
            .path
        try Git.initialize()
        let repo = try Repository.create(at: root, bare: false)
        return (repo, root)
    }
}
