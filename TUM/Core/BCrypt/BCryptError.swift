import Foundation

public enum BCryptError: String, Error {
    case invalidHash
    case invalidSaltByteCount
    case invalidSaltVersion
    case invalidSaltCost
    case unsupportedSaltVersion
}
