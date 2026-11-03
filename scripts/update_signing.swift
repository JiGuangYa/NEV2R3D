// Ed25519 key that signs update archives. The private half lives only in this Mac's login
// keychain; the public half is compiled into the app (`UpdateConfiguration.publicKey`).
//
//   swift scripts/update_signing.swift create-key    create the key unless it exists, print the public key
//   swift scripts/update_signing.swift public-key    print the public key
//   swift scripts/update_signing.swift sign <file>   print the file's signature (Base64)
//
// Without this key no installed copy accepts a new update, so back it up: Keychain Access →
// login → "NEV2R3D update signing".

import CryptoKit
import Foundation
import Security

let service = "NEV2R3D update signing"
let account = "com.jiguang.NEV2R3D"

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("\(message)\n".utf8))
    exit(1)
}

func baseQuery() -> [String: Any] {
    [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: account
    ]
}

func storedKey() -> Curve25519.Signing.PrivateKey? {
    var query = baseQuery()
    query[kSecReturnData as String] = true
    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess,
          let encoded = result as? Data,
          let seed = Data(base64Encoded: encoded),
          let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: seed) else {
        fail("Couldn't read the signing key from the keychain (\(status)).")
    }
    return key
}

func createKey() -> Curve25519.Signing.PrivateKey {
    let key = Curve25519.Signing.PrivateKey()
    var query = baseQuery()
    query[kSecAttrLabel as String] = service
    query[kSecAttrComment as String] = "Public key: \(key.publicKey.rawRepresentation.base64EncodedString())"
    query[kSecValueData as String] = key.rawRepresentation.base64EncodedData()
    let status = SecItemAdd(query as CFDictionary, nil)
    guard status == errSecSuccess else { fail("Couldn't save the signing key to the keychain (\(status)).") }
    FileHandle.standardError.write(Data("Created a new signing key in the login keychain.\n".utf8))
    return key
}

func existingKey() -> Curve25519.Signing.PrivateKey {
    guard let key = storedKey() else {
        fail("No signing key in the keychain. Restore it from a backup; a new key would not match the installed apps.")
    }
    return key
}

let arguments = CommandLine.arguments.dropFirst()
switch arguments.first {
case "create-key":
    let key = storedKey() ?? createKey()
    print(key.publicKey.rawRepresentation.base64EncodedString())
case "public-key":
    print(existingKey().publicKey.rawRepresentation.base64EncodedString())
case "sign":
    guard arguments.count == 2, let path = arguments.last else { fail("Usage: sign <file>") }
    let key = existingKey()
    guard let data = FileManager.default.contents(atPath: path) else { fail("Couldn't read \(path)") }
    let signature = try key.signature(for: data)
    guard key.publicKey.isValidSignature(signature, for: data) else { fail("The new signature didn't verify.") }
    print(signature.base64EncodedString())
default:
    fail("Usage: update_signing.swift create-key | public-key | sign <file>")
}
