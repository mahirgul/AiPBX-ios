import Foundation
import JavaScriptCore

/// In-process `JavaScriptCore` runtime hosting `jssip.min.js`, `ios-bridge-shim.js`, and
/// `aipbx-sip-core.js` directly inside the Main App process.
///
/// Running JsSIP in-process eliminates `WKWebView`'s out-of-process `com.apple.WebKit.WebContent`
/// daemon, which iOS RunningBoard can leave suspended during background PushKit VoIP wakes.
///
/// Architectural layer (L1): owns only the serial JS queue, `JSContext`, timers, and raw
/// `iosBridge` message forwarding. Zero knowledge of CallKit, WebRTC, WebSockets, or AppState.
public final class SipJsRuntime {
    /// Forwarded `window.webkit.messageHandlers.iosBridge.postMessage(...)` payloads.
    public var onMessage: (([String: Any]) -> Void)?

    private let jsQueue = DispatchQueue(label: "com.mhrgl.aipbx.sipjs")
    private var vm: JSVirtualMachine?
    private var context: JSContext?
    private var timers: [Int: DispatchSourceTimer] = [:]
    private var isStarted = false

    public init() {}

    deinit {
        // Cancel dispatch sources synchronously: calling reset() with [weak self]
        // from deinit would always drop out because self is already deallocating.
        cancelAllTimers()
        context = nil
        vm = nil
        isStarted = false
    }

    public func startIfNeeded() {
        jsQueue.async { [weak self] in
            guard let self = self, !self.isStarted else { return }
            self.bootContext()
        }
    }

    public func reset() {
        jsQueue.async { [weak self] in
            guard let self = self else { return }
            self.cancelAllTimers()
            self.context = nil
            self.vm = nil
            self.isStarted = false
        }
    }

    private func cancelAllTimers() {
        for (_, timer) in timers {
            timer.cancel()
        }
        timers.removeAll()
    }

    /// Calls a global JS function by name on the dedicated serial JS queue.
    public func callFunction(_ name: String, arguments: [Any] = []) {
        jsQueue.async { [weak self] in
            guard let self = self, let ctx = self.context else { return }
            guard let fn = ctx.objectForKeyedSubscript(name), !fn.isUndefined, !fn.isNull else {
                return
            }
            let bridged = arguments.map { Self.bridgeArgument($0, in: ctx) }
            fn.call(withArguments: bridged)
        }
    }

    /// Evaluates a JS snippet on the dedicated serial JS queue.
    public func evaluateScript(_ script: String, sourceName: String = "eval.js", completion: ((Any?, String?) -> Void)? = nil) {
        jsQueue.async { [weak self] in
            guard let self = self, let ctx = self.context else {
                completion?(nil, "JS runtime not started")
                return
            }
            var capturedError: String?
            let prevHandler = ctx.exceptionHandler
            ctx.exceptionHandler = { _, exc in
                let msg = exc?.toString() ?? "Unknown JS error"
                capturedError = msg
                AppLogManager.shared.error("SipJsRuntime", "JS exception (\(sourceName)): \(msg)")
            }
            let value = ctx.evaluateScript(script, withSourceURL: URL(string: "aipbx-engine://local/\(sourceName)"))
            ctx.exceptionHandler = prevHandler
            if let err = capturedError {
                completion?(nil, err)
            } else {
                completion?(value?.toObject(), nil)
            }
        }
    }

