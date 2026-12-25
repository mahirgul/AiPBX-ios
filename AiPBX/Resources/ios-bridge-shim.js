/*
 * iOS WKWebView bridge shim exposing the exact window.AndroidBridge interface
 * expected by the shared aipbx-sip-core.js without requiring 'unsafe-inline' scripts.
 */
(function() {
    if (window.AndroidBridge) return;
    if (!window.webkit || !window.webkit.messageHandlers || !window.webkit.messageHandlers.iosBridge) return;

    function post(payload) {
        try {
            window.webkit.messageHandlers.iosBridge.postMessage(payload);
        } catch (e) {}
    }

    function str(val) {
        return val == null ? '' : String(val);
    }

    window.AndroidBridge = {
        log: function(msg) { post({ action: 'log', message: str(msg) }); },
        onEngineReady: function() { post({ action: 'onEngineReady' }); },
        onStatusChanged: function(s) { post({ action: 'onStatusChanged', status: str(s) }); },
        onStatusQueryResponse: function(isReg, isConn) { post({ action: 'onStatusQueryResponse', isRegistered: !!isReg, isConnected: !!isConn }); },
        onAuthFailed: function(code, cause) { post({ action: 'onAuthFailed', code: Number(code) || 0, cause: str(cause) }); },
        onIncomingCall: function(name, num) { post({ action: 'onIncomingCall', name: str(name), number: str(num) }); },
        setIncomingVideo: function(v) { post({ action: 'setIncomingVideo', hasVideo: !!v }); },
        onVideoActive: function(active) { post({ action: 'onVideoActive', active: !!active }); },
        onCameraUnavailable: function() { post({ action: 'onCameraUnavailable' }); },
        onCallProgress: function() { post({ action: 'onCallProgress' }); },
        onProgressWithRingback: function(localTone) { post({ action: 'onProgressWithRingback', localTone: !!localTone }); },
        onCallConfirmed: function() { post({ action: 'onCallConfirmed' }); },
        onCallEnded: function(cause) { post({ action: 'onCallEnded', cause: str(cause) }); },
        onRemoteAudioPlaying: function() { post({ action: 'onRemoteAudioPlaying' }); },
        onHoldStateChanged: function(held) { post({ action: 'onHoldStateChanged', held: !!held }); },
        onTransferState: function(state, detail) { post({ action: 'onTransferState', state: str(state), detail: str(detail) }); },
        onConsultStateChanged: function(state, detail) { post({ action: 'onConsultStateChanged', state: str(state), detail: str(detail) }); }
    };
})();
