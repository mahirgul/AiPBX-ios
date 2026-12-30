import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import { fileURLToPath } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const REPO_ROOT = path.resolve(HERE, '../..');
const SHIM_SRC = fs.readFileSync(path.join(REPO_ROOT, 'AiPBX/Resources/ios-bridge-shim.js'), 'utf8');
const JSSIP_SRC = fs.readFileSync(path.join(REPO_ROOT, 'AiPBX/Resources/jssip.min.js'), 'utf8');
const SIP_CORE_SRC = fs.readFileSync(path.join(REPO_ROOT, 'AiPBX/Resources/aipbx-sip-core.js'), 'utf8');
const plain = (v) => JSON.parse(JSON.stringify(v));

function createHarness() {
    const posted = [];
    let domPlayCalls = 0;
    const makeMediaEl = (id) => {
        const el = {
            id,
            style: {},
            className: '',
            muted: false,
            volume: 1,
            play() { domPlayCalls++; throw new Error('WKWebView native HTMLMediaElement.play should never be called'); },
            pause() {},
        };
        // Simulate WebKit rejecting non-WebKit MediaStream on prototype srcObject setter
        Object.defineProperty(el, '__protoSrc', { value: null, writable: true });
        return el;
    };
    const elements = {
        remoteAudio: makeMediaEl('remoteAudio'),
        remoteVideo: makeMediaEl('remoteVideo'),
        localVideo: makeMediaEl('localVideo'),
    };

    const windowObj = {
        webkit: {
            messageHandlers: {
                iosBridge: {
                    postMessage(msg) {
                        posted.push(msg);
                    }
                }
            }
        },
        isSecureContext: true,
        location: { href: 'aipbx-engine://local/phone_engine.html' },
    };

    const sandbox = {
        window: windowObj,
        navigator: {
            mediaDevices: {
                getUserMedia() {
                    throw new Error('WKWebView native getUserMedia should never be called');
                }
            }
        },
        document: {
            getElementById: (id) => elements[id] || null,
        },
        console,
        setTimeout,
        clearTimeout,
        Promise,
        Object,
        Array,
        Error,
        Number,
        String,
        Boolean,
        Math,
    };
    windowObj.navigator = sandbox.navigator;
    windowObj.document = sandbox.document;

    vm.createContext(sandbox);
    vm.runInContext(SHIM_SRC, sandbox, { filename: 'ios-bridge-shim.js' });

    return { sandbox, window: windowObj, posted, elements, getDomPlayCalls: () => domPlayCalls };
}

test('ios-bridge-shim installs AndroidBridge and native WebRTC globals', () => {
    const { window, posted } = createHarness();
    assert.equal(window.__aipbxNativeWebRtc, true);
    assert.equal(typeof window.AndroidBridge.onEngineReady, 'function');
    assert.equal(typeof window.RTCPeerConnection, 'function');
    assert.equal(typeof window.RTCSessionDescription, 'function');
    assert.equal(typeof window.RTCIceCandidate, 'function');
    assert.equal(typeof window.RTCPeerConnectionIceEvent, 'function');
    assert.equal(typeof window.MediaStream, 'function');
    assert.equal(typeof window.navigator.mediaDevices.getUserMedia, 'function');

    window.AndroidBridge.onStatusChanged('CONNECTED');
    assert.ok(posted.some(m => m.action === 'onStatusChanged' && m.status === 'CONNECTED'));
    assert.ok(posted.some(m => m.action === 'log' && /gumHooked=true/.test(m.message)));
});

test('ios-bridge-shim hooks MediaDevices.prototype.getUserMedia even when navigator.mediaDevices returns fresh wrappers', async () => {
    const posted = [];
    function FakeMediaDevices() {}
    FakeMediaDevices.prototype.getUserMedia = function() {
        throw new Error('WKWebView native MediaDevices.prototype.getUserMedia should never be called');
    };
    function FakeNavigator() {}
    Object.defineProperty(FakeNavigator.prototype, 'mediaDevices', {
        // Simulate WebKit returning a new non-extensible JS wrapper on each property access
        get() { return Object.preventExtensions(new FakeMediaDevices()); },
        configurable: true,
    });
    const nav = new FakeNavigator();
    const sandbox = {
        webkit: { messageHandlers: { iosBridge: { postMessage: (m) => posted.push(m) } } },
        MediaDevices: FakeMediaDevices,
        Navigator: FakeNavigator,
        navigator: nav,
        document: { getElementById: () => null },
        console,
        setTimeout,
        clearTimeout,
        Promise,
        Object,
        Array,
        Error,
        Number,
        String,
        Boolean,
        Math,
    };
    sandbox.window = sandbox;
    vm.createContext(sandbox);
    vm.runInContext(SHIM_SRC, sandbox, { filename: 'ios-bridge-shim.js' });

    assert.equal(nav.mediaDevices.getUserMedia, sandbox.__aipbxNativeGetUserMedia);
    const p = nav.mediaDevices.getUserMedia({ audio: true, video: false });
    const req = posted.find(m => m.action === 'rtc_getUserMedia');
    assert.ok(req, 'Expected rtc_getUserMedia message even with fresh non-extensible MediaDevices wrapper');
    sandbox.__aipbxRtcResolve(req.reqId, {
        streamId: 'ms_proto_1',
        tracks: [{ id: 'aud_proto_1', kind: 'audio', enabled: true, readyState: 'live', muted: false, settings: {} }],
    }, null, null);
    const stream = await p;
    assert.equal(stream.getAudioTracks()[0].id, 'aud_proto_1');
});

