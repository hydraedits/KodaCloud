import Foundation
import JavaScriptCore

/// YouTube scrambles the stream links it gives a signed-in account, and its site unscrambles them
/// with its own player script. Koda runs that same script, in JavaScriptCore, for age-restricted
/// songs only: everything else comes with plain links. The script sees no page, network, cookie
/// or app object. It costs about 30 MB while loaded, so it is let go soon after its last use.
actor PlayerScript {
    private let session: URLSession
    private var source: (packed: Data, timestamp: Int, fetched: Date)?
    private var context: JSContext?
    private var release: Task<Void, Never>?

    init(session: URLSession) { self.session = session }

    /// Which version the links must be scrambled for; sent with the request for them.
    func timestamp() async throws -> Int {
        if let source, source.fetched.timeIntervalSinceNow > -6 * 3600 { return source.timestamp }
        let api = try await text("https://www.youtube.com/iframe_api")
        guard let id = Self.first(#"/player\\?/([0-9a-f]{8})\\?/"#, in: api) else { throw MusicError.network }
        let script = try await text("https://www.youtube.com/s/player/\(id)/player_es6_tcl.vflset/en_US/base.js")
        guard let stamp = Self.first(#"(?:signatureTimestamp|sts)[:=]"?(\d{5,8})"#, in: script).flatMap(Int.init) else { throw MusicError.network }
        source = (try (Data(script.utf8) as NSData).compressed(using: .zlib) as Data, stamp, Date())
        context = nil
        return stamp
    }

    /// A format's playable link, from its plain `url` or its `signatureCipher`.
    func link(for format: JSON) async throws -> URL {
        _ = try await timestamp()
        var link = format["url"].nonEmpty ?? "", signature: String?, field = ""
        if link.isEmpty {
            let items = URLComponents(string: "https://www.youtube.com/?" + (format["signatureCipher"].string ?? ""))?.queryItems ?? []
            func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
            guard let scrambled = value("s"), let base = value("url") else { throw MusicError.unplayable(nil) }
            (link, signature, field) = (base, scrambled, value("sp") ?? "signature")
        }
        let n = Self.first(#"[?&]n=([\w-]+)"#, in: link)
        guard let answer = Self.solve(n: n, signature: signature, in: try ready()) else { throw MusicError.unplayable(nil) }
        if let n, let newN = answer.n {
            link = link.replacingOccurrences(of: "&n=\(n)", with: "&n=\(newN)").replacingOccurrences(of: "?n=\(n)", with: "?n=\(newN)")
        }
        if let newSignature = answer.signature { link += "&\(field)=\(newSignature)" }
        // The script's answer is only ever sent to YouTube's media hosts.
        guard let url = URL(string: link), url.scheme == "https", url.host?.hasSuffix(".googlevideo.com") == true else { throw MusicError.unplayable(nil) }
        return url
    }

    private func ready() throws -> JSContext {
        release?.cancel()
        release = Task {
            try? await Task.sleep(for: .seconds(120))
            if !Task.isCancelled { context = nil }
        }
        if let context { return context }
        guard let packed = source?.packed, let script = try? (packed as NSData).decompressed(using: .zlib) as Data,
              let loaded = Self.load(String(decoding: script, as: UTF8.self)) else { throw MusicError.unplayable(nil) }
        context = loaded
        return loaded
    }

    private func text(_ address: String) async throws -> String {
        var request = URLRequest(url: URL(string: address)!)
        request.timeoutInterval = 15
        request.setValue(Clients.browserUserAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw MusicError.network }
        return String(decoding: data, as: UTF8.self)
    }

    static func first(_ pattern: String, in text: String) -> String? {
        guard let match = try? NSRegularExpression(pattern: pattern).firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    /// The signature comes back already escaped for a link.
    static func solve(n: String?, signature: String?, in context: JSContext) -> (n: String?, signature: String?)? {
        guard let reply = context.objectForKeyedSubscript("kodaSolve")?.call(withArguments: [n ?? "unused0000000000", signature ?? ""]),
              reply.isArray, let parts = reply.toArray() as? [String], parts.count == 2 else { return nil }
        return (n == nil ? nil : parts[0], signature == nil ? nil : parts[1])
    }

    /// The player's own link builder takes a link, a field name and a scrambled signature. It is
    /// found by what it does (make a link, then conditionally set its signature) and handed out
    /// from inside the script. Newer scripts scramble property names behind a number set by
    /// whoever calls it, so every value is tried until the link carries the `alr=yes` it adds.
    static func load(_ source: String) -> JSContext? {
        let end = "})(_yt_player);"
        guard let name = first(#"([\w$]+)=function\(([\w$]+),[\w$]+=[^,()]+,[\w$]+=[^,()]+\)\{(?:var [^;]+;)?(?:g\.[^;]+;)?\2=new g\.[\w$]+\(\2,!0\);"#, in: source),
              let tail = source.range(of: end, options: .backwards), let context = JSContext() else { return nil }
        context.exceptionHandler = { _, _ in }
        context.evaluateScript("""
        var window=this,self=this,document={},navigator={userAgent:""},XMLHttpRequest=function(){},
        location={hash:"",host:"www.youtube.com",hostname:"www.youtube.com",href:"https://www.youtube.com/watch?v=x",
        origin:"https://www.youtube.com",pathname:"/watch",port:"",protocol:"https:",search:"?v=x"};
        """)
        context.evaluateScript(source.replacingCharacters(in: tail, with: ";g.kodaLink=\(name);" + end))
        context.evaluateScript(#"""
        var kodaState=null;
        function kodaSolve(n,s){
          var g=_yt_player,build=g.kodaLink,slot=Function.prototype.toString.call(build).match(/g\.([\w$]+)\[(\d+)\]%(\d+)/);
          function attempt(v){try{
            if(slot)g[slot[1]][+slot[2]]=v;
            var link=build('https://a.googlevideo.com/videoplayback?itag=140&n='+n,'kodasig',encodeURIComponent(s));
            var answer=link.get('n'),signature=link.get('kodasig')||'';
            if(link.get('alr')==='yes'&&typeof answer==='string'&&answer!==n&&(!s||signature))return [answer,signature];
          }catch(e){}return null}
          var known=attempt(kodaState||0);
          if(known||!slot)return known;
          for(var v=0;v<+slot[3];v++){known=attempt(v);if(known){kodaState=v;return known}}
          return null;
        }
        """#)
        return context.objectForKeyedSubscript("kodaSolve")?.isObject == true ? context : nil
    }
}
