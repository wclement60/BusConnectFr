import Foundation
import Security

// Stubs pour utiliser vapor-community/BCrypt sans le module Vapor « Core ».
public typealias Bytes = [UInt8]
public typealias Byte = UInt8

public protocol BytesConvertible {
    func makeBytes() -> Bytes
}

extension String: BytesConvertible {
    public func makeBytes() -> Bytes { Array(utf8) }
}

extension UInt: BytesConvertible {
    public func makeBytes() -> Bytes { String(self).utf8.map { $0 } }
}

extension Int: BytesConvertible {
    public func makeBytes() -> Bytes { String(self).utf8.map { $0 } }
}

extension UInt8 {
    public static let dollar: UInt8 = 0x24
    public static let period: UInt8 = 0x2e
    public static let forwardSlash: UInt8 = 0x2f
    public static let zero: UInt8 = 0x30
    public static let one: UInt8 = 0x31
    public static let two: UInt8 = 0x32
    public static let three: UInt8 = 0x33
    public static let four: UInt8 = 0x34
    public static let five: UInt8 = 0x35
    public static let six: UInt8 = 0x36
    public static let seven: UInt8 = 0x37
    public static let eight: UInt8 = 0x38
    public static let nine: UInt8 = 0x39
    public static let A: UInt8 = 0x41
    public static let B: UInt8 = 0x42
    public static let C: UInt8 = 0x43
    public static let D: UInt8 = 0x44
    public static let E: UInt8 = 0x45
    public static let F: UInt8 = 0x46
    public static let G: UInt8 = 0x47
    public static let H: UInt8 = 0x48
    public static let I: UInt8 = 0x49
    public static let J: UInt8 = 0x4a
    public static let K: UInt8 = 0x4b
    public static let L: UInt8 = 0x4c
    public static let M: UInt8 = 0x4d
    public static let N: UInt8 = 0x4e
    public static let O: UInt8 = 0x4f
    public static let P: UInt8 = 0x50
    public static let Q: UInt8 = 0x51
    public static let R: UInt8 = 0x52
    public static let S: UInt8 = 0x53
    public static let T: UInt8 = 0x54
    public static let U: UInt8 = 0x55
    public static let V: UInt8 = 0x56
    public static let W: UInt8 = 0x57
    public static let X: UInt8 = 0x58
    public static let Y: UInt8 = 0x59
    public static let Z: UInt8 = 0x5a
    public static let a: UInt8 = 0x61
    public static let b: UInt8 = 0x62 // $2b$ (bcryptjs)
    public static let c: UInt8 = 0x63
    public static let d: UInt8 = 0x64
    public static let e: UInt8 = 0x65
    public static let f: UInt8 = 0x66
    public static let g: UInt8 = 0x67
    public static let h: UInt8 = 0x68
    public static let i: UInt8 = 0x69
    public static let j: UInt8 = 0x6a
    public static let k: UInt8 = 0x6b
    public static let l: UInt8 = 0x6c
    public static let m: UInt8 = 0x6d
    public static let n: UInt8 = 0x6e
    public static let o: UInt8 = 0x6f
    public static let p: UInt8 = 0x70
    public static let q: UInt8 = 0x71
    public static let r: UInt8 = 0x72
    public static let s: UInt8 = 0x73
    public static let t: UInt8 = 0x74
    public static let u: UInt8 = 0x75
    public static let v: UInt8 = 0x76
    public static let w: UInt8 = 0x77
    public static let x: UInt8 = 0x78
    public static let y: UInt8 = 0x79
    public static let z: UInt8 = 0x7a
    public static let max: UInt8 = 255
}

extension Array where Element == UInt8 {
    public static func += (lhs: inout Bytes, rhs: UInt8) {
        lhs.append(rhs)
    }

    public func split(separator: UInt8) -> [Bytes] {
        var parts: [Bytes] = []
        var current = Bytes()
        for byte in self {
            if byte == separator {
                if !current.isEmpty { parts.append(current) }
                current = Bytes()
            } else {
                current.append(byte)
            }
        }
        if !current.isEmpty { parts.append(current) }
        return parts
    }

    public var decimalInt: Int? {
        Int(String(bytes: self, encoding: .utf8) ?? "")
    }
}

extension ArraySlice where Element == UInt8 {
    public var array: Bytes { Array(self) }
}

// MARK: - Random (Salt.swift)

public protocol RandomProtocol {
    func bytes(count: Int) throws -> Bytes
}

public struct OSRandom: RandomProtocol {
    public init() {}
    public func bytes(count: Int) throws -> Bytes {
        var data = Bytes(repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &data)
        guard status == errSecSuccess else {
            throw BCryptError.invalidSaltByteCount
        }
        return data
    }
}

// MARK: - API publique (compatible bcryptjs / pinService.js)

public enum BCryptKit {
    /// Même paramètres que bcryptjs.genSalt(10) + hash.
    public static func hash(password: String, cost: UInt = 10) throws -> String {
        let salt = try Salt(.two(.b), cost: cost) // $2b$ — comme bcryptjs genSaltSync
        let digest = try Hash.make(message: password, with: salt)
        guard let str = String(bytes: digest, encoding: .utf8) else {
            throw BCryptError.invalidHash
        }
        return str
    }

    /// Équivalent bcrypt.compare(password, pin_hash).
    public static func verify(password: String, hash: String) throws -> Bool {
        try Hash.verify(message: password, matches: hash)
    }
}
