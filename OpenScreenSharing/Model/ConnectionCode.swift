import Foundation

nonisolated struct ConnectionCode: Codable, Sendable {
    static let scheme = "remotelens"
    static let currentVersion = 1

    var version = ConnectionCode.currentVersion
    var name = ""
    var protocolName = RemoteProtocol.vnc.rawValue
    var host = ""
    var port = ComputerAddress.defaultPort
    var username = ""
    var password: String?
    var highPerformance: Bool?
    var networkQuality: NetworkQuality?
    var internetMaximumFrameRate: MaximumFrameRate?

    init(
        name: String, remoteProtocol: RemoteProtocol, address: ComputerAddress, username: String, password: String?,
        highPerformance: Bool?, networkQuality: NetworkQuality?, internetMaximumFrameRate: MaximumFrameRate?
    ) {
        self.name = name
        protocolName = remoteProtocol.rawValue
        host = address.host
        port = address.port
        self.username = username
        self.password = password
        self.highPerformance = highPerformance
        self.networkQuality = networkQuality
        self.internetMaximumFrameRate = internetMaximumFrameRate
    }

    init(computer: Computer, includePassword: Bool) {
        let authenticates = computer.authenticates
        self.init(
            name: computer.name,
            remoteProtocol: computer.remoteProtocol,
            address: computer.address,
            username: authenticates ? computer.username : "",
            password: authenticates && includePassword ? CredentialStore.password(for: computer.id) : nil,
            highPerformance: computer.remoteProtocol == .vnc ? computer.usesHighPerformance : nil,
            networkQuality: computer.remoteProtocol == .vnc && computer.usesHighPerformance ? computer.networkQuality : nil,
            internetMaximumFrameRate: computer.remoteProtocol == .vnc && computer.usesHighPerformance
                ? computer.internetMaximumFrameRate : nil)
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? Self.currentVersion
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        protocolName = try container.decodeIfPresent(String.self, forKey: .protocolName) ?? RemoteProtocol.vnc.rawValue
        host = try container.decodeIfPresent(String.self, forKey: .host) ?? ""
        port = try container.decodeIfPresent(Int.self, forKey: .port) ?? ComputerAddress.defaultPort
        username = try container.decodeIfPresent(String.self, forKey: .username) ?? ""
        password = try container.decodeIfPresent(String.self, forKey: .password)
        highPerformance = try container.decodeIfPresent(Bool.self, forKey: .highPerformance)
        networkQuality = try container.decodeIfPresent(NetworkQuality.self, forKey: .networkQuality)
        internetMaximumFrameRate = try container.decodeIfPresent(MaximumFrameRate.self, forKey: .internetMaximumFrameRate)
    }

    init?(string: String) {
        let text = string.trimmingCharacters(in: .whitespacesAndNewlines)
        if let components = URLComponents(string: text),
            components.scheme?.lowercased() == Self.scheme,
            let value = components.queryItems?.first(where: { $0.name == "data" })?.value
        {
            guard let data = Self.base64URLDecoded(value),
                let code = try? JSONDecoder().decode(ConnectionCode.self, from: data),
                code.version <= Self.currentVersion,
                code.importedConnection != nil
            else { return nil }
            self = code
            return
        }
        guard let link = RemoteLink(string: text) else { return nil }
        self.init(
            name: "", remoteProtocol: link.remoteProtocol, address: link.address, username: link.username ?? "",
            password: link.password, highPerformance: nil, networkQuality: nil, internetMaximumFrameRate: nil)
    }

    var remoteProtocol: RemoteProtocol? { RemoteProtocol(rawValue: protocolName) }

    var importedConnection: ImportedConnection? {
        guard let remoteProtocol, let host = ComputerAddress.host(parsing: host), (1...65535).contains(port) else {
            return nil
        }
        let configuration = networkQuality.map {
            NetworkConfiguration(quality: $0, internetMaximumFrameRate: internetMaximumFrameRate ?? .sixty)
        }
        return ImportedConnection(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            address: ComputerAddress(host: host, port: port),
            remoteProtocol: remoteProtocol,
            username: username.trimmingCharacters(in: .whitespacesAndNewlines),
            password: password.flatMap { $0.isEmpty ? nil : $0 },
            usesHighPerformance: highPerformance,
            networkConfiguration: configuration)
    }

    var encodedString: String? {
        guard version == Self.currentVersion, importedConnection != nil, let data = try? JSONEncoder().encode(self) else {
            return nil
        }
        var components = URLComponents()
        components.scheme = Self.scheme
        components.host = "import"
        components.queryItems = [URLQueryItem(name: "data", value: Self.base64URLEncoded(data))]
        return components.string
    }

    private static func base64URLEncoded(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func base64URLDecoded(_ string: String) -> Data? {
        var value = string.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let remainder = value.count % 4
        if remainder > 0 {
            value += String(repeating: "=", count: 4 - remainder)
        }
        return Data(base64Encoded: value)
    }
}