test('getUserMedia resolves native MediaStream and forwards track mute/stop', async () => {
    const { window, posted } = createHarness();
    const gumPromise = window.navigator.mediaDevices.getUserMedia({ audio: true, video: false });

    const req = posted.find(m => m.action === 'rtc_getUserMedia');
    assert.ok(req);
    assert.equal(req.audio, true);
    assert.equal(req.video, false);

    window.__aipbxRtcResolve(req.reqId, {
        streamId: 'ms_native_1',
        tracks: [{ id: 'aud_1', kind: 'audio', enabled: true, readyState: 'live', muted: false, settings: {} }],
    }, null, null);

    const stream = await gumPromise;
    assert.equal(stream.id, 'ms_native_1');
    assert.equal(stream.getAudioTracks().length, 1);
    const track = stream.getAudioTracks()[0];
    assert.equal(track.id, 'aud_1');
    assert.equal(track.enabled, true);

    track.enabled = false;
    assert.ok(posted.some(m => m.action === 'rtc_trackSetEnabled' && m.trackId === 'aud_1' && m.enabled === false));

    track.stop();
    assert.equal(track.readyState, 'ended');
    assert.ok(posted.some(m => m.action === 'rtc_trackStop' && m.trackId === 'aud_1'));
});

test('RTCPeerConnection addStream, offer, setLocalDescription, ICE candidates & gathering complete', async () => {
    const { window, posted } = createHarness();

    const pc = new window.RTCPeerConnection({
        iceServers: [{ urls: ['turn:turn.example.com:3478'], username: 'u', credential: 'p' }]
    });
    const createMsg = posted.find(m => m.action === 'rtc_pcCreate');
    assert.ok(createMsg);
    const pcId = createMsg.pcId;
    assert.equal(createMsg.iceServers[0].urls[0], 'turn:turn.example.com:3478');

    // Acquire local audio track and attach via JsSIP-style addStream()
    const gumP = window.navigator.mediaDevices.getUserMedia({ audio: true, video: false });
    const gumReq = posted.find(m => m.action === 'rtc_getUserMedia');
    window.__aipbxRtcResolve(gumReq.reqId, {
        streamId: 'ms_local',
        tracks: [{ id: 'aud_local', kind: 'audio', enabled: true, readyState: 'live', muted: false, settings: {} }],
    }, null, null);
    const localStream = await gumP;

    pc.addStream(localStream);
    assert.equal(pc.getLocalStreams().length, 1);
    assert.equal(pc.getSenders().length, 1);
    const addTrackMsg = posted.find(m => m.action === 'rtc_pcAddTrack');
    assert.equal(addTrackMsg.pcId, pcId);
    assert.equal(addTrackMsg.trackId, 'aud_local');

    // createOffer
    const offerP = pc.createOffer({ iceRestart: true });
    const offerReq = posted.find(m => m.action === 'rtc_pcCreateOffer');
    assert.equal(offerReq.options.iceRestart, true);
    window.__aipbxRtcResolve(offerReq.reqId, { type: 'offer', sdp: 'v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n' }, null, null);
    const offer = await offerP;
    assert.equal(offer.type, 'offer');

    // setLocalDescription
    const sldP = pc.setLocalDescription(offer);
    const sldReq = posted.find(m => m.action === 'rtc_pcSetLocalDescription');
    window.__aipbxRtcResolve(sldReq.reqId, {
        localDescription: { type: 'offer', sdp: offer.sdp },
        signalingState: 'have-local-offer',
        iceGatheringState: 'gathering',
    }, null, null);
    await sldP;
    assert.equal(pc.signalingState, 'have-local-offer');
    assert.equal(pc.iceGatheringState, 'gathering');

    // Listen for candidates including end-of-candidates null
    const seenCandidates = [];
    pc.addEventListener('icecandidate', (e) => {
        seenCandidates.push(e.candidate);
    });

    const sdpWithRelay = offer.sdp + 'a=candidate:1 1 udp 16777215 1.2.3.4 50000 typ relay raddr 0.0.0.0 rport 0\r\n';
    window.__aipbxRtcEvent({
        event: 'icecandidate',
        pcId,
        candidate: {
            candidate: 'candidate:1 1 udp 16777215 1.2.3.4 50000 typ relay raddr 0.0.0.0 rport 0',
            sdpMid: '0',
            sdpMLineIndex: 0,
        },
        localDescription: { type: 'offer', sdp: sdpWithRelay },
    });

    assert.equal(seenCandidates.length, 1);
    assert.equal(seenCandidates[0].type, 'relay');
    assert.equal(seenCandidates[0].protocol, 'udp');
    assert.match(pc.localDescription.sdp, /typ relay/);

    // Complete gathering emits candidate: null exactly once
    window.__aipbxRtcEvent({
        event: 'icegatheringstatechange',
        pcId,
        state: 'complete',
        localDescription: { type: 'offer', sdp: sdpWithRelay },
    });
    assert.equal(pc.iceGatheringState, 'complete');
    assert.equal(seenCandidates.length, 2);
    assert.equal(seenCandidates[1], null);

    pc.close();
    assert.equal(pc.signalingState, 'closed');
    assert.ok(posted.some(m => m.action === 'rtc_pcClose' && m.pcId === pcId));
});

