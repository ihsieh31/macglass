import Foundation
import MacGlassCore
import Security

/// Everything we need from the installed Tailscale app: our address, who is calling, and the certificate.
final class Tailscale: @unchecked Sendable {
    struct Identity { var domain: String; var owner: String }
    /// The chain goes along with our own certificate, or Safari may not be able to verify it.
    struct Certificate: @unchecked Sendable { var identity: SecIdentity; var chain: [SecCertificate] }

    private static let cli = "/Applications/Tailscale.app/Contents/MacOS/Tailscale"
    private var cache: [String: (at: Double, allowed: Bool, name: String)] = [:]
    private let lock = NSLock()

    static func identity() -> Identity? {
        guard let data = Shell.run(cli, ["status", "--json"]),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let domain = (root["CertDomains"] as? [String])?.first,
              let me = root["Self"] as? [String: Any], let userID = me["UserID"] as? Int,
              let users = root["User"] as? [String: Any],
              let login = (users[String(userID)] as? [String: Any])?["LoginName"] as? String else { return nil }
        return Identity(domain: domain, owner: login)
    }

    func check(address: String, owner: String) -> (allowed: Bool, name: String) {
        lock.lock()
        if let hit = cache[address], monotonicNow() - hit.at < 300 { lock.unlock(); return (hit.allowed, hit.name) }
        lock.unlock()
        guard let data = Shell.run(Self.cli, ["whois", "--json", address], timeout: 5),
              let peer = AccessPolicy.peer(fromWhois: data) else { return (false, "unknown") }
        let allowed = AccessPolicy.allows(peer, owner: owner)
        lock.lock(); cache[address] = (monotonicNow(), allowed, peer.name); lock.unlock()
        return (allowed, peer.name)
    }

    /// Fetches the HTTPS certificate (Tailscale renews it when it is about to expire) and loads it in memory only.
    static func certificate(domain: String) -> Certificate? {
        guard let pem = Shell.run(cli, ["cert", "--cert-file", "-", "--key-file", "-", "--min-validity", "240h", domain], timeout: 120) else { Log.info("Tailscale gave no certificate for \(domain)"); return nil }
        let password = UUID().uuidString
        // openssl reads its input twice (key, then certificates), so it gets two pipes. Nothing is written to disk.
        let convert = "p=$(cat); exec /usr/bin/openssl pkcs12 -export -inkey <(print -r -- $p) -in <(print -r -- $p) -passout pass:$1"
        guard let p12 = Shell.run("/bin/zsh", ["-fc", convert, "zsh", password], input: pem) else { Log.info("could not convert the certificate"); return nil }
        var items: CFArray?
        let options: [CFString: Any] = [kSecImportExportPassphrase: password, kSecImportToMemoryOnly: true]
        guard SecPKCS12Import(p12 as CFData, options as CFDictionary, &items) == errSecSuccess,
              let first = (items as? [[String: Any]])?.first, let identity = first[kSecImportItemIdentity as String] else { Log.info("could not load the certificate"); return nil }
        let chain = first[kSecImportItemCertChain as String] as? [SecCertificate] ?? []
        return Certificate(identity: identity as! SecIdentity, chain: Array(chain.dropFirst()))
    }
}
