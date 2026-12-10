import Foundation

/// Python arka ucunu çalıştırır; stdout'taki her JSON satırını olay olarak iletir.
enum Backend {
    static let python = NSHomeDirectory() + "/.local/share/uv/tools/notebooklm-mcp-server/bin/python"
    /// Test kopyasında araçlar boş profil klasörüne yönlendirilir (gerçek oturumlar görünmez)
    static let profileEnv: [String: String] = {
        guard AppState.isolated else { return [:] }
        let ph = AppState.profileHome
        for d in ["", "/.claude", "/.codex"] { try? FileManager.default.createDirectory(atPath: ph + d, withIntermediateDirectories: true) }
        return ["HOME": ph, "CIKMIS_REAL_HOME": NSHomeDirectory(),
                "CLAUDE_CONFIG_DIR": ph + "/.claude", "CODEX_HOME": ph + "/.codex"]
    }()

    static var script: String {
        Bundle.main.resourcePath! + "/backend/cikmis_backend.py"
    }

    /// Komutu çalıştırır. `onEvent` ana iş parçacığında çağrılır. Dönen Process iptal için tutulabilir.
    @discardableResult
    static func run(_ args: [String], input: [String: Any]? = nil,
                    onEvent: @escaping ([String: Any]) -> Void,
                    onExit: (() -> Void)? = nil) -> Process {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: python)
        p.arguments = [script] + args
        var env = ProcessInfo.processInfo.environment
        env["CIKMIS_CACHE_NAME"] = AppState.cacheName
        env.merge(Self.profileEnv) { $1 }
        if AppState.isolated { for k in ["CLAUDE_CODE_OAUTH_TOKEN", "ANTHROPIC_API_KEY", "GCLI_ACCESS_TOKEN", "OPENAI_API_KEY"] { env[k] = nil } }
        // Finder'dan açılınca ~/.zshenv okunmaz: 1 yıllık Claude token'ı (claude setup-token) dosyadan yüklenir
        else if env["CLAUDE_CODE_OAUTH_TOKEN"] == nil,
                let t = try? String(contentsOfFile: NSHomeDirectory() + "/.claude/.oauth_token", encoding: .utf8)
                    .trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
            env["CLAUDE_CODE_OAUTH_TOKEN"] = t
        }
        env["PATH"] = "\(NSHomeDirectory())/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        env["PYTHONUNBUFFERED"] = "1"
        p.environment = env
        let out = Pipe(), inp = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = inp

        var buffer = Data()
        out.fileHandleForReading.readabilityHandler = { h in
            let chunk = h.availableData
            if chunk.isEmpty { h.readabilityHandler = nil; return }
            buffer.append(chunk)
            while let nl = buffer.firstIndex(of: 0x0A) {
                let line = buffer.subdata(in: buffer.startIndex..<nl)
                buffer.removeSubrange(buffer.startIndex...nl)
                if let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] {
                    DispatchQueue.main.async { onEvent(obj) }
                }
            }
        }
        p.terminationHandler = { _ in DispatchQueue.main.async { onExit?() } }
        do { try p.run() } catch {
            DispatchQueue.main.async { onEvent(["type": "error", "text": "Arka uç başlatılamadı: \(error.localizedDescription)"]); onExit?() }
            return p
        }
        if let input, let data = try? JSONSerialization.data(withJSONObject: input) {
            inp.fileHandleForWriting.write(data)
        }
        try? inp.fileHandleForWriting.close()
        return p
    }
}