test('remote audio and video tracks dispatch track/unmute events and stubbed DOM elements never touch WebKit play()', async () => {
    const { window, posted, elements, getDomPlayCalls } = createHarness();
    const pc = new window.RTCPeerConnection({});
    const pcId = posted.find(m => m.action === 'rtc_pcCreate').pcId;

    const received = [];
    pc.addEventListener('track', (ev) => received.push(ev));

    window.__aipbxRtcEvent({
        event: 'track',
        pcId,
        track: { id: 'rem_aud_1', kind: 'audio', enabled: true, muted: false, readyState: 'live' },
        streamIds: ['rem_stream'],
    });
    assert.equal(received.length, 1);
    assert.equal(received[0].track.kind, 'audio');
    assert.equal(pc.getReceivers().length, 1);

    // Binding remote audio to #remoteAudio resolves cleanly without hitting WebKit HTMLMediaElement
    elements.remoteAudio.srcObject = received[0].streams[0];
    await elements.remoteAudio.play();
    assert.equal(getDomPlayCalls(), 0);
    assert.equal(elements.remoteAudio.srcObject.getAudioTracks()[0].id, 'rem_aud_1');

    // Remote video track starts muted and fires unmute on first decoded frame
    window.__aipbxRtcEvent({
        event: 'track',
        pcId,
        track: { id: 'rem_vid_1', kind: 'video', enabled: true, muted: true, readyState: 'live' },
        streamIds: ['rem_stream'],
    });
    assert.equal(received.length, 2);
    const vTrack = received[1].track;
    assert.equal(vTrack.muted, true);
    let unmuted = false;
    vTrack.addEventListener('unmute', () => { unmuted = true; }, { once: true });

    window.__aipbxRtcEvent({ event: 'trackUnmuted', pcId, trackId: 'rem_vid_1' });
    assert.equal(vTrack.muted, false);
    assert.equal(unmuted, true);
});

