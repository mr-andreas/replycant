import CryptoKit
import Foundation
import Testing
import LibGit2
@testable import GitDB

// Guards the LibGit2/GitDB LFS boundary so vanilla pointers never
// grow replycant fields and encrypted pointers stay parseable.
struct EncryptedLFSPointerTests {
    private static let oid = String(repeating: "a", count: 64)
    private static let encryptedOID = String(repeating: "b", count: 64)

    // Pins LibGit2's pointer renderer to the three git-lfs spec lines
    // so x-replycant metadata cannot leak back into the vanilla type.
    @Test func libgit2PointerRendersOnlySpecLines() {
        let pointer = LFSPointer(oid: Self.oid, size: 10)
        #expect(pointer.content == """
        version https://git-lfs.github.com/spec/v1
        oid sha256:\(Self.oid)
        size 10
        """)
        #expect(!pointer.content.contains("x-replycant-"))
    }

    // Ensures GitDB's encrypted pointer is the single render/parse
    // path for kek-epoch and wrapped-dek metadata.
    @Test func encryptedPointerRoundTripsRenderThenParse() throws {
        let original = EncryptedLFSPointer(
            oid: Self.encryptedOID,
            size: 42,
            kekEpoch: 2,
            wrappedDEK: "d3JhcHBlZA=="
        )
        let parsed = try EncryptedLFSPointer.parse(original.content)
        #expect(parsed.oid == original.oid)
        #expect(parsed.size == original.size)
        #expect(parsed.kekEpoch == original.kekEpoch)
        #expect(parsed.wrappedDEK == original.wrappedDEK)
        #expect(original.content.contains("x-replycant-kek-epoch 2"))
        #expect(original.content.contains("x-replycant-wrapped-dek d3JhcHBlZA=="))
        #expect(!original.content.contains("x-replycant-chunk-size"))
    }

    // A space that published its own key set must unwrap with that
    // key. Using the library key would reject the video, or worse,
    // accept a pointer that was moved across key sets.
    @Test func unwrapPointerUsesTheSpaceKeySet() throws {
        let identity = Curve25519.KeyAgreement.PrivateKey()
        let libraryKEK = Data(repeating: 0x11, count: 32)
        let spaceKEK = Data(repeating: 0x22, count: 32)
        let dek = Data(repeating: 0x33, count: 32)
        let repoPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("gitdb-unwrap-\(UUID().uuidString)")
            .path
        defer { try? FileManager.default.removeItem(atPath: repoPath) }
        try Git.initialize()
        let repo = try Repository.create(at: repoPath, bare: false)

        let libraryEpoch = try AgeCrypto.encrypt(
            plaintext: libraryKEK,
            recipients: [identity.publicKey]
        )
        let spaceEpoch = try AgeCrypto.encrypt(
            plaintext: spaceKEK,
            recipients: [identity.publicKey]
        )
        let wrapped = try EncryptionUtils.wrapDEK(dek, withKEK: spaceKEK, kekEpoch: 1)
        let pointer = EncryptedLFSPointer(
            oid: Self.encryptedOID,
            size: 32,
            kekEpoch: 1,
            wrappedDEK: wrapped.base64EncodedString()
        )
        let path = EncryptionLayout.binaryPath(
            space: "album",
            apiVersion: "media.replycant.com/v1alpha1",
            kind: "Original",
            name: "clip"
        )
        let spaceRoot = EncryptionLayout.spaceKeySetRoot("album")
        try repo.createCommit(
            message: "pointer",
            files: [
                ("encryption/current", "1\n"),
                ("encryption/epochs/1.age", try #require(String(data: libraryEpoch, encoding: .utf8))),
                ("\(spaceRoot)/current", "1\n"),
                ("\(spaceRoot)/epochs/1.age", try #require(String(data: spaceEpoch, encoding: .utf8))),
                (path, pointer.content),
            ]
        )

        let opened = try EncryptedLFS.unwrapPointer(
            at: path,
            repository: repo,
            ageIdentityLoader: { identity }
        )
        #expect(opened.pointer.oid == Self.encryptedOID)
        #expect(opened.dek == dek)
    }
}
