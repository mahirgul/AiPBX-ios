/*
 * iOS JavaScriptCore / WebView bridge shim:
 *   1. Exposes window.AndroidBridge expected by shared aipbx-sip-core.js.
 *   2. When window.__aipbxUseNativeWebSocket is set (in-process JavaScriptCore runtime),
 *      exposes W3C window.WebSocket backed by NativeWebSocketBridge.swift (URLSessionWebSocketTask).
 *   3. Replaces browser WebRTC globals with a native-backed W3C RTCPeerConnection /
 *      MediaStream / getUserMedia proxy routed to NativeWebRtcBridge.swift
 *      (WebRTC.xcframework + CallKit RTCAudioSession).
 */
(function() {
    if (!window.webkit || !window.webkit.messageHandlers || !window.webkit.messageHandlers.iosBridge) return;

    function post(payload) {
        try {
            window.webkit.messageHandlers.iosBridge.postMessage(payload);
        } catch (e) {}
    }

    function str(val) {
        return val == null ? '' : String(val);
    }

    function createEventTargetMixin(target) {
        var listeners = Object.create(null);
        target.addEventListener = function(type, fn, opts) {
            if (typeof fn !== 'function') return;
            var key = String(type);
            if (!listeners[key]) listeners[key] = [];
            var list = listeners[key];
            for (var i = 0; i < list.length; i++) {
                if (list[i].fn === fn) return;
            }
            var once = !!(opts && typeof opts === 'object' && opts.once);
            list.push({ fn: fn, once: once });
        };
        target.removeEventListener = function(type, fn) {
            var list = listeners[String(type)];
            if (!list) return;
            for (var i = list.length - 1; i >= 0; i--) {
                if (list[i].fn === fn) list.splice(i, 1);
            }
        };
        target.dispatchEvent = function(event) {
            if (!event || !event.type) return true;
            var key = String(event.type);
            var onHandler = target['on' + key];
            if (typeof onHandler === 'function') {
                try { onHandler.call(target, event); } catch (e) {}
            }
            var list = listeners[key];
            if (list && list.length > 0) {
                var snapshot = list.slice();
                for (var i = 0; i < snapshot.length; i++) {
                    var item = snapshot[i];
                    if (item.once) {
                        target.removeEventListener(key, item.fn);
                    }
                    try { item.fn.call(target, event); } catch (e) {}
                }
            }
            return true;
        };
    }

    if (!window.AndroidBridge) {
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
    }

    // ---- Native WebSocket Proxy (runs SIP wss:// in Main App URLSessionWebSocketTask) ----
    if (window.__aipbxUseNativeWebSocket && !window.__aipbxNativeWebSocket) {
        window.__aipbxNativeWebSocket = true;
        var nextWsId = 1;
        var activeSockets = Object.create(null);

        function NativeWebSocket(url, protocols) {
            createEventTargetMixin(this);
            var cleanUrl = str(url).trim();
            if (!/^wss:\/\//i.test(cleanUrl)) {
                throw new Error('NativeWebSocket only permits wss:// URLs');
            }
            var protoList = [];
            if (typeof protocols === 'string' && protocols.trim()) {
                protoList = [protocols.trim()];
            } else if (Array.isArray(protocols)) {
                for (var i = 0; i < protocols.length; i++) {
                    var p = str(protocols[i]).trim();
                    if (p) protoList.push(p);
                }
            }
            this._wsId = 'ws_' + (nextWsId++);
            this.url = cleanUrl;
            this.protocol = '';
            this.extensions = '';
            this.bufferedAmount = 0;
            this.binaryType = 'arraybuffer';
            this.readyState = 0; // CONNECTING
            this.onopen = null;
            this.onmessage = null;
            this.onerror = null;
            this.onclose = null;

            activeSockets[this._wsId] = this;
            post({
                action: 'ws_open',
                socketId: this._wsId,
                url: cleanUrl,
                protocols: protoList
            });
        }

        NativeWebSocket.CONNECTING = 0;
        NativeWebSocket.OPEN = 1;
        NativeWebSocket.CLOSING = 2;
        NativeWebSocket.CLOSED = 3;
        NativeWebSocket.prototype.CONNECTING = 0;
        NativeWebSocket.prototype.OPEN = 1;
        NativeWebSocket.prototype.CLOSING = 2;
        NativeWebSocket.prototype.CLOSED = 3;

        NativeWebSocket.prototype.send = function(data) {
            if (this.readyState !== 1) {
                throw new Error('WebSocket is not open (readyState=' + this.readyState + ')');
            }
            post({
                action: 'ws_send',
                socketId: this._wsId,
                data: str(data)
            });
        };

        NativeWebSocket.prototype.close = function(code, reason) {
            if (this.readyState === 2 || this.readyState === 3) return;
            this.readyState = 2; // CLOSING
            post({
                action: 'ws_close',
                socketId: this._wsId,
                code: (code == null ? 1000 : Number(code) || 1000),
                reason: str(reason)
            });
        };

        window.__aipbxWsEvent = function(evt) {
            if (!evt || !evt.socketId) return;
            var ws = activeSockets[evt.socketId];
            if (!ws) return;

            switch (evt.event) {
                case 'open':
                    if (ws.readyState !== 0) return;
                    ws.readyState = 1;
                    if (evt.protocol) ws.protocol = str(evt.protocol);
                    ws.dispatchEvent({ type: 'open', target: ws });
                    break;

                case 'message':
                    if (ws.readyState !== 1) return;
                    ws.dispatchEvent({
                        type: 'message',
                        target: ws,
                        data: evt.data != null ? String(evt.data) : ''
                    });
                    break;

                case 'error':
                    if (ws.readyState === 3) return;
                    ws.dispatchEvent({
                        type: 'error',
                        target: ws,
                        message: str(evt.message)
                    });
                    break;

                case 'close':
                    delete activeSockets[evt.socketId];
                    if (ws.readyState === 3) return;
                    ws.readyState = 3;
                    ws.dispatchEvent({
                        type: 'close',
                        target: ws,
                        code: Number(evt.code) || 1006,
                        reason: str(evt.reason),
                        wasClean: !!evt.wasClean
                    });
                    break;
            }
        };

        window.WebSocket = NativeWebSocket;
    }

    // ---- Native WebRTC Proxy (runs WebRTC audio/video in Main App process) ----
    if (window.__aipbxNativeWebRtc) return;
    window.__aipbxNativeWebRtc = true;

    var nextReqId = 1;
    var nextPcId = 1;
    var nextSenderId = 1;
    var pendingReqs = Object.create(null);
    var activePcs = Object.create(null);

    function sendRtcRequest(action, payload) {
        return new Promise(function(resolve, reject) {
            var reqId = nextReqId++;
            pendingReqs[reqId] = { resolve: resolve, reject: reject };
            var msg = { action: action, reqId: reqId };
            if (payload) {
                var keys = Object.keys(payload);
                for (var i = 0; i < keys.length; i++) {
                    msg[keys[i]] = payload[keys[i]];
                }
            }
            post(msg);
        });
    }

    window.__aipbxRtcResolve = function(reqId, result, errorMessage, errorName) {
        var entry = pendingReqs[reqId];
        if (!entry) return;
        delete pendingReqs[reqId];
        if (errorMessage != null && errorMessage !== '') {
            var err = new Error(String(errorMessage));
            err.name = errorName ? String(errorName) : 'OperationError';
            entry.reject(err);
        } else {
            entry.resolve(result);
        }
    };

    function NativeRTCSessionDescription(init) {
        var src = init || {};
        this.type = src.type ? String(src.type) : '';
        this.sdp = src.sdp != null ? String(src.sdp) : '';
    }
    NativeRTCSessionDescription.prototype.toJSON = function() {
        return { type: this.type, sdp: this.sdp };
    };

    function NativeRTCIceCandidate(init) {
        var src = init || {};
        this.candidate = src.candidate != null ? String(src.candidate) : '';
        this.sdpMid = src.sdpMid != null ? String(src.sdpMid) : null;
        this.sdpMLineIndex = src.sdpMLineIndex != null ? Number(src.sdpMLineIndex) : 0;
        var typeMatch = this.candidate.match(/\btyp\s+(\S+)/);
        var protoMatch = this.candidate.match(/^candidate:\S+\s+\d+\s+(\S+)/);
        this.type = typeMatch ? typeMatch[1] : null;
        this.protocol = protoMatch ? protoMatch[1].toLowerCase() : null;
    }
    NativeRTCIceCandidate.prototype.toJSON = function() {
        return {
            candidate: this.candidate,
            sdpMid: this.sdpMid,
            sdpMLineIndex: this.sdpMLineIndex
        };
    };

    function NativeRTCPeerConnectionIceEvent(type, init) {
        this.type = String(type || 'icecandidate');
        var rawCand = init && init.candidate !== undefined ? init.candidate : null;
        this.candidate = rawCand ? (rawCand instanceof NativeRTCIceCandidate ? rawCand : new NativeRTCIceCandidate(rawCand)) : null;
    }

    function NativeMediaStreamTrack(info) {
        createEventTargetMixin(this);
        this.id = str(info.id);
        this.kind = str(info.kind || 'audio');
        this.readyState = str(info.readyState || 'live');
        this.muted = !!info.muted;
        this._enabled = info.enabled !== false;
        this._isRemote = !!info.isRemote;
        this._settings = info.settings && typeof info.settings === 'object' ? info.settings : {};

        Object.defineProperty(this, 'enabled', {
            enumerable: true,
            configurable: true,
            get: function() { return this._enabled; },
            set: function(val) {
                var next = !!val;
                if (this._enabled === next) return;
                this._enabled = next;
                if (!this._isRemote) {
                    post({ action: 'rtc_trackSetEnabled', trackId: this.id, enabled: next });
                }
            }
        });
    }
    NativeMediaStreamTrack.prototype.getSettings = function() {
        return Object.assign({}, this._settings);
    };
    NativeMediaStreamTrack.prototype.stop = function() {
        if (this.readyState === 'ended') return;
        this.readyState = 'ended';
        this._enabled = false;
        if (!this._isRemote) {
            post({ action: 'rtc_trackStop', trackId: this.id });
        }
    };

    function NativeMediaStream(tracksOrStream, explicitId) {
        this.id = explicitId ? String(explicitId) : ('ms_' + Math.random().toString(36).slice(2, 10));
        this._tracks = [];
        if (Array.isArray(tracksOrStream)) {
            this._tracks = tracksOrStream.filter(Boolean);
        } else if (tracksOrStream && typeof tracksOrStream.getTracks === 'function') {
            this._tracks = tracksOrStream.getTracks().slice();
        }
    }
    NativeMediaStream.prototype.getTracks = function() {
        return this._tracks.slice();
    };
    NativeMediaStream.prototype.getAudioTracks = function() {
        return this._tracks.filter(function(t) { return t && t.kind === 'audio'; });
    };
    NativeMediaStream.prototype.getVideoTracks = function() {
        return this._tracks.filter(function(t) { return t && t.kind === 'video'; });
    };
    NativeMediaStream.prototype.addTrack = function(track) {
        if (track && this._tracks.indexOf(track) === -1) this._tracks.push(track);
    };
    NativeMediaStream.prototype.removeTrack = function(track) {
        var idx = this._tracks.indexOf(track);
        if (idx !== -1) this._tracks.splice(idx, 1);
    };
    NativeMediaStream.prototype.clone = function() {
        return new NativeMediaStream(this._tracks.slice());
    };

    function NativeRTCRtpSender(pcId, senderId, track) {
        var self = this;
        this._pcId = pcId;
        this._senderId = senderId;
        this.track = track || null;
        this.dtmf = {
            insertDTMF: function(tones, duration, interToneGap) {
                post({
                    action: 'rtc_dtmfInsert',
                    pcId: pcId,
                    senderId: senderId,
                    tones: str(tones),
                    duration: Number(duration) || 100,
                    interToneGap: Number(interToneGap) || 70
                });
            }
        };
        this.replaceTrack = function(newTrack) {
            var newTrackId = newTrack ? str(newTrack.id) : null;
            return sendRtcRequest('rtc_pcReplaceTrack', {
                pcId: pcId,
                senderId: senderId,
                newTrackId: newTrackId
            }).then(function() {
                self.track = newTrack || null;
            });
        };
    }

    function NativeRTCRtpReceiver(track) {
        this.track = track;
    }

    function normalizeIceServersConfig(pcConfig) {
        var list = (pcConfig && Array.isArray(pcConfig.iceServers)) ? pcConfig.iceServers : [];
        var out = [];
        for (var i = 0; i < list.length; i++) {
            var item = list[i];
            if (!item) continue;
            var urls = [];
            if (Array.isArray(item.urls)) {
                for (var j = 0; j < item.urls.length; j++) {
                    if (item.urls[j]) urls.push(String(item.urls[j]));
                }
            } else if (typeof item.urls === 'string' && item.urls) {
                urls.push(item.urls);
            } else if (typeof item.url === 'string' && item.url) {
                urls.push(item.url);
            }
            if (urls.length === 0) continue;
            var entry = { urls: urls };
            if (item.username) entry.username = String(item.username);
            if (item.credential) entry.credential = String(item.credential);
            out.push(entry);
        }
        return out;
    }

    function NativeRTCPeerConnection(pcConfig) {
        createEventTargetMixin(this);
        this._pcId = 'pc_' + (nextPcId++);
        this._senders = [];
        this._receivers = [];
        this._localStreams = [];
        this._remoteStreams = [];
        this._remoteTracks = Object.create(null);
        this._localDescription = null;
        this._remoteDescription = null;
        this._endOfCandidatesFired = false;

        this.signalingState = 'stable';
        this.iceGatheringState = 'new';
        this.iceConnectionState = 'new';
        this.connectionState = 'new';

        this.onicecandidate = null;
        this.onicegatheringstatechange = null;
        this.oniceconnectionstatechange = null;
        this.onconnectionstatechange = null;
        this.onsignalingstatechange = null;
        this.ontrack = null;
        this.onaddstream = null;

        Object.defineProperty(this, 'localDescription', {
            enumerable: true,
            get: function() { return this._localDescription; }
        });
        Object.defineProperty(this, 'currentLocalDescription', {
            enumerable: true,
            get: function() { return this._localDescription; }
        });
        Object.defineProperty(this, 'pendingLocalDescription', {
            enumerable: true,
            get: function() { return this._localDescription; }
        });
        Object.defineProperty(this, 'remoteDescription', {
            enumerable: true,
            get: function() { return this._remoteDescription; }
        });
        Object.defineProperty(this, 'currentRemoteDescription', {
            enumerable: true,
            get: function() { return this._remoteDescription; }
        });
        Object.defineProperty(this, 'pendingRemoteDescription', {
            enumerable: true,
            get: function() { return this._remoteDescription; }
        });

        activePcs[this._pcId] = this;
        post({
            action: 'rtc_pcCreate',
            pcId: this._pcId,
            iceServers: normalizeIceServersConfig(pcConfig)
        });
    }

    NativeRTCPeerConnection.prototype.setConfiguration = function(cfg) {
        if (this.signalingState === 'closed') return;
        post({
            action: 'rtc_pcSetConfiguration',
            pcId: this._pcId,
            iceServers: normalizeIceServersConfig(cfg)
        });
    };

    NativeRTCPeerConnection.prototype.addTrack = function(track) {
        if (!track) return null;
        var streams = [];
        for (var i = 1; i < arguments.length; i++) {
            if (arguments[i]) streams.push(arguments[i]);
        }
        var streamIds = streams.map(function(s) { return str(s.id || 'aipbx_stream'); });
        var senderId = 'snd_' + (nextSenderId++);
        var sender = new NativeRTCRtpSender(this._pcId, senderId, track);
        this._senders.push(sender);
        post({
            action: 'rtc_pcAddTrack',
            pcId: this._pcId,
            senderId: senderId,
            trackId: str(track.id),
            streamIds: streamIds
        });
        return sender;
    };

    NativeRTCPeerConnection.prototype.addStream = function(stream) {
        if (!stream) return;
        if (this._localStreams.indexOf(stream) === -1) {
            this._localStreams.push(stream);
        }
        var tracks = typeof stream.getTracks === 'function' ? stream.getTracks() : [];
        for (var i = 0; i < tracks.length; i++) {
            this.addTrack(tracks[i], stream);
        }
    };

    NativeRTCPeerConnection.prototype.getSenders = function() {
        return this._senders.slice();
    };
    NativeRTCPeerConnection.prototype.getReceivers = function() {
        return this._receivers.slice();
    };
    NativeRTCPeerConnection.prototype.getLocalStreams = function() {
        return this._localStreams.slice();
    };
    NativeRTCPeerConnection.prototype.getRemoteStreams = function() {
        return this._remoteStreams.slice();
    };

    function bindLegacyCallbacks(promise, onSuccess, onFailure) {
        if (typeof onSuccess === 'function') {
            promise.then(onSuccess, typeof onFailure === 'function' ? onFailure : function() {});
        }
        return promise;
    }

    NativeRTCPeerConnection.prototype.createOffer = function(optionsOrCb, legacyErrCb, legacyOpts) {
        var opts = (typeof optionsOrCb === 'function') ? (legacyOpts || {}) : (optionsOrCb || {});
        var p = sendRtcRequest('rtc_pcCreateOffer', {
            pcId: this._pcId,
            options: opts
        }).then(function(res) {
            return new NativeRTCSessionDescription(res);
        });
        return typeof optionsOrCb === 'function' ? bindLegacyCallbacks(p, optionsOrCb, legacyErrCb) : p;
    };

    NativeRTCPeerConnection.prototype.createAnswer = function(optionsOrCb, legacyErrCb, legacyOpts) {
        var opts = (typeof optionsOrCb === 'function') ? (legacyOpts || {}) : (optionsOrCb || {});
        var p = sendRtcRequest('rtc_pcCreateAnswer', {
            pcId: this._pcId,
            options: opts
        }).then(function(res) {
            return new NativeRTCSessionDescription(res);
        });
        return typeof optionsOrCb === 'function' ? bindLegacyCallbacks(p, optionsOrCb, legacyErrCb) : p;
    };

    NativeRTCPeerConnection.prototype.setLocalDescription = function(desc, onSuccess, onFailure) {
        var self = this;
        var d = desc || {};
        self._endOfCandidatesFired = false;
        var p = sendRtcRequest('rtc_pcSetLocalDescription', {
            pcId: self._pcId,
            type: str(d.type),
            sdp: str(d.sdp)
        }).then(function(res) {
            if (res && res.localDescription) {
                self._localDescription = new NativeRTCSessionDescription(res.localDescription);
            } else {
                self._localDescription = new NativeRTCSessionDescription(d);
            }
            if (res && res.signalingState) self.signalingState = String(res.signalingState);
            if (res && res.iceGatheringState) {
                self.iceGatheringState = String(res.iceGatheringState);
                if (self.iceGatheringState === 'complete' && !self._endOfCandidatesFired) {
                    self._endOfCandidatesFired = true;
                }
            }
        });
        return bindLegacyCallbacks(p, onSuccess, onFailure);
    };

    NativeRTCPeerConnection.prototype.setRemoteDescription = function(desc, onSuccess, onFailure) {
        var self = this;
        var d = desc || {};
        var p = sendRtcRequest('rtc_pcSetRemoteDescription', {
            pcId: self._pcId,
            type: str(d.type),
            sdp: str(d.sdp)
        }).then(function(res) {
            if (res && res.remoteDescription) {
                self._remoteDescription = new NativeRTCSessionDescription(res.remoteDescription);
            } else {
                self._remoteDescription = new NativeRTCSessionDescription(d);
            }
            if (res && res.signalingState) self.signalingState = String(res.signalingState);
        });
        return bindLegacyCallbacks(p, onSuccess, onFailure);
    };

    NativeRTCPeerConnection.prototype.addIceCandidate = function(cand, onSuccess, onFailure) {
        var c = cand || {};
        var p = sendRtcRequest('rtc_pcAddIceCandidate', {
            pcId: this._pcId,
            candidate: str(c.candidate),
            sdpMid: c.sdpMid != null ? str(c.sdpMid) : null,
            sdpMLineIndex: c.sdpMLineIndex != null ? Number(c.sdpMLineIndex) : 0
        }).then(function() {});
        return bindLegacyCallbacks(p, onSuccess, onFailure);
    };

    NativeRTCPeerConnection.prototype.close = function() {
        if (this.signalingState === 'closed') return;
        this.signalingState = 'closed';
        this.iceConnectionState = 'closed';
        this.connectionState = 'closed';
        delete activePcs[this._pcId];
        post({ action: 'rtc_pcClose', pcId: this._pcId });
        this.dispatchEvent({ type: 'connectionstatechange', target: this });
        this.dispatchEvent({ type: 'signalingstatechange', target: this });
    };

    window.__aipbxRtcEvent = function(evt) {
        if (!evt || !evt.pcId) return;
        var pc = activePcs[evt.pcId];
        if (!pc) return;

        if (evt.localDescription && evt.localDescription.sdp) {
            pc._localDescription = new NativeRTCSessionDescription(evt.localDescription);
        }

        switch (evt.event) {
            case 'icecandidate':
                if (evt.candidate) {
                    pc.dispatchEvent(new NativeRTCPeerConnectionIceEvent('icecandidate', { candidate: evt.candidate }));
                }
                break;

            case 'icegatheringstatechange':
                if (evt.state) {
                    pc.iceGatheringState = String(evt.state);
                    if (pc.iceGatheringState === 'gathering') {
                        pc._endOfCandidatesFired = false;
                    }
                    pc.dispatchEvent({ type: 'icegatheringstatechange', target: pc });
                    if (pc.iceGatheringState === 'complete' && !pc._endOfCandidatesFired) {
                        pc._endOfCandidatesFired = true;
                        pc.dispatchEvent(new NativeRTCPeerConnectionIceEvent('icecandidate', { candidate: null }));
                    }
                }
                break;

            case 'iceconnectionstatechange':
                if (evt.state) {
                    pc.iceConnectionState = String(evt.state);
                    pc.dispatchEvent({ type: 'iceconnectionstatechange', target: pc });
                }
                break;

            case 'connectionstatechange':
                if (evt.state) {
                    pc.connectionState = String(evt.state);
                    pc.dispatchEvent({ type: 'connectionstatechange', target: pc });
                }
                break;

            case 'signalingstatechange':
                if (evt.state) {
                    pc.signalingState = String(evt.state);
                    pc.dispatchEvent({ type: 'signalingstatechange', target: pc });
                }
                break;

            case 'track':
                if (evt.track) {
                    var tInfo = Object.assign({}, evt.track, { isRemote: true });
                    var track = new NativeMediaStreamTrack(tInfo);
                    pc._remoteTracks[track.id] = track;
                    var receiver = new NativeRTCRtpReceiver(track);
                    pc._receivers.push(receiver);
                    var streamIds = Array.isArray(evt.streamIds) && evt.streamIds.length > 0 ? evt.streamIds : ['remote_stream'];
                    var stream = new NativeMediaStream([track], streamIds[0]);
                    pc._remoteStreams.push(stream);
                    pc.dispatchEvent({
                        type: 'track',
                        target: pc,
                        track: track,
                        receiver: receiver,
                        streams: [stream]
                    });
                }
                break;

            case 'trackUnmuted':
                if (evt.trackId && pc._remoteTracks[evt.trackId]) {
                    var remoteTrack = pc._remoteTracks[evt.trackId];
                    remoteTrack.muted = false;
                    remoteTrack.dispatchEvent({ type: 'unmute', target: remoteTrack });
                }
                break;
        }
    };

    function nativeGetUserMedia(constraints) {
        var c = constraints || {};
        return sendRtcRequest('rtc_getUserMedia', {
            audio: !!c.audio,
            video: c.video ? c.video : false
        }).then(function(res) {
            var list = (res && Array.isArray(res.tracks)) ? res.tracks : [];
            var tracks = list.map(function(info) {
                return new NativeMediaStreamTrack(info);
            });
            return new NativeMediaStream(tracks, res && res.streamId);
        });
    }

    // Install native WebRTC constructors globally (replaces WKWebView / webrtc-adapter defaults).
    window.RTCPeerConnection = NativeRTCPeerConnection;
    window.webkitRTCPeerConnection = NativeRTCPeerConnection;
    window.RTCSessionDescription = NativeRTCSessionDescription;
    window.RTCIceCandidate = NativeRTCIceCandidate;
    window.RTCPeerConnectionIceEvent = NativeRTCPeerConnectionIceEvent;
    window.MediaStream = NativeMediaStream;
    window.__aipbxNativeGetUserMedia = nativeGetUserMedia;

    var gumHookMethod = 'none';

    // 1. Patch MediaDevices.prototype.getUserMedia so WebKit wrapper recreation/GC or
    //    non-extensible MediaDevices instances can never revert to WKWebView's GPUProcess capture.
    try {
        if (typeof window.MediaDevices === 'function' && window.MediaDevices.prototype) {
            Object.defineProperty(window.MediaDevices.prototype, 'getUserMedia', {
                value: nativeGetUserMedia,
                configurable: true,
                writable: true
            });
            gumHookMethod = 'MediaDevices.prototype';
        }
    } catch (e) {
        try {
            if (typeof window.MediaDevices === 'function' && window.MediaDevices.prototype) {
                window.MediaDevices.prototype.getUserMedia = nativeGetUserMedia;
                gumHookMethod = 'MediaDevices.prototype.assign';
            }
        } catch (e2) {}
    }

    // 2. Patch navigator.mediaDevices directly (removes any own-property wrapper added by
    //    webrtc-adapter and handles plain-object shims) and retain the wrapper reference.
    try {
        if (navigator.mediaDevices) {
            window.__aipbxMediaDevicesRef = navigator.mediaDevices;
            if (navigator.mediaDevices.getUserMedia !== nativeGetUserMedia) {
                try { delete navigator.mediaDevices.getUserMedia; } catch (eDel) {}
            }
            if (navigator.mediaDevices.getUserMedia !== nativeGetUserMedia) {
                Object.defineProperty(navigator.mediaDevices, 'getUserMedia', {
                    value: nativeGetUserMedia,
                    configurable: true,
                    writable: true
                });
                gumHookMethod += '+instance.define';
            }
            if (navigator.mediaDevices.getUserMedia !== nativeGetUserMedia) {
                navigator.mediaDevices.getUserMedia = nativeGetUserMedia;
                gumHookMethod += '+instance.assign';
            }
        }
    } catch (e) {}

    // 3. Fallback: replace Navigator.prototype.mediaDevices getter (or navigator.mediaDevices)
    //    if navigator.mediaDevices is missing or still points to WebKit's native getUserMedia.
    if (!navigator.mediaDevices || navigator.mediaDevices.getUserMedia !== nativeGetUserMedia) {
        var fallbackMediaDevices = {
            getUserMedia: nativeGetUserMedia,
            enumerateDevices: function() { return Promise.resolve([]); },
            getSupportedConstraints: function() {
                return { facingMode: true, width: true, height: true, frameRate: true };
            },
            addEventListener: function() {},
            removeEventListener: function() {}
        };
        window.__aipbxMediaDevicesRef = fallbackMediaDevices;
        try {
            if (typeof window.Navigator === 'function' && window.Navigator.prototype) {
                Object.defineProperty(window.Navigator.prototype, 'mediaDevices', {
                    get: function() { return fallbackMediaDevices; },
                    configurable: true
                });
                gumHookMethod = 'Navigator.prototype';
            }
        } catch (e) {}
        if (!navigator.mediaDevices || navigator.mediaDevices.getUserMedia !== nativeGetUserMedia) {
            try {
                Object.defineProperty(navigator, 'mediaDevices', {
                    value: fallbackMediaDevices,
                    configurable: true
                });
                gumHookMethod = 'navigator.define';
            } catch (e) {}
        }
    }

    // 4. Legacy callback-style getUserMedia aliases (for older adapter fallbacks).
    var legacyGum = function(constraints, onSuccess, onError) {
        nativeGetUserMedia(constraints).then(
            function(stream) { if (typeof onSuccess === 'function') onSuccess(stream); },
            function(err) { if (typeof onError === 'function') onError(err); }
        );
    };
    try {
        Object.defineProperty(navigator, 'getUserMedia', { value: legacyGum, configurable: true, writable: true });
    } catch (e) {
        try { navigator.getUserMedia = legacyGum; } catch (e2) {}
    }
    try {
        Object.defineProperty(navigator, 'webkitGetUserMedia', { value: legacyGum, configurable: true, writable: true });
    } catch (e) {
        try { navigator.webkitGetUserMedia = legacyGum; } catch (e2) {}
    }

    var gumHooked = !!(navigator.mediaDevices && navigator.mediaDevices.getUserMedia === nativeGetUserMedia);
    if (window.AndroidBridge && typeof window.AndroidBridge.log === 'function') {
        window.AndroidBridge.log('Native WebRTC shim ready (gumHooked=' + gumHooked + ', method=' + gumHookMethod + ')');
    }

    // Stub DOM media elements so WKWebView's out-of-process GPUProcess never opens audio/video
    // hardware or rejects our JS MediaStream proxy when aipbx-sip-core.js binds srcObject/play().
    function stubDomMediaElement(id) {
        if (typeof document === 'undefined' || typeof document.getElementById !== 'function') return;
        var el = document.getElementById(id);
        if (!el || el.__aipbxNativeStubbed) return;
        el.__aipbxNativeStubbed = true;
        var storedSrc = null;
        try {
            Object.defineProperty(el, 'srcObject', {
                configurable: true,
                enumerable: true,
                get: function() { return storedSrc; },
                set: function(val) { storedSrc = val; }
            });
        } catch (e) {}
        el.play = function() { return Promise.resolve(); };
        el.pause = function() {};
    }

    stubDomMediaElement('remoteAudio');
    stubDomMediaElement('remoteVideo');
    stubDomMediaElement('localVideo');
})();