test('phone_engine.html load order (jssip -> ios-bridge-shim -> aipbx-sip-core) keeps native RTCPeerConnection and capIceGathering intact', async () => {
    const posted = [];
    const elements = {
        remoteAudio: { id: 'remoteAudio', style: {}, className: '', play() { throw new Error('native play'); }, pause() {} },
        remoteVideo: { id: 'remoteVideo', style: {}, className: '', play() { throw new Error('native play'); }, pause() {} },
        localVideo: { id: 'localVideo', style: {}, className: '', play() { throw new Error('native play'); }, pause() {} },
    };
    const sandbox = {
        webkit: { messageHandlers: { iosBridge: { postMessage: (m) => posted.push(m) } } },
        isSecureContext: true,
        location: { href: 'aipbx-engine://local/phone_engine.html' },
        addEventListener() {},
        WebSocket: function FakeWs() {},
        navigator: {
            userAgent: 'Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148',
            mediaDevices: { getUserMedia() { throw new Error('native gUM'); } },
        },
        document: {
            readyState: 'complete',
            getElementById: (id) => elements[id] || null,
            createDocumentFragment: () => ({ addEventListener() {}, removeEventListener() {}, dispatchEvent() {} }),
        },
        console,
        setTimeout,
        clearTimeout,
        setInterval,
        clearInterval,
        Promise,
        Object,
        Array,
        Error,
        Number,
        String,
        Boolean,
        Math,
        Date,
        RegExp,
        WeakSet,
        Uint8Array,
    };
    sandbox.window = sandbox;
    sandbox.self = sandbox;
    sandbox.RTCPeerConnection = function WebKitFakePC() {};
    sandbox.RTCPeerConnection.prototype = {};
    sandbox.RTCTrackEvent = function WebKitFakeTrackEvent() {};
    sandbox.RTCTrackEvent.prototype = { receiver: null, transceiver: null };

    vm.createContext(sandbox);
    vm.runInContext(JSSIP_SRC, sandbox, { filename: 'jssip.min.js' });
    vm.runInContext(SHIM_SRC, sandbox, { filename: 'ios-bridge-shim.js' });
    vm.runInContext(SIP_CORE_SRC, sandbox, { filename: 'aipbx-sip-core.js' });

    assert.equal(sandbox.__aipbxNativeWebRtc, true);
    const pc = new sandbox.RTCPeerConnection({});
    assert.ok(posted.some(m => m.action === 'rtc_pcCreate'));

    // Verify capIceGathering attaches and dispatches synthetic end-of-candidates using NativeRTCPeerConnectionIceEvent
    sandbox.capIceGathering(pc);
    let endCandFired = false;
    pc.addEventListener('icecandidate', (e) => {
        if (e.candidate === null) endCandFired = true;
    });
    const pcId = posted.find(m => m.action === 'rtc_pcCreate').pcId;
    sandbox.__aipbxRtcEvent({
        event: 'icecandidate',
        pcId,
        candidate: { candidate: 'candidate:1 1 udp 16777215 1.2.3.4 50000 typ relay raddr 0.0.0.0 rport 0', sdpMid: '0', sdpMLineIndex: 0 },
        localDescription: { type: 'offer', sdp: 'v=0\r\na=candidate:1 1 udp 16777215 1.2.3.4 50000 typ relay raddr 0.0.0.0 rport 0\r\n' },
    });
    await new Promise(r => setTimeout(r, 380));
    assert.equal(endCandFired, true);
    pc.close();
});

