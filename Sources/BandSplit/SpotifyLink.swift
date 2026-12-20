// BandSplit · Created by Omer Aviad
// © 2026 Omer Aviad. All rights reserved.

import AppKit
import CryptoKit
import Foundation
import Network
import Security

/// Spotify integration.
/// - Now playing: from the Spotify app's own playback notifications. No
///   sign-in, no permissions.
/// - Up next: Spotify Web API (GET /v1/me/player/queue), after a one-time
///   sign-in with the user's own Spotify developer app (Personal tier; the
///   owning account needs Premium). PKCE with a loopback redirect, so no
///   secret is stored; the refresh token is kept in the Keychain.
final class SpotifyLink: ObservableObject {
    struct Track: Equatable, Identifiable {
        var id: String
        var name: String
        var artist: String
        var artworkURL: URL?
    }

    static let redirectPort: UInt16 = 43821
    static var redirectURI: String { "http://127.0.0.1:\(redirectPort)/callback" }
    static let dashboardURL = URL(string: "https://developer.spotify.com/dashboard")!

    @Published private(set) var now: Track?
    @Published private(set) var isPlaying = false
    @Published private(set) var upNext: [Track] = []
    @Published private(set) var connected = false
    @Published private(set) var connecting = false
    @Published var message: String?
    @Published var clientID: String {
        didSet { UserDefaults.standard.set(clientID.trimmingCharacters(in: .whitespaces), forKey: "spotifyClientID") }
    }

    private var accessToken: String?
    private var tokenExpiry = Date.distantPast
    private var listener: NWListener?
    private var verifier = ""
    private var state = ""
    private var pollTimer: Timer?
    private let session = URLSession(configuration: .ephemeral)