    /// Evaluates an async JS function body (`return ...` / `await ...`) on the dedicated serial JS queue
    /// and invokes `completion` once its Promise settles.
    internal func evaluateAsyncScript(_ body: String, completion: @escaping (Any?, String?) -> Void) {
        jsQueue.async { [weak self] in
            guard let self = self, let ctx = self.context else {
                completion(nil, "JS runtime not started")
                return
            }
            let callbackKey = "__aipbxEvalCb_\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
            var settled = false
            let finish: @convention(block) (JSValue, JSValue) -> Void = { [weak self] val, err in
                guard !settled else { return }
                settled = true
                if let c = self?.context {
                    c.evaluateScript("delete \(callbackKey);")
                }
                if !err.isUndefined && !err.isNull {
                    completion(nil, err.toString())
                } else {
                    completion(val.toObject(), nil)
                }
            }
            ctx.setObject(finish, forKeyedSubscript: callbackKey as NSString)
            let wrapped = """
            (async function() {
            \(body)
            })().then(
                function(res) { if (typeof \(callbackKey) === 'function') \(callbackKey)(res, null); },
                function(err) { if (typeof \(callbackKey) === 'function') \(callbackKey)(null, err && err.message ? err.message : String(err)); }
            );
            """
            ctx.evaluateScript(wrapped, withSourceURL: URL(string: "aipbx-engine://local/async-eval.js"))
        }
    }

    private static func bridgeArgument(_ arg: Any, in ctx: JSContext) -> Any {
        if arg is NSNull {
            return JSValue(nullIn: ctx) as Any
        }
        return arg
    }

    private func bootContext() {
        let maybeVm: JSVirtualMachine? = JSVirtualMachine()
        guard let virtualMachine = maybeVm else {
            AppLogManager.shared.error("SipJsRuntime", "Failed to initialize JSVirtualMachine")
            return
        }
        let maybeCtx: JSContext? = JSContext(virtualMachine: virtualMachine)
        guard let ctx = maybeCtx else {
            AppLogManager.shared.error("SipJsRuntime", "Failed to initialize JavaScriptCore context")
            return
        }
        self.vm = virtualMachine
        self.context = ctx
        self.isStarted = true

        ctx.name = "AiPBX SIP Runtime"
        ctx.exceptionHandler = { _, exc in
            let msg = exc?.toString() ?? "Unknown JS exception"
            AppLogManager.shared.error("SipJsRuntime", "JS exception: \(msg)")
        }

        // Native postMessage bridge: converts JS object to plain Swift Dictionary immediately
        // so Swift never retains a JSValue across threads.
        let postMessageBlock: @convention(block) (JSValue) -> Void = { [weak self] raw in
            guard let self = self else { return }
            guard let dict = raw.toObject() as? [String: Any] else { return }
            self.onMessage?(dict)
        }
        ctx.setObject(postMessageBlock, forKeyedSubscript: "__aipbxNativePostMessage" as NSString)

        // Native timer scheduling primitives (callbacks stay in JS registry -> zero retain cycles).
        let scheduleTimerBlock: @convention(block) (Int, Double, Bool) -> Void = { [weak self] timerId, delayMs, repeats in
            guard let self = self else { return }
            self.scheduleTimer(id: timerId, delayMs: delayMs, repeats: repeats)
        }
        let cancelTimerBlock: @convention(block) (Int) -> Void = { [weak self] timerId in
            guard let self = self else { return }
            self.cancelTimer(id: timerId)
        }
        ctx.setObject(scheduleTimerBlock, forKeyedSubscript: "__aipbxNativeScheduleTimer" as NSString)
        ctx.setObject(cancelTimerBlock, forKeyedSubscript: "__aipbxNativeCancelTimer" as NSString)

        // Install minimal browser globals needed by JsSIP + ios-bridge-shim + aipbx-sip-core.
        ctx.evaluateScript(
            Self.bootstrapScript,
            withSourceURL: URL(string: "aipbx-engine://local/jsc-bootstrap.js")
        )

        // Load engine scripts in the exact same order as phone_engine.html:
        //   1. jssip.min.js
        //   2. ios-bridge-shim.js (installs AndroidBridge, NativeWebSocket, NativeWebRTC)
        //   3. aipbx-sip-core.js (shared with Android)
        let bundle = Bundle(for: SipJsRuntime.self)
        let resources: [(name: String, ext: String)] = [
            ("jssip.min", "js"),
            ("ios-bridge-shim", "js"),
            ("aipbx-sip-core", "js"),
        ]
        for res in resources {
            guard let fileUrl = Bundle.main.url(forResource: res.name, withExtension: res.ext)
                    ?? bundle.url(forResource: res.name, withExtension: res.ext),
                  let source = try? String(contentsOf: fileUrl, encoding: .utf8) else {
                AppLogManager.shared.error("SipJsRuntime", "Missing bundled JS resource: \(res.name).\(res.ext)")
                return
            }
            ctx.evaluateScript(source, withSourceURL: URL(string: "aipbx-engine://local/\(res.name).\(res.ext)"))
        }
        AppLogManager.shared.info("SipJsRuntime", "In-process JavaScriptCore SIP runtime booted")
    }

