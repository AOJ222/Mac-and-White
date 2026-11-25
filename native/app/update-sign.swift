// update-sign.swift: makes and uses the key that signs a release's update manifest (update.json).
//
// The Settings app (native/app/settings/BlackWhiteSettings.swift) installs an update only when
// update.json.sig is a valid Ed25519 signature of update.json under the public key built into the app.
// This is the other half: it makes that key and writes the signature. System frameworks only (CryptoKit).
//
//   update-sign new-key KEYFILE             makes a new key in KEYFILE (mode 600; refuses to replace a
//                                           file that is there, or to make one inside a git work tree) and
//                                           prints the PUBLIC key; the private half is never printed
//   update-sign public KEYFILE              prints the public key (base64) and its fingerprint
//   update-sign sign KEYFILE FILE SIGFILE   writes the signature of FILE's bytes to SIGFILE (base64 and a
//                                           newline), then checks it against the public key; refuses a
//                                           KEYFILE that is inside a git work tree
//   update-sign verify PUBLIC FILE SIGFILE  exits 0 when SIGFILE is a valid signature of FILE under the
//                                           public key PUBLIC (base64), 1 when it is not
//
// KEYFILE holds the key's 32 secret bytes as base64 on one line. Keep it out of every repository and
// keep a copy somewhere safe: an installed app trusts only the key it was built with, so a release signed
// with a new key can only reach people who download it by hand.
//
// Built by hand when needed:  swiftc -O native/app/update-sign.swift -o update-sign

import CryptoKit
import Darwin
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(2)
}

/// The git work tree a file is in (a folder above it holds a .git), nil when there is none. A private key
/// must never sit in one: the next `git add .` would take it.
func gitWorkTree(containing path: String) -> String? {
    var folder = URL(fileURLWithPath: path).resolvingSymlinksInPath().deletingLastPathComponent()
    while true {
        if FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path) { return folder.path }
        let parent = folder.deletingLastPathComponent()
        if parent.path == folder.path { return nil }
        folder = parent
    }
}

func refuseInsideGit(_ path: String) {
    if let tree = gitWorkTree(containing: path) {
        fail("\(path) is inside a git work tree (\(tree)). A private key must never be in a repository: keep it in a folder outside every one, for example ~/.bw-port.")
    }
}

func fingerprint(_ publicKey: Data) -> String {
    SHA256.hash(data: publicKey).prefix(8).map { String(format: "%02x", $0) }.joined()
}

func readKey(_ path: String) -> Curve25519.Signing.PrivateKey {
    guard let data = FileManager.default.contents(atPath: path),
          let text = String(data: data, encoding: .utf8),
          let raw = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)), raw.count == 32,
          let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else {
        fail("\(path) does not hold a key made by this tool")
    }
    return key
}

func readSignature(_ path: String) -> Data? {
    guard let data = FileManager.default.contents(atPath: path),
          let text = String(data: data, encoding: .utf8),
          let raw = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)), raw.count == 64 else { return nil }
    return raw
}

let args = Array(CommandLine.arguments.dropFirst())
switch args.first {
case "new-key" where args.count == 2:
    let path = args[1]
    refuseInsideGit(path)
    let key = Curve25519.Signing.PrivateKey()
    // O_EXCL: an existing key is never replaced; mode 600 from the first byte
    let fd = open(path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
    guard fd >= 0 else { fail("\(path) was not created (\(String(cString: strerror(errno))))") }
    let line = Data((key.rawRepresentation.base64EncodedString() + "\n").utf8)
    let written = line.withUnsafeBytes { write(fd, $0.baseAddress, line.count) }
    close(fd)
    guard written == line.count else { fail("\(path) could not be written") }
    let pub = key.publicKey.rawRepresentation
    print("public=\(pub.base64EncodedString())")
    print("fingerprint=\(fingerprint(pub))")
case "public" where args.count == 2:
    let pub = readKey(args[1]).publicKey.rawRepresentation
    print("public=\(pub.base64EncodedString())")
    print("fingerprint=\(fingerprint(pub))")
case "sign" where args.count == 4:
    refuseInsideGit(args[1])
    let key = readKey(args[1])
    guard let message = FileManager.default.contents(atPath: args[2]) else { fail("\(args[2]) could not be read") }
    guard let signature = try? key.signature(for: message) else { fail("the signature could not be made") }
    guard key.publicKey.isValidSignature(signature, for: message) else { fail("the signature did not check; nothing was written") }
    do { try Data((signature.base64EncodedString() + "\n").utf8).write(to: URL(fileURLWithPath: args[3])) } catch {
        fail("\(args[3]) could not be written")
    }
    print("signed \(message.count) bytes with key \(fingerprint(key.publicKey.rawRepresentation))")
case "verify" where args.count == 4:
    guard let raw = Data(base64Encoded: args[1].trimmingCharacters(in: .whitespacesAndNewlines)), raw.count == 32,
          let pub = try? Curve25519.Signing.PublicKey(rawRepresentation: raw) else { fail("the public key is not a key") }
    guard let message = FileManager.default.contents(atPath: args[2]) else { fail("\(args[2]) could not be read") }
    guard let signature = readSignature(args[3]), pub.isValidSignature(signature, for: message) else {
        print("signature=invalid")
        exit(1)
    }
    print("signature=valid")
default:
    fail("usage: update-sign new-key KEYFILE | public KEYFILE | sign KEYFILE FILE SIGFILE | verify PUBLIC FILE SIGFILE")
}
