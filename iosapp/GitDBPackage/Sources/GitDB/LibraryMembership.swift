import Foundation
import LibGit2

// Builds the file changes that add or remove a library member.
// Callers commit the result. Building it earlier would publish a key
// wrap read from a commit the push can no longer extend.
public enum LibraryMembership {
    // One new holder. `name` is the key-set filename. `shownName` is
    // the label people see, sealed so the server cannot read it.
    public struct NewMember: Sendable {
        public var name: String
        public var type: String
        public var mtlsPublicKey: String
        public var agePublicKey: String
        public var shownName: String

        public init(
            name: String,
            type: String,
            mtlsPublicKey: String,
            agePublicKey: String,
            shownName: String
        ) {
            self.name = name
            self.type = type
            self.mtlsPublicKey = mtlsPublicKey
            self.agePublicKey = agePublicKey
            self.shownName = shownName
        }
    }

    // The first commit of a library: the version marker, epoch 1, the
    // recipient list, and this device's key set. The epoch key lives
    // only in `epochs` until that commit is written.
    public static func firstMemberFiles(
        epochs: KEKEpochManager,
        member: NewMember
    ) throws -> [(path: String, content: String)] {
        let bootstrap = try epochs.bootstrapFilesForFirstEpoch(
            recipientAgePubkeys: [member.agePublicKey],
            memberName: member.name
        )
        guard let kek = epochs.cachedKEK(epoch: 1) else {
            throw IdentityError.noAgeIdentity
        }
        let keyFile = try keySetFile(member: member, kek: kek, epoch: 1)
        return [keyFile] + bootstrap
    }

    // Seals the display name, writes the key set, lists the member, and
    // re-wraps every epoch so the new age key can open history. A space
    // that keeps its own key set is re-wrapped too.
    public static func addMemberChange(
        repository: Repository,
        epochs: KEKEpochManager,
        member: NewMember
    ) throws -> GitFileChange {
        let current = try epochs.loadCurrentKEK()
        let keyFile = try keySetFile(
            member: member,
            kek: current.kek,
            epoch: current.epoch
        )
        var recipients = try agePublicKeys(in: repository)
        let age = member.agePublicKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !recipients.contains(age) {
            recipients.append(age)
        }
        let epochFiles = try epochs.rewrappedEpochFilesIncludingRecipients(recipients)
        let recipientsFile = try epochs.globalRecipientsFile(adding: member.name)
        return GitFileChange(files: [keyFile, recipientsFile] + epochFiles)
    }

    // Deletes the key set, drops the member, and starts the next epoch
    // for everyone who remains. Older epochs stay, because the removed
    // device already holds those keys.
    public static func removeMemberChange(
        repository: Repository,
        path: String
    ) throws -> GitFileChange {
        let epochs = KEKEpochManager(repository: repository)
        let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        let remaining = try KeySet.readAll(in: repository)
            .filter { $0.path != path }
            .map { $0.keySet.spec.agePublicKey.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let epochFiles = try epochs.nextEpochFiles(recipientAgePubkeys: remaining)
        let recipientsFile = try epochs.globalRecipientsFile(removing: name)
        return GitFileChange(files: [recipientsFile] + epochFiles, deletions: [path])
    }

    // One key-set body, so bootstrap and a later join cannot drift
    // about how a display name is sealed.
    private static func keySetFile(
        member: NewMember,
        kek: Data,
        epoch: Int
    ) throws -> (path: String, content: String) {
        let trimmed = member.shownName.trimmingCharacters(in: .whitespacesAndNewlines)
        let plaintext = trimmed.isEmpty ? member.name : trimmed
        let sealed = try KeySet.encryptDisplayName(
            kek: kek,
            epoch: epoch,
            name: member.name,
            plaintext: plaintext
        )
        let keySet = KeySet(
            apiVersion: KeySet.apiVersionValue,
            kind: KeySet.kindValue,
            metadata: .init(name: member.name),
            spec: .init(
                type: member.type,
                mtlsPublicKey: member.mtlsPublicKey,
                agePublicKey: member.agePublicKey,
                displayName: sealed
            )
        )
        return (KeySet.path(name: member.name), try keySet.yaml())
    }

    // Every age key already published. The new member is added by the
    // caller, so a wrap cannot forget a device that joined earlier.
    private static func agePublicKeys(in repository: Repository) throws -> [String] {
        try KeySet.readAll(in: repository)
            .map { $0.keySet.spec.agePublicKey.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}
