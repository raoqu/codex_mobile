import CryptoKit
import Foundation
import Security

struct Pair: Codable, Identifiable, Equatable {
  let url, pin, token: String
  let name: String?
  var relay: String?
  var id: String { pin }
  var groupFilterKey: String { "groupFilter." + pin }
  var favoritesKey: String { "favoriteProjects." + pin }
  // A route change keeps the pairing. Replacing its credentials starts fresh.
  var fileCacheID: String {
    Data(SHA256.hash(data: Data((pin + token).utf8))).base64EncodedString()
  }
  var label: String {
    if let name, !name.isEmpty { return name }
    return URL(string: url)?.host ?? url
  }
  static func validRelay(_ raw: String) -> Bool {
    if let host = URLComponents(string: raw)?.host, !host.isEmpty,
      raw == "wss://\(host)/v1/tunnel"
    {
      return true
    }
    guard let parts = URLComponents(string: raw), let host = parts.host,
      let port = parts.port, (1...65535).contains(port), raw == "https://\(host):\(port)"
    else { return false }
    let octets = host.split(separator: ".").compactMap { UInt8($0) }
    guard octets.count == 4, octets.map(String.init).joined(separator: ".") == host else {
      return false
    }
    return octets[0] == 10 || octets[0] == 127
      || (octets[0] == 172 && (16...31).contains(octets[1]))
      || (octets[0] == 192 && octets[1] == 168)
  }
  var valid: Bool {
    guard let parts = URLComponents(string: url), parts.scheme == "https", parts.host != nil,
      parts.user == nil, parts.password == nil, parts.path.isEmpty,
      parts.query == nil, parts.fragment == nil
    else { return false }
    if let relay, relay == url || !Self.validRelay(relay) { return false }
    return [pin, token].allSatisfy { $0.count == 64 && $0.allSatisfy(\.isHexDigit) }
  }
}
enum Vault {
  static let query: [String: Any] = [
    kSecClass as String: kSecClassGenericPassword,
    kSecAttrService as String: "cc.raoqu.codex-mobile",
    kSecAttrAccount as String: "host.v1",
  ]
  // The first entry is the active host. Also accept the single pair saved by 1.2.
  static func decode(_ data: Data) throws -> [Pair] {
    let decoder = JSONDecoder()
    let pairs: [Pair]
    if let one = try? decoder.decode(Pair.self, from: data) {
      pairs = [one]
    } else if let list = try? decoder.decode([Pair].self, from: data) {
      pairs = list
    } else {
      throw Failure("无法识别配对信息")
    }
    guard !pairs.isEmpty, pairs.allSatisfy(\.valid), Set(pairs.map(\.pin)).count == pairs.count
    else {
      throw Failure("配对信息无效或包含重复主机")
    }
    return pairs
  }
  static func read() throws -> [Pair] {
    guard let data = try readValue(query) else { return [] }
    return try decode(data)
  }
  static func readValue(_ query: [String: Any]) throws -> Data? {
    var q = query
    q[kSecReturnData as String] = true
    var value: CFTypeRef?
    let status = SecItemCopyMatching(q as CFDictionary, &value)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let data = value as? Data else {
      throw Failure("无法读取钥匙串，请解锁设备后重试")
    }
    return data
  }
  static func replace(_ pairs: [Pair]) throws {
    try writeValue(pairs.isEmpty ? nil : try JSONEncoder().encode(pairs), for: query)
  }
  static func writeValue(_ data: Data?, for query: [String: Any]) throws {
    if let data {
      var q = query
      q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
      q[kSecValueData as String] = data
      var status = SecItemAdd(q as CFDictionary, nil)
      if status == errSecDuplicateItem {
        status = SecItemUpdate(
          query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
      }
      guard status == errSecSuccess else { throw Failure("无法写入钥匙串") }
    } else {
      let status = SecItemDelete(query as CFDictionary)
      guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure("无法清除配对") }
    }
  }
}
struct Failure: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}
