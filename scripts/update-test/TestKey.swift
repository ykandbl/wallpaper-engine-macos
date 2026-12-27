import Foundation
import CryptoKit
let dir = URL(fileURLWithPath: "signing-private", isDirectory: true)
let fm = FileManager.default
try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
let file = dir.appendingPathComponent("sparkle-ed25519.key")
let key = Curve25519.Signing.PrivateKey()
try key.rawRepresentation.base64EncodedData().write(to: file, options: .withoutOverwriting)
try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
let loaded = try Curve25519.Signing.PrivateKey(rawRepresentation: Data(base64Encoded: Data(contentsOf: file))!)
precondition(loaded.publicKey.rawRepresentation == key.publicKey.rawRepresentation)
print(loaded.publicKey.rawRepresentation.base64EncodedString())