    init() {
        clientID = UserDefaults.standard.string(forKey: "spotifyClientID") ?? ""
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(playbackChanged(_:)),
            name: NSNotification.Name("com.spotify.client.PlaybackStateChanged"), object: nil)
        if Keychain.read() != nil, !clientID.isEmpty {
            connected = true
            refreshQueue()
            startPolling()
        }
    }

    // MARK: Now playing (no sign-in)

    @objc private func playbackChanged(_ note: Notification) {
        let info = note.userInfo ?? [:]
        let state = info["Player State"] as? String ?? ""
        let id = info["Track ID"] as? String ?? ""
        DispatchQueue.main.async { [self] in
            isPlaying = state == "Playing"
            if state == "Stopped" { now = nil; upNext = []; return }
            let name = info["Name"] as? String ?? ""
            let artist = info["Artist"] as? String ?? ""
            if now?.id != id {
                now = Track(id: id, name: name, artist: artist, artworkURL: nil)
                fetchArtwork(trackID: id)
            }
            if connected {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { self.refreshQueue() }
            }
        }
    }

    /// Cover art from Spotify's public oEmbed endpoint (no sign-in needed).
    private func fetchArtwork(trackID: String) {
        guard trackID.hasPrefix("spotify:") else { return }
        let parts = trackID.split(separator: ":")
        guard parts.count == 3 else { return }
        var c = URLComponents(string: "https://open.spotify.com/oembed")!
        c.queryItems = [URLQueryItem(name: "url", value: "https://open.spotify.com/\(parts[1])/\(parts[2])")]
        session.dataTask(with: c.url!) { [weak self] data, _, _ in
            guard let data, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let thumb = json["thumbnail_url"] as? String, let url = URL(string: thumb) else { return }
            DispatchQueue.main.async {
                if self?.now?.id == trackID { self?.now?.artworkURL = url }
            }
        }.resume()
    }

    // MARK: Sign-in (PKCE, loopback)

    func connect() {
        let id = clientID.trimmingCharacters(in: .whitespaces)
        guard !id.isEmpty else { message = "Paste your Spotify app's Client ID first."; return }
        message = nil
        verifier = Self.randomString(64)
        state = Self.randomString(16)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        do {
            try startListener()
        } catch {
            message = "Could not open the local sign-in port \(Self.redirectPort): \(error.localizedDescription)"
            return
        }
        var c = URLComponents(string: "https://accounts.spotify.com/authorize")!
        c.queryItems = [
            URLQueryItem(name: "client_id", value: id),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: Self.redirectURI),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "scope", value: "user-read-playback-state user-read-currently-playing"),
            URLQueryItem(name: "state", value: state),
        ]
        connecting = true
        NSWorkspace.shared.open(c.url!)
    }

    func disconnect() {
        Keychain.delete()
        accessToken = nil
        connected = false
        upNext = []
        pollTimer?.invalidate(); pollTimer = nil
    }

    private func startListener() throws {
        listener?.cancel()
        let params = NWParameters.tcp
        params.requiredInterfaceType = .loopback
        params.allowLocalEndpointReuse = true
        let l = try NWListener(using: params, on: NWEndpoint.Port(rawValue: Self.redirectPort)!)
        l.newConnectionHandler = { [weak self] conn in self?.handle(conn) }
        l.start(queue: .main)
        listener = l
    }

    private func handle(_ conn: NWConnection) {
        conn.start(queue: .main)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, _, _ in
            guard let self else { return }
            let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let firstLine = request.split(separator: "\r\n").first.map(String.init) ?? ""
            let path = firstLine.split(separator: " ").dropFirst().first.map(String.init) ?? ""
            let items = URLComponents(string: "http://127.0.0.1\(path)")?.queryItems ?? []
            let code = items.first { $0.name == "code" }?.value
            let returnedState = items.first { $0.name == "state" }?.value
            let error = items.first { $0.name == "error" }?.value
            let ok = path.hasPrefix("/callback") && code != nil && returnedState == self.state
            let body = Self.page(ok ? "Spotify is connected." : "Spotify sign-in didn't finish\(error.map { " (\($0))" } ?? "").",
                                 ok ? "You can close this tab and go back to BandSplit." : "Go back to BandSplit and try again.")
            let response = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
            conn.send(content: response.data(using: .utf8), completion: .contentProcessed { _ in conn.cancel() })
            guard path.hasPrefix("/callback") else { return }
            self.listener?.cancel(); self.listener = nil
            if ok, let code { self.exchange(code: code) } else {
                self.connecting = false
                self.message = "Spotify sign-in was cancelled or failed\(error.map { " (\($0))" } ?? "")."
            }
        }
    }

    private func exchange(code: String) {
        tokenRequest([
            "grant_type": "authorization_code", "code": code, "redirect_uri": Self.redirectURI,
            "client_id": clientID.trimmingCharacters(in: .whitespaces), "code_verifier": verifier,
        ]) { [weak self] ok in
            guard let self else { return }
            self.connecting = false
            if ok {
                self.connected = true
                self.message = nil
                self.refreshQueue()
                self.startPolling()
            } else {
                self.message = self.message ?? "Spotify didn't accept the sign-in. Check the Client ID and that the redirect URI is \(Self.redirectURI)."
            }
        }
    }

    private func tokenRequest(_ form: [String: String], done: @escaping (Bool) -> Void) {
        var req = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var c = URLComponents(); c.queryItems = form.map { URLQueryItem(name: $0.key, value: $0.value) }
        req.httpBody = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        session.dataTask(with: req) { [weak self] data, response, _ in
            let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            DispatchQueue.main.async {
                guard let self else { return }
                guard let token = json?["access_token"] as? String else {
                    if let err = json?["error_description"] as? String ?? json?["error"] as? String { self.message = "Spotify: \(err)" }
                    done(false); return
                }
                self.accessToken = token
                self.tokenExpiry = Date().addingTimeInterval((json?["expires_in"] as? Double ?? 3600) - 60)
                if let refresh = json?["refresh_token"] as? String { Keychain.save(refresh) }
                done(true)
            }
        }.resume()
    }

    /// A valid access token, refreshing it with the stored refresh token if needed.
    private func withToken(_ use: @escaping (String) -> Void) {
        if let t = accessToken, Date() < tokenExpiry { use(t); return }
        guard let refresh = Keychain.read() else { connected = false; return }
        tokenRequest(["grant_type": "refresh_token", "refresh_token": refresh,
                      "client_id": clientID.trimmingCharacters(in: .whitespaces)]) { [weak self] ok in
            guard let self else { return }
            if ok, let t = self.accessToken { use(t) } else {
                self.disconnect()
                self.message = "Your Spotify sign-in expired. Press Connect to sign in again."
            }
        }
    }

    // MARK: Up next

    private func startPolling() {
        pollTimer?.invalidate()
        let t = Timer(timeInterval: 15, repeats: true) { [weak self] _ in self?.refreshQueue() }
        RunLoop.main.add(t, forMode: .common)
        pollTimer = t
    }

    func refreshQueue() {
        guard connected else { return }
        withToken { [weak self] token in
            guard let self else { return }
            var req = URLRequest(url: URL(string: "https://api.spotify.com/v1/me/player/queue")!)
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            self.session.dataTask(with: req) { data, response, _ in
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                DispatchQueue.main.async {
                    if status == 401 { self.accessToken = nil; return }
                    if status == 403 {
                        self.message = "Spotify refused access (403). Your account must be added under Users in your Spotify developer app, and the app's owner needs Premium."
                        return
                    }
                    guard let json else { return }
                    if let cur = json["currently_playing"] as? [String: Any], let t = Self.track(cur) {
                        if self.now?.id != t.id || self.now?.artworkURL == nil { self.now = t }
                    }
                    let queue = (json["queue"] as? [[String: Any]] ?? []).compactMap(Self.track)
                    self.upNext = Array(queue.prefix(4))
                }
            }.resume()
        }
    }

    private static func track(_ item: [String: Any]) -> Track? {
        guard let name = item["name"] as? String else { return nil }
        let uri = item["uri"] as? String ?? (item["id"] as? String ?? UUID().uuidString)
        var artist = ((item["artists"] as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String }.joined(separator: ", ")
        var images = ((item["album"] as? [String: Any])?["images"] as? [[String: Any]]) ?? []
        if artist.isEmpty, let show = item["show"] as? [String: Any] {   // podcast episode
            artist = show["name"] as? String ?? ""
            images = (item["images"] as? [[String: Any]]) ?? (show["images"] as? [[String: Any]]) ?? []
        }
        let art = (images.last { ($0["width"] as? Int ?? 0) >= 64 } ?? images.first)?["url"] as? String
        return Track(id: uri, name: name, artist: artist, artworkURL: art.flatMap(URL.init(string:)))
    }

    // MARK: Helpers

    private static func randomString(_ count: Int) -> String {
        let chars = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        var g = SystemRandomNumberGenerator()
        return String((0..<count).map { _ in chars[Int(g.next() % UInt64(chars.count))] })
    }

    private static func page(_ title: String, _ text: String) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8"><title>BandSplit</title><style>
        body{margin:0;height:100vh;display:flex;align-items:center;justify-content:center;background:#0b0b0d;color:#eee;font:16px -apple-system,sans-serif}
        div{text-align:center} h1{font:600 34px "New York",Georgia,serif;color:#dbb566;margin:0 0 10px} p{color:#999}
        </style></head><body><div><h1>\(title)</h1><p>\(text)</p></div></body></html>
        """
    }
}

private extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

/// The Spotify refresh token, in the login Keychain.
private enum Keychain {
    static let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                       kSecAttrService as String: "BandSplit Spotify",
                                       kSecAttrAccount as String: "refresh_token"]

    static func save(_ token: String) {
        SecItemDelete(query as CFDictionary)
        var q = query
        q[kSecValueData as String] = Data(token.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(q as CFDictionary, nil)
    }

    static func read() -> String? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static func delete() { SecItemDelete(query as CFDictionary) }
}
