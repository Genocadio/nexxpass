/**
 * NexxPass Page-World WebAuthn Hook (MAIN world)
 *
 * Intercepts navigator.credentials.create() and navigator.credentials.get()
 * for publicKey (passkey) ceremonies, delegating to the NexxPass extension
 * with automatic fallback to the browser/hardware authenticator if declined.
 */
(() => {
  if (window.__nexxpassWebAuthnHooked) return;
  window.__nexxpassWebAuthnHooked = true;

  const creds = navigator.credentials;
  if (!creds || typeof creds.create !== 'function' || typeof creds.get !== 'function') {
    return;
  }

  const origCreate = creds.create.bind(creds);
  const origGet = creds.get.bind(creds);

  function isArrayBufferLike(val) {
    if (!val || typeof val !== 'object') return false;
    if (val instanceof ArrayBuffer || ArrayBuffer.isView(val)) return true;
    return Object.prototype.toString.call(val) === '[object ArrayBuffer]';
  }

  function bufToBase64Url(buf) {
    const bytes = (buf instanceof ArrayBuffer || Object.prototype.toString.call(buf) === '[object ArrayBuffer]')
      ? new Uint8Array(buf)
      : ArrayBuffer.isView(buf)
        ? new Uint8Array(buf.buffer, buf.byteOffset, buf.byteLength)
        : null;
    if (!bytes) return buf;
    let bin = '';
    for (let i = 0; i < bytes.length; i++) {
      bin += String.fromCharCode(bytes[i]);
    }
    return btoa(bin).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
  }

  function base64UrlToBuf(b64u) {
    if (!b64u || typeof b64u !== 'string') return null;
    const pad = b64u.length % 4 === 0 ? '' : '='.repeat(4 - (b64u.length % 4));
    const b64 = b64u.replace(/-/g, '+').replace(/_/g, '/') + pad;
    const bin = atob(b64);
    const bytes = new Uint8Array(bin.length);
    for (let i = 0; i < bin.length; i++) {
      bytes[i] = bin.charCodeAt(i);
    }
    return bytes.buffer;
  }

  function serializeForJson(value) {
    if (isArrayBufferLike(value)) {
      return bufToBase64Url(value);
    }
    if (Array.isArray(value)) {
      return value.map(serializeForJson);
    }
    if (value && typeof value === 'object') {
      const out = {};
      for (const [k, v] of Object.entries(value)) {
        if (v !== undefined && typeof v !== 'function') {
          out[k] = serializeForJson(v);
        }
      }
      return out;
    }
    return value;
  }

  // The app answers in the JSON form (base64url); the live object's
  // getClientExtensionResults() must hand pages ArrayBuffers, as a browser's
  // own authenticator would. Only prf carries binary today.
  function clientExtensionResults(raw) {
    const out = { ...(raw || {}) };
    const prf = raw?.prf;
    if (prf && typeof prf === 'object') {
      out.prf = { ...prf };
      const results = prf.results;
      if (results && typeof results.first === 'string') {
        out.prf.results = { first: base64UrlToBuf(results.first) };
        if (typeof results.second === 'string') {
          out.prf.results.second = base64UrlToBuf(results.second);
        }
      }
    }
    return out;
  }

  function buildCredentialObject(kind, json) {
    const rawId = base64UrlToBuf(json.rawId || json.id);
    const resp = json.response || {};

    const defineProps = (obj, props) => {
      for (const [k, v] of Object.entries(props)) {
        Object.defineProperty(obj, k, {
          value: v,
          enumerable: true,
          configurable: true,
          writable: false,
        });
      }
      return obj;
    };

    let responseObj;
    if (kind === 'create') {
      const clientDataJSON = base64UrlToBuf(resp.clientDataJSON);
      const attestationObject = base64UrlToBuf(resp.attestationObject);
      const authenticatorData = resp.authenticatorData ? base64UrlToBuf(resp.authenticatorData) : null;
      const publicKey = resp.publicKey ? base64UrlToBuf(resp.publicKey) : null;
      const transports = Array.isArray(resp.transports) ? resp.transports : ['internal'];

      const base = typeof AuthenticatorAttestationResponse !== 'undefined'
        ? Object.create(AuthenticatorAttestationResponse.prototype)
        : {};
      responseObj = defineProps(base, {
        clientDataJSON,
        attestationObject,
        getTransports: () => transports,
        getAuthenticatorData: () => authenticatorData,
        getPublicKey: () => publicKey,
        getPublicKeyAlgorithm: () => resp.publicKeyAlgorithm ?? -7,
      });
    } else {
      const base = typeof AuthenticatorAssertionResponse !== 'undefined'
        ? Object.create(AuthenticatorAssertionResponse.prototype)
        : {};
      responseObj = defineProps(base, {
        clientDataJSON: base64UrlToBuf(resp.clientDataJSON),
        authenticatorData: base64UrlToBuf(resp.authenticatorData),
        signature: base64UrlToBuf(resp.signature),
        userHandle: resp.userHandle ? base64UrlToBuf(resp.userHandle) : null,
      });
    }

    const credBase = typeof PublicKeyCredential !== 'undefined'
      ? Object.create(PublicKeyCredential.prototype)
      : {};
    return defineProps(credBase, {
      id: json.id || json.rawId,
      rawId,
      type: json.type || 'public-key',
      authenticatorAttachment: json.authenticatorAttachment || 'platform',
      response: responseObj,
      getClientExtensionResults: () => clientExtensionResults(json.clientExtensionResults),
      toJSON: () => json,
    });
  }

  let activeConditionalInit = null;
  window.addEventListener('message', (event) => {
    if (event.source !== window) return;
    if (event.data?.source === 'nexxpass-webauthn-ready' && activeConditionalInit) {
      window.postMessage(activeConditionalInit, '*');
    }
  });

  function ensureRpId(kind, serialized) {
    const host = window.location.hostname;
    if (kind === 'create') {
      if (!serialized.rp || typeof serialized.rp !== 'object') serialized.rp = {};
      if (!serialized.rp.id) serialized.rp.id = host;
      return serialized.rp.id;
    }
    if (!serialized.rpId) serialized.rpId = host;
    return serialized.rpId;
  }

  function askExtension(kind, publicKeyOptions) {
    return new Promise((resolve) => {
      const id = 'nxp-pk-' + Math.random().toString(36).slice(2) + Date.now();
      const timeoutId = setTimeout(() => {
        window.removeEventListener('message', onMsg);
        resolve({ fallbackToNative: true });
      }, 60000);

      function onMsg(event) {
        if (event.source !== window) return;
        const data = event.data;
        if (!data || data.source !== 'nexxpass-webauthn-resp' || data.id !== id) return;
        clearTimeout(timeoutId);
        window.removeEventListener('message', onMsg);
        resolve(data);
      }

      window.addEventListener('message', onMsg);

      const serialized = serializeForJson(publicKeyOptions) || {};
      const rpId = ensureRpId(kind, serialized);

      window.postMessage({
        source: 'nexxpass-webauthn-req',
        id,
        kind,
        origin: window.location.origin,
        rpId,
        requestJson: JSON.stringify(serialized),
        options: serialized,
      }, '*');
    });
  }

  // NexxPass creates ES256 (-7) keys only. A site that lists algorithms
  // without it would reject the credential, so the browser handles it.
  // No list, or an empty one, is the WebAuthn default (ES256 and RS256).
  const acceptsEs256 = (publicKey) => {
    const params = publicKey?.pubKeyCredParams;
    if (!Array.isArray(params) || params.length === 0) return true;
    return params.some((p) => (p?.type ?? 'public-key') === 'public-key' && p?.alg === -7);
  };

  creds.create = async function (options) {
    if (!options?.publicKey || !acceptsEs256(options.publicKey)) {
      return origCreate(options);
    }

    const res = await askExtension('create', options.publicKey);
    if (res?.handled && res.credentialJson) {
      const parsed = typeof res.credentialJson === 'string'
        ? JSON.parse(res.credentialJson)
        : res.credentialJson;
      return buildCredentialObject('create', parsed);
    }
    if (res?.error && !res.fallbackToNative) {
      throw new DOMException(res.error, 'NotAllowedError');
    }
    return origCreate(options);
  };

  creds.get = async function (options) {
    if (!options?.publicKey) {
      return origGet(options);
    }

    if (options.mediation === 'conditional') {
      const id = 'nxp-cond-' + Math.random().toString(36).slice(2) + Date.now();
      const serialized = serializeForJson(options.publicKey) || {};
      const rpId = ensureRpId('get', serialized);

      const initMsg = {
        source: 'nexxpass-webauthn-conditional-init',
        id,
        origin: window.location.origin,
        rpId,
        requestJson: JSON.stringify(serialized),
        options: serialized,
      };
      activeConditionalInit = initMsg;
      window.postMessage(initMsg, '*');

      return new Promise((resolve, reject) => {
        let settled = false;
        const clearActive = () => {
          if (activeConditionalInit?.id === id) activeConditionalInit = null;
        };

        function onConditionalResolve(event) {
          if (event.source !== window || settled) return;
          const data = event.data;
          if (!data || data.source !== 'nexxpass-webauthn-conditional-resolve') return;
          if (data.id && data.id !== id) return;
          if (data.credentialJson) {
            settled = true;
            clearActive();
            window.removeEventListener('message', onConditionalResolve);
            try {
              const parsed = typeof data.credentialJson === 'string'
                ? JSON.parse(data.credentialJson)
                : data.credentialJson;
              resolve(buildCredentialObject('get', parsed));
            } catch (err) {
              reject(err);
            }
          }
        }

        window.addEventListener('message', onConditionalResolve);

        if (options.signal) {
          options.signal.addEventListener('abort', () => {
            if (settled) return;
            settled = true;
            clearActive();
            window.removeEventListener('message', onConditionalResolve);
            reject(options.signal.reason || new DOMException('Aborted', 'AbortError'));
          }, { once: true });
        }

        origGet(options).then((nativeCred) => {
          if (settled) return;
          settled = true;
          clearActive();
          window.removeEventListener('message', onConditionalResolve);
          resolve(nativeCred);
        }).catch((err) => {
          if (settled) return;
          // Keep conditional listener alive if native conditional UI was aborted or unsupported
          if (options.signal?.aborted) {
            settled = true;
            clearActive();
            window.removeEventListener('message', onConditionalResolve);
            reject(err);
          }
        });
      });
    }

    const res = await askExtension('get', options.publicKey);
    if (res?.handled && res.credentialJson) {
      const parsed = typeof res.credentialJson === 'string'
        ? JSON.parse(res.credentialJson)
        : res.credentialJson;
      return buildCredentialObject('get', parsed);
    }
    if (res?.error && !res.fallbackToNative) {
      throw new DOMException(res.error, 'NotAllowedError');
    }
    return origGet(options);
  };
})();
