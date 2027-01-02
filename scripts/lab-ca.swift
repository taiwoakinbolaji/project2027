// macOS only. Keep the signer in memory and create its Secret exactly once.
// No key export mode, password arguments, temporary PEMs or automatic rotation.
import Foundation
import CryptoKit
import Security

func stop(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func run(_ args: [String], input: Data = Data()) -> Data {
    let process = Process(), reader = Pipe(), writer = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = args
    process.standardInput = writer
    process.standardOutput = reader
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { stop("Cannot launch tool") }
    writer.fileHandleForWriting.write(input)
    writer.fileHandleForWriting.closeFile()
    let output = reader.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { stop("Check \(args[0]) and prerequisites. Preserve any existing archive.") }
    return output
}

umask(0o077)
let home = FileManager.default.homeDirectoryForCurrentUser
let root = home.appendingPathComponent(".config/project2027")
let vault = root.appendingPathComponent("backups")
let archive = vault.appendingPathComponent("project2027-ca-v1.sealed-backup")
let anchor = root.appendingPathComponent("project2027-ca.crt")
let kube = ["kubectl", "--kubeconfig", home.appendingPathComponent(".kube/project2027.yaml").path,
            "--context=k3d-project2027", "-n", "cert-manager"]
let query: [String:Any] = [
    kSecClass as String: kSecClassGenericPassword,
    kSecAttrService as String: "project2027-ca-v1",
    kSecAttrAccount as String: NSUserName()
]

func checkDirectory(_ url: URL) throws {
    let info = try FileManager.default.attributesOfItem(atPath: url.path)
    guard info[.type] as? FileAttributeType == .typeDirectory,
          info[.ownerAccountID] as? Int == Int(getuid()),
          (info[.posixPermissions] as? Int ?? 0o777) & 0o077 == 0 else {
        stop("Require a private, owned directory at \(url.path)")
    }
}

func prepare() throws {
    guard !FileManager.default.fileExists(atPath: anchor.path),
          !FileManager.default.fileExists(atPath: archive.path) else { stop("Existing CA material. Verify or recover it.") }
    let key = run(["openssl", "genpkey", "-algorithm", "EC", "-pkeyopt", "ec_paramgen_curve:P-384"])
    let cert = run(["openssl", "req", "-new", "-x509", "-sha384", "-key", "/dev/stdin", "-days", "1825",
                    "-subj", "/CN=project2027 Local CA v1",
                    "-addext", "basicConstraints=critical,CA:TRUE,pathlen:0",
                    "-addext", "keyUsage=critical,keyCertSign,cRLSign",
                    "-addext", "subjectKeyIdentifier=hash"], input: key)
    let secret: [String:Any] = ["apiVersion":"v1", "kind":"Secret", "type":"kubernetes.io/tls", "immutable":true,
        "metadata":["name":"project2027-ca", "namespace":"cert-manager"],
        "data":["tls.crt":cert.base64EncodedString(), "tls.key":key.base64EncodedString()]]
    let password = SymmetricKey(size: .bits256)
    let data = password.withUnsafeBytes { Data($0).base64EncodedData() }
    let item = query.merging([kSecValueData as String:data]) { old, _ in old }
    let box = try AES.GCM.seal(JSONSerialization.data(withJSONObject: secret), using: password)
    guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { stop("Keychain refused a new unique CA item.") }
    try box.combined!.write(to: archive, options: .withoutOverwriting)
    try cert.write(to: anchor, options: .withoutOverwriting)
}

func verify() throws -> Data {
    let lookup = query.merging([kSecReturnData as String:true]) { old, _ in old }
    var result: CFTypeRef?
    guard SecItemCopyMatching(lookup as CFDictionary, &result) == errSecSuccess,
          let encoded = result as? Data, let password = Data(base64Encoded: encoded), password.count == 32 else {
        stop("Check access to the dedicated login Keychain item")
    }
    let box = try AES.GCM.SealedBox(combined: Data(contentsOf: archive))
    let payload = try AES.GCM.open(box, using: SymmetricKey(data: password))
    let secret = try JSONSerialization.jsonObject(with: payload) as? [String:Any]
    let anchorData = try Data(contentsOf: anchor)
    guard let data = secret?["data"] as? [String:String], data["tls.crt"] == anchorData.base64EncodedString(),
          let key = Data(base64Encoded: data["tls.key"] ?? ""),
          run(["openssl","pkey","-pubout"], input:key) == run(["openssl","x509","-pubkey","-noout"], input:anchorData)
    else { stop("Archive identity mismatch") }
    _ = run(["openssl", "verify", "-check_ss_sig", "-trusted", anchor.path, anchor.path])
    print("Verified encrypted archive, CA signature and key match.")
    return payload
}

do {
    let action = CommandLine.arguments.last
    guard ["ca-create","ca-verify","ca-restore"].contains(action) else { stop("Use Make from the repository root") }
    try checkDirectory(root)
    try checkDirectory(vault)
    if action != "ca-verify" {
        guard ProcessInfo.processInfo.environment["CONFIRM"] == "project2027",
              run(kube + ["get","secret","project2027-ca","--ignore-not-found","-o","name"]).isEmpty else {
            stop("Requires confirmation and an absent CA Secret. Never overwrite an existing CA.")
        }
        if action == "ca-create" { try prepare() }
    }
    let payload = try verify()
    if action != "ca-verify" {
        _ = run(kube + ["create","-f","-","-o","name"], input:payload)
        print("Created the immutable project2027-ca Secret.")
    }
} catch { stop("CA operation failed. Preserve the archive and Keychain item and inspect the recovery runbook.") }