    private func scheduleTimer(id: Int, delayMs: Double, repeats: Bool) {
        if let existing = timers.removeValue(forKey: id) {
            existing.cancel()
        }
        let clampedMs: Double = repeats ? max(10.0, delayMs.isFinite ? delayMs : 10.0) : max(0.0, delayMs.isFinite ? delayMs : 0.0)
        let intervalNs = Int(min(clampedMs, 86_400_000.0) * 1_000_000.0)
        let timer = DispatchSource.makeTimerSource(queue: jsQueue)
        if repeats {
            timer.schedule(deadline: .now() + .nanoseconds(intervalNs), repeating: .nanoseconds(intervalNs), leeway: .milliseconds(5))
        } else {
            timer.schedule(deadline: .now() + .nanoseconds(intervalNs), repeating: .never, leeway: .milliseconds(5))
        }
        timer.setEventHandler { [weak self] in
            guard let self = self, let ctx = self.context else { return }
            if !repeats {
                if let t = self.timers.removeValue(forKey: id) {
                    t.cancel()
                }
            }
            if let fire = ctx.objectForKeyedSubscript("__aipbxFireTimer"), !fire.isUndefined {
                fire.call(withArguments: [id])
            }
        }
        timers[id] = timer
        timer.resume()
    }

    private func cancelTimer(id: Int) {
        if let existing = timers.removeValue(forKey: id) {
            existing.cancel()
        }
    }

