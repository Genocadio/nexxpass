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

  function bufToBase64Url(buf) {
    const bytes = buf instanceof ArrayBuffer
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
    if (value instanceof ArrayBuffer || ArrayBuffer.isView(value)) {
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

    let responseObj;
    if (kind === 'create') {
      const clientDataJSON = base64UrlToBuf(resp.clientDataJSON);
      const attestationObject = base64UrlToBuf(resp.attestationObject);
      const authenticatorData = resp.authenticatorData ? base64UrlToBuf(resp.authenticatorData) : null;
      const publicKey = resp.publicKey ? base64UrlToBuf(resp.publicKey) : null;
      const transports = Array.isArray(resp.transports) ? resp.transports : ['internal'];

      responseObj = {
        clientDataJSON,
        attestationObject,
        getTransports: () => transports,
        getAuthenticatorData: () => authenticatorData,
        getPublicKey: () => publicKey,
        getPublicKeyAlgorithm: () => resp.publicKeyAlgorithm ?? -7,
      };
    } else {
      responseObj = {
        clientDataJSON: base64UrlToBuf(resp.clientDataJSON),
        authenticatorData: base64UrlToBuf(resp.authenticatorData),
        signature: base64UrlToBuf(resp.signature),
        userHandle: resp.userHandle ? base64UrlToBuf(resp.userHandle) : null,
      };
    }

    return {
      id: json.id || json.rawId,
      rawId,
      type: json.type || 'public-key',
      authenticatorAttachment: json.authenticatorAttachment || 'platform',
      response: responseObj,
      getClientExtensionResults: () => clientExtensionResults(json.clientExtensionResults),
      toJSON: () => json,
    };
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

      const serialized = serializeForJson(publicKeyOptions);
      const rpId = (kind === 'create' ? serialized?.rp?.id : serialized?.rpId) || window.location.hostname;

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

  creds.create = async function (options) {
    if (!options?.publicKey) {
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
      const serialized = serializeForJson(options.publicKey);
      const rpId = serialized?.rpId || window.location.hostname;

      window.postMessage({
        source: 'nexxpass-webauthn-conditional-init',
        id,
        origin: window.location.origin,
        rpId,
        requestJson: JSON.stringify(serialized),
        options: serialized,
      }, '*');

      return new Promise((resolve, reject) => {
        let settled = false;

        function onConditionalResolve(event) {
          if (event.source !== window || settled) return;
          const data = event.data;
          if (!data || data.source !== 'nexxpass-webauthn-conditional-resolve') return;
          if (data.id && data.id !== id) return;
          if (data.credentialJson) {
            settled = true;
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

        origGet(options).then((nativeCred) => {
          if (settled) return;
          settled = true;
          window.removeEventListener('message', onConditionalResolve);
          resolve(nativeCred);
        }).catch((err) => {
          if (settled) return;
          // Keep conditional listener alive if native conditional UI was aborted or unsupported
          if (options.signal?.aborted) {
            settled = true;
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
