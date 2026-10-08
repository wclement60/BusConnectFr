// Standalone regression checks (no account credentials or real Keychain access):
// swiftc Core/KeychainHelper.swift Tests/DeviceIdentityRegressionTests.swift \
//   -o /tmp/tum-device-identity-tests && /tmp/tum-device-identity-tests
import Foundation
import Security

private func require(_ condition: @autoclosure () -> Bool, _ message: String) {
    precondition(condition(), message)
}

private final class FakeKeychain {
    struct Item {
        let data: Data
        let deviceOnly: Bool
        let synchronizable: Bool
    }

    var items: [String: Item] = [:]
    var readStatus: OSStatus?
    var addStatus: OSStatus?
    var competingId: String?
    var addCount = 0

    func copyMatching(_ query: CFDictionary) -> (OSStatus, AnyObject?) {
        if let readStatus { return (readStatus, nil) }
        let attributes = query as NSDictionary
        let account = attributes[kSecAttrAccount] as! String
        guard let item = items[account] else { return (errSecItemNotFound, nil) }
        return (errSecSuccess, item.data as NSData)
    }

    func add(_ query: CFDictionary) -> OSStatus {
        addCount += 1
        if let addStatus { return addStatus }
        let attributes = query as NSDictionary
        let account = attributes[kSecAttrAccount] as! String
        let deviceOnly = (attributes[kSecAttrAccessible] as? String)
            == (kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        let synchronizable = attributes[kSecAttrSynchronizable] as? Bool ?? true
        if let competingId {
            items[account] = Item(data: Data(competingId.utf8),
                                  deviceOnly: deviceOnly, synchronizable: synchronizable)
            self.competingId = nil
            return errSecDuplicateItem
        }
        guard items[account] == nil else { return errSecDuplicateItem }
        items[account] = Item(data: attributes[kSecValueData] as! Data,
                              deviceOnly: deviceOnly, synchronizable: synchronizable)
        return errSecSuccess
    }

    func identity() throws -> String {
        try KeychainHelper.getPersistentDeviceId(copyMatching: copyMatching, add: add)
    }

    /// Models the documented restore rule; actual iOS restore requires devices.
    func restoredOnAnotherDevice() -> FakeKeychain {
        let restored = FakeKeychain()
        restored.items = items.filter { !$0.value.deviceOnly }
        return restored
    }
}

@main
struct DeviceIdentityRegressionTests {
    private static let legacyKey = "com.busconnect.persistent_device_id"
    private static let deviceKey = "com.busconnect.persistent_device_id.v2"

    static func main() throws {
        let legacyId = UUID().uuidString
        let original = FakeKeychain()
        original.items[legacyKey] = .init(data: Data(legacyId.utf8),
                                          deviceOnly: false, synchronizable: false)
        let previouslyRestored = original.restoredOnAnotherDevice()
        let originalId = try original.identity()
        let restoredId = try previouslyRestored.identity()
        require(originalId != legacyId && restoredId != legacyId,
                "Legacy IDs cloned by an earlier backup must be rotated")
        require(originalId != restoredId, "Restored devices must register independent IDs")
        let repeatedId = try original.identity()
        require(repeatedId == originalId && original.addCount == 1,
                "Repeated registration must keep the same stored identity")

        let deviceItem = original.items[deviceKey]!
        require(deviceItem.deviceOnly && !deviceItem.synchronizable,
                "The identity must be tied to the hardware and excluded from keychain sync")
        let newlyRestored = original.restoredOnAnotherDevice()
        let newlyRestoredId = try newlyRestored.identity()
        require(newlyRestoredId != originalId,
                "Future backup restores must create another identity")

        original.readStatus = errSecInteractionNotAllowed
        do {
            _ = try original.identity()
            preconditionFailure("Locked Keychain must fail instead of returning a temporary ID")
        } catch KeychainHelper.DeviceIdentityError.keychain(let status) {
            require(status == errSecInteractionNotAllowed, "Preserve the retryable read failure")
            require(original.addCount == 1, "A read failure must not overwrite the saved identity")
        }
        original.readStatus = nil
        let afterUnlockId = try original.identity()
        require(afterUnlockId == originalId, "Retry after unlock must reuse the saved identity")

        let writeFailure = FakeKeychain()
        writeFailure.addStatus = errSecNotAvailable
        do {
            _ = try writeFailure.identity()
            preconditionFailure("Failed persistence must not return an unstored UUID")
        } catch KeychainHelper.DeviceIdentityError.keychain(let status) {
            require(status == errSecNotAvailable, "Preserve the retryable write failure")
        }
        writeFailure.addStatus = nil
        let persistedId = try writeFailure.identity()
        let persistedAgain = try writeFailure.identity()
        require(persistedId == persistedAgain, "Retry after write failure must persist one identity")

        let competingProcess = FakeKeychain()
        let winnerId = UUID().uuidString
        competingProcess.competingId = winnerId
        let raceId = try competingProcess.identity()
        require(raceId == winnerId, "Concurrent creation must reuse the stored winner")

        let corrupt = FakeKeychain()
        corrupt.items[deviceKey] = .init(data: Data("invalid".utf8),
                                        deviceOnly: true, synchronizable: false)
        do {
            _ = try corrupt.identity()
            preconditionFailure("Invalid stored identity must not be sent to the server")
        } catch KeychainHelper.DeviceIdentityError.invalidData {
            require(corrupt.addCount == 0, "Corrupt data must not trigger an untracked identity change")
        }
        print("Device identity regression checks passed (restore, stability, failures, creation race).")
    }
}