test('NativeWebSocket proxy enforces wss://, forwards open/send/message/close and drives full headless JsSIP REGISTER + forceReconnect', async () => {
    const SWIFT_SRC = fs.readFileSync(path.join(REPO_ROOT, 'AiPBX/Services/SipJsRuntime.swift'), 'utf8');
    const m = SWIFT_SRC.match(/private static let bootstrapScript: String = """\n([\s\S]*?)\n    """/);
    assert.ok(m, 'Expected bootstrapScript in SipJsRuntime.swift');
    // Un-indent 4 leading spaces matching Swift multiline string literal indentation
    const bootstrapJs = m[1].replace(/^    /gm, '');

    const posted = [];
    const timerHandles = new Map();
    const sandbox = {
        __aipbxNativePostMessage(msg) {
            posted.push(plain(msg));
        },
        __aipbxNativeScheduleTimer(id, delayMs, repeats) {
            if (repeats) {
                const h = setInterval(() => sandbox.__aipbxFireTimer(id), Math.max(10, delayMs));
                timerHandles.set(id, { h, repeats: true });
            } else {
                const h = setTimeout(() => {
                    timerHandles.delete(id);
                    sandbox.__aipbxFireTimer(id);
                }, Math.max(0, delayMs));
                timerHandles.set(id, { h, repeats: false });
            }
        },
        __aipbxNativeCancelTimer(id) {
            const e = timerHandles.get(id);
            if (!e) return;
            timerHandles.delete(id);
            if (e.repeats) clearInterval(e.h); else clearTimeout(e.h);
        },
    };

    try {
        vm.createContext(sandbox);
        vm.runInContext(bootstrapJs, sandbox, { filename: 'jsc-bootstrap.js' });
        vm.runInContext(JSSIP_SRC, sandbox, { filename: 'jssip.min.js' });
        vm.runInContext(SHIM_SRC, sandbox, { filename: 'ios-bridge-shim.js' });
        vm.runInContext(SIP_CORE_SRC, sandbox, { filename: 'aipbx-sip-core.js' });

        await new Promise(r => setTimeout(r, 80));
        assert.ok(posted.some(x => x.action === 'onEngineReady'), 'Headless JSC runtime must emit onEngineReady');
        assert.equal(sandbox.__aipbxNativeWebSocket, true);
        assert.equal(sandbox.__aipbxNativeWebRtc, true);

        // Non-wss:// URL must be rejected immediately
        assert.throws(() => new sandbox.WebSocket('ws://sip.example.com/ws', 'sip'), /wss:\/\//);

        // Start JsSIP UA via initUA
        sandbox.initUA('wss://sip.aipbx.bid/ws', '973047-mob-webrtc', 'secret', 'sip.aipbx.bid', 'Mahir', [], '', '', true);
        const wsOpen1 = posted.find(x => x.action === 'ws_open');
        assert.ok(wsOpen1, 'JsSIP must open NativeWebSocket');
        assert.equal(wsOpen1.url, 'wss://sip.aipbx.bid/ws');
        assert.deepEqual(wsOpen1.protocols, ['sip']);

        // Simulate native URLSessionWebSocketTask didOpenWithProtocol("sip")
        sandbox.__aipbxWsEvent({ socketId: wsOpen1.socketId, event: 'open', protocol: 'sip' });
        const wsSend1 = posted.find(x => x.action === 'ws_send' && x.socketId === wsOpen1.socketId);
        assert.ok(wsSend1, 'JsSIP must send REGISTER over NativeWebSocket');
        assert.match(wsSend1.data, /^REGISTER sip:sip\.aipbx\.bid SIP\/2\.0\r\n/);

        // Reply with 200 OK to complete registration
        const via = wsSend1.data.match(/^Via: .+/m)[0];
        const from = wsSend1.data.match(/^From: .+/m)[0];
        const to = wsSend1.data.match(/^To: .+/m)[0];
        const callId = wsSend1.data.match(/^Call-ID: .+/m)[0];
        const cseq = wsSend1.data.match(/^CSeq: .+/m)[0];
        const okResp = [
            'SIP/2.0 200 OK',
            via,
            from,
            `${to};tag=srv1`,
            callId,
            cseq,
            'Contact: <sip:973047-mob-webrtc@192.0.2.1;transport=ws>;expires=300',
            'Content-Length: 0',
            '',
            '',
        ].join('\r\n');
        sandbox.__aipbxWsEvent({ socketId: wsOpen1.socketId, event: 'message', data: okResp });
        assert.ok(
            posted.some(x => x.action === 'onStatusChanged' && x.status === 'CONNECTED'),
            'JsSIP must reach CONNECTED status after 200 OK over NativeWebSocket'
        );

        // Now trigger VoIP push forceReconnect=true — must immediately stop old UA and open fresh ws_2
        const beforeForce = posted.length;
        sandbox.initUA('wss://sip.aipbx.bid/ws', '973047-mob-webrtc', 'secret', 'sip.aipbx.bid', 'Mahir', [], '', '', true);
        const afterForce = posted.slice(beforeForce);
        const wsOpen2 = afterForce.find(x => x.action === 'ws_open');
        assert.ok(wsOpen2, 'forceReconnect must immediately open a fresh second NativeWebSocket');
        assert.notEqual(wsOpen2.socketId, wsOpen1.socketId);

        // Simulate stale ws_1 failing on write (background socket abort) and fresh ws_2 opening + registering
        sandbox.__aipbxWsEvent({ socketId: wsOpen1.socketId, event: 'close', code: 1006, reason: 'Software caused connection abort', wasClean: false });
        sandbox.__aipbxWsEvent({ socketId: wsOpen2.socketId, event: 'open', protocol: 'sip' });
        const wsSend2 = posted.find(x => x.action === 'ws_send' && x.socketId === wsOpen2.socketId);
        assert.ok(wsSend2, 'Fresh NativeWebSocket must send REGISTER immediately');
        assert.match(wsSend2.data, /^REGISTER sip:sip\.aipbx\.bid SIP\/2\.0\r\n/);

        // Explicit ws.close() must forward ws_close with code & reason
        const rawWs = new sandbox.WebSocket('wss://sip.aipbx.bid/ws', ['sip']);
        const rawOpen = posted.filter(x => x.action === 'ws_open').pop();
        rawWs.close(1000, 'done');
        assert.ok(
            posted.some(x => x.action === 'ws_close' && x.socketId === rawOpen.socketId && x.code === 1000 && x.reason === 'done'),
            'WebSocket.close() must forward ws_close to NativeWebSocketBridge'
        );

        sandbox.destroyUA();
    } finally {
        for (const e of timerHandles.values()) {
            if (e.repeats) clearInterval(e.h); else clearTimeout(e.h);
        }
        timerHandles.clear();
    }
});