    /// Minimal browser-compatible globals required by `jssip.min.js`, `ios-bridge-shim.js`,
    /// and `aipbx-sip-core.js` inside `JavaScriptCore`.
    private static let bootstrapScript: String = """
    (function(global) {
        global.window = global;
        global.self = global;
        global.globalThis = global;
        global.isSecureContext = true;
        global.__aipbxUseNativeWebSocket = true;
        if (typeof global.performance !== 'object' || !global.performance) {
            global.performance = { now: function() { return Date.now(); } };
        }

        global.location = {
            protocol: 'https:',
            host: 'local',
            hostname: 'local',
            port: '',
            pathname: '/phone_engine.html',
            search: '',
            hash: '',
            origin: 'https://local',
            href: 'https://local/phone_engine.html'
        };

        global.navigator = {
            userAgent: 'Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) AiPBX-JSC/1.0'
        };

        var storageMap = Object.create(null);
        global.localStorage = {
            getItem: function(k) { return Object.prototype.hasOwnProperty.call(storageMap, k) ? storageMap[k] : null; },
            setItem: function(k, v) { storageMap[String(k)] = String(v); },
            removeItem: function(k) { delete storageMap[String(k)]; },
            clear: function() { storageMap = Object.create(null); }
        };

        if (typeof global.DOMException !== 'function') {
            global.DOMException = function DOMException(message, name) {
                var err = new Error(message || '');
                err.name = name || 'Error';
                return err;
            };
        }

        function attachEventTarget(obj) {
            var map = Object.create(null);
            obj.addEventListener = function(type, fn, opts) {
                if (typeof fn !== 'function') return;
                var k = String(type);
                if (!map[k]) map[k] = [];
                for (var i = 0; i < map[k].length; i++) {
                    if (map[k][i].fn === fn) return;
                }
                map[k].push({ fn: fn, once: !!(opts && typeof opts === 'object' && opts.once) });
            };
            obj.removeEventListener = function(type, fn) {
                var list = map[String(type)];
                if (!list) return;
                for (var i = list.length - 1; i >= 0; i--) {
                    if (list[i].fn === fn) list.splice(i, 1);
                }
            };
            obj.dispatchEvent = function(ev) {
                if (!ev || !ev.type) return true;
                var k = String(ev.type);
                var list = map[k];
                if (list && list.length) {
                    var snap = list.slice();
                    for (var i = 0; i < snap.length; i++) {
                        if (snap[i].once) obj.removeEventListener(k, snap[i].fn);
                        try { snap[i].fn.call(obj, ev); } catch (e) {}
                    }
                }
                return true;
            };
            return obj;
        }
        attachEventTarget(global);

        function makeMediaStub(id) {
            return {
                id: id,
                style: {},
                className: '',
                muted: id !== 'remoteAudio',
                volume: 1,
                srcObject: null,
                classList: { add: function() {}, remove: function() {}, toggle: function() {} },
                play: function() { return Promise.resolve(); },
                pause: function() {}
            };
        }
        var domElements = {
            remoteAudio: makeMediaStub('remoteAudio'),
            remoteVideo: makeMediaStub('remoteVideo'),
            localVideo: makeMediaStub('localVideo')
        };

        global.document = attachEventTarget({
            readyState: 'complete',
            documentElement: { style: {} },
            createDocumentFragment: function() { return attachEventTarget({}); },
            getElementById: function(id) { return domElements[String(id)] || null; }
        });

        global.webkit = {
            messageHandlers: {
                iosBridge: {
                    postMessage: function(payload) {
                        if (typeof global.__aipbxNativePostMessage === 'function') {
                            global.__aipbxNativePostMessage(payload);
                        }
                    }
                }
            }
        };

        var logToBridge = function(prefix, args) {
            try {
                var parts = [];
                for (var i = 0; i < args.length; i++) parts.push(String(args[i]));
                global.webkit.messageHandlers.iosBridge.postMessage({
                    action: 'log',
                    message: prefix + parts.join(' ')
                });
            } catch (e) {}
        };
        global.console = {
            log: function() {},
            debug: function() {},
            info: function() {},
            warn: function() { logToBridge('[JSC warn] ', arguments); },
            error: function() { logToBridge('[JSC error] ', arguments); }
        };

        var nextTimerId = 1;
        var timerRegistry = Object.create(null);

        global.__aipbxFireTimer = function(id) {
            var entry = timerRegistry[id];
            if (!entry) return;
            if (!entry.repeats) {
                delete timerRegistry[id];
            }
            try {
                if (typeof entry.fn === 'function') {
                    entry.fn.apply(global, entry.args);
                }
            } catch (e) {
                logToBridge('[JSC timer error] ', [e && e.message ? e.message : String(e)]);
            }
        };

        global.setTimeout = function(fn, delay) {
            var id = nextTimerId++;
            var args = [];
            for (var i = 2; i < arguments.length; i++) args.push(arguments[i]);
            timerRegistry[id] = { fn: fn, args: args, repeats: false };
            global.__aipbxNativeScheduleTimer(id, Number(delay) || 0, false);
            return id;
        };

        global.clearTimeout = function(id) {
            if (id == null) return;
            var num = Number(id);
            delete timerRegistry[num];
            global.__aipbxNativeCancelTimer(num);
        };

        global.setInterval = function(fn, delay) {
            var id = nextTimerId++;
            var args = [];
            for (var i = 2; i < arguments.length; i++) args.push(arguments[i]);
            timerRegistry[id] = { fn: fn, args: args, repeats: true };
            global.__aipbxNativeScheduleTimer(id, Number(delay) || 10, true);
            return id;
        };

        global.clearInterval = function(id) {
            global.clearTimeout(id);
        };
    })(typeof globalThis !== 'undefined' ? globalThis : this);
    """
}
