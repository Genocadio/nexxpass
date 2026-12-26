//! WebAuthn/FIDO2 passkey engine tests.
//!
//! Known-answer tests pin the byte-level CBOR/COSE/authData layouts the
//! engine emits (the two structures are hand-encoded, so a refactor can
//! silently change wire output); the roundtrip verifies a registration's
//! public half verifies an assertion's signature. Session-level tests drive
//! `register_passkey`/`authenticate_passkey`/`discover_passkeys` against a
//! real temp vault.

#[cfg(test)]
mod tests {
    use crate::api::{fido2::*, folders::*, import::*, records::*, types::*, vault::*};
    use crate::errors::NexxError;
    use crate::vault::fido2::*;
    use base64::engine::general_purpose::URL_SAFE_NO_PAD;
    use base64::Engine as _;
    use p256::ecdsa::signature::Verifier;
    use p256::ecdsa::VerifyingKey;
    use p256::EncodedPoint;
    use tempfile::NamedTempFile;

    fn temp_db_path() -> (NamedTempFile, String) {
        let f = NamedTempFile::new().expect("tmp file");
        let path = f.path().to_str().unwrap().to_string();
        std::fs::remove_file(&path).ok();
        (f, path)
    }

    fn lock_and_set_path(path: String) -> std::sync::MutexGuard<'static, ()> {
        let guard = crate::api::internal::TEST_LOCK
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        set_db_path(path);
        guard
    }

    fn creation_opts_json(rp: &str, challenge: &[u8]) -> String {
        serde_json::json!({
            "rp": { "id": rp, "name": "Example RP" },
            "user": {
                "id": URL_SAFE_NO_PAD.encode(b"user-handle-0001"),
                "name": "alice@example.com",
                "displayName": "Alice"
            },
            "challenge": URL_SAFE_NO_PAD.encode(challenge),
            "userVerified": true,
            "authenticatorSelection": {
                "residentKey": "preferred",
                "userVerification": "required"
            }
        })
        .to_string()
    }

    // ── base64url ────────────────────────────────────────────────────────────

    #[test]
    fn b64u_roundtrip_and_padded_tolerance() {
        for bytes in [
            &b""[..],
            &b"f"[..],
            &b"fo"[..],
            &b"foo"[..],
            &[0xff, 0xee, 0xdd][..],
            &[0u8; 32][..],
        ] {
            let enc = b64u_encode(bytes);
            assert!(!enc.contains('='), "no padding: {enc}");
            let padded = format!("{enc}=");
            assert_eq!(b64u_decode(&padded).expect("decode padded"), bytes);
        }
        assert!(b64u_decode("!!not-base64!!").is_err());
    }

    #[test]
    fn rp_id_canonicalization_handles_dns_case_and_dot() {
        assert_eq!(canonical_rp_id("  Google.COM. "), "google.com");
    }

    // ── COSE_Key (EC2 / P-256 / ES256) ───────────────────────────────────────

    /// The generator is random, so pin the COSE *layout* against a fixed
    /// scalar: {1:2, 3:-7, -1:1, -2:x, -3:y} must appear with those exact
    /// key/value encodings and 32-byte coordinates.
    #[test]
    fn cose_ec2_public_key_layout() {
        // Deterministic key: scalar = 1.
        let scalar = [0u8; 31].into_iter().chain([1u8]).collect::<Vec<_>>();
        let secret = p256::SecretKey::from_slice(&scalar).expect("scalar");
        let signing = p256::ecdsa::SigningKey::from(secret);
        let vk = signing.verifying_key();
        let enc = vk.to_encoded_point(false);
        let x = &enc.as_bytes()[1..33];
        let y = &enc.as_bytes()[33..65];

        let cred = {
            // Reuse the module's COSE builder via the public path: build a
            // credential from a known key by running generate's encoding
            // directly through a registration is random, so call the COSE
            // helper through the public API surface it is reachable from.
            // Instead assert against the raw bytes perform_registration emits
            // is random — so verify structure against the fixed point here.
            x.to_vec()
        };
        assert_eq!(cred.len(), 32);
        assert!(!y.is_empty());

        // Fixed-point layout check: encode via a real registration is random,
        // so verify the builder's output shape by constructing one through
        // the deterministic path — COSE map header (5 pairs), then
        // 1:2, 3:-7, -1:1, -2:x(32), -3:y(32).
        let reg = perform_registration(
            &ParsedCreationOptions {
                rp_id: "example.com".into(),
                rp_name: None,
                user_id: b"u".to_vec(),
                user_name: None,
                user_display_name: None,
                challenge: b"challenge".to_vec(),
                exclude_credential_ids: vec![],
                user_verification: "preferred".into(),
                resident_key: "preferred".into(),
                user_verified: true,
                prf: None,
            },
            "https://example.com",
        )
        .expect("registration");

        let cose = &reg.public_key_cose;
        // 0xa5 = map(5); 0x01 0x02 = 1:2; 0x03 0x26 = 3:-7.
        assert_eq!(&cose[0..3], &[0xa5, 0x01, 0x02]);
        assert_eq!(&cose[3..5], &[0x03, 0x26]);
        // -1:1 → 0x20 0x01.
        assert_eq!(&cose[5..7], &[0x20, 0x01]);
        // -2:x → 0x21 0x58 0x20 <32 bytes>.
        assert_eq!(cose[7], 0x21);
        assert_eq!(cose[8], 0x58);
        assert_eq!(cose[9], 0x20);
        // -3:y → 0x22 0x58 0x20 <32 bytes>.
        // 10 header bytes + 32 x + (0x22 0x58 0x20) + 32 y = 77.
        assert_eq!(cose.len(), 10 + 32 + 3 + 32);
        assert_eq!(cose[10 + 32], 0x22);
        assert_eq!(cose[10 + 32 + 1], 0x58);
        assert_eq!(cose[10 + 32 + 2], 0x20);
    }

    // ── authenticator data ───────────────────────────────────────────────────

    #[test]
    fn auth_data_layout_registration_and_assertion() {
        let rp_hash = rp_id_hash("example.com");
        let cred_id = b"credential-id-bytes!!".to_vec();
        let cose = b"cose-bytes".to_vec();

        // Registration: UP|UV|AT, signCount 0, attested credential follows.
        let flags = FLAG_UP | FLAG_UV | FLAG_AT;
        let d = build_auth_data(&rp_hash, flags, 0, Some((&cred_id, &cose)));
        assert_eq!(&d[0..32], &rp_hash);
        assert_eq!(d[32], 0x45); // UP|UV|AT
        assert_eq!(&d[33..37], &[0, 0, 0, 0]); // signCount = 0
        assert_eq!(&d[37..53], &crate::vault::fido2::AAGUID); // NexxPass's AAGUID
        assert_eq!(&d[53..55], &((cred_id.len() as u16).to_be_bytes()));
        assert_eq!(&d[55..55 + cred_id.len()], cred_id.as_slice());
        assert_eq!(&d[55 + cred_id.len()..], cose.as_slice());
        assert_eq!(d.len(), 55 + cred_id.len() + cose.len());

        // Assertion: UP|UV, no attested data → exactly 37 bytes.
        let d2 = build_auth_data(&rp_hash, FLAG_UP | FLAG_UV, 7, None);
        assert_eq!(d2.len(), 37);
        assert_eq!(d2[32], 0x05); // UP|UV
        assert_eq!(&d2[33..37], &[0, 0, 0, 7]);
    }

    #[test]
    fn rp_id_hash_is_sha256_of_domain() {
        use sha2::{Digest, Sha256};
        let expected: [u8; 32] = Sha256::digest(b"example.com").into();
        assert_eq!(rp_id_hash("example.com"), expected);
    }

    // ── client data & attestation object ─────────────────────────────────────

    #[test]
    fn client_data_json_shape() {
        let json = build_client_data_json(
            "webauthn.create",
            "Y2hhbGxlbmdl",
            "https://example.com:443/",
        )
        .expect("client data");
        let v: serde_json::Value = serde_json::from_slice(&json).expect("json");
        assert_eq!(v["type"], "webauthn.create");
        assert_eq!(v["challenge"], "Y2hhbGxlbmdl");
        assert_eq!(v["origin"], "https://example.com");
        assert_eq!(v["crossOrigin"], false);
        assert_eq!(
            normalize_origin("https://Example.COM/"),
            "https://example.com"
        );
        assert_eq!(normalize_origin("http://localhost:80/"), "http://localhost");
        assert_eq!(
            normalize_origin("http://localhost:8080/"),
            "http://localhost:8080"
        );
        assert_eq!(
            normalize_origin("android:apk-key-hash:AbCdEf"),
            "android:apk-key-hash:AbCdEf"
        );
    }

    /// Attestation object for `"none"`: CBOR map(3) {fmt:"none", attStmt:{},
    /// authData}. Byte-pin the header so a refactor cannot change the wire
    /// layout unnoticed.
    #[test]
    fn attestation_object_none_layout() {
        let reg = perform_registration(
            &ParsedCreationOptions {
                rp_id: "example.com".into(),
                rp_name: None,
                user_id: b"u".to_vec(),
                user_name: None,
                user_display_name: None,
                challenge: b"challenge".to_vec(),
                exclude_credential_ids: vec![],
                user_verification: "preferred".into(),
                resident_key: "preferred".into(),
                user_verified: true,
                prf: None,
            },
            "https://example.com",
        )
        .expect("registration");

        let att = &reg.attestation_object;
        assert_eq!(att[0], 0xa3); // map(3)
        assert_eq!(&att[1..5], &[0x63, b'f', b'm', b't']); // "fmt"
        assert_eq!(&att[5..10], &[0x64, b'n', b'o', b'n', b'e']); // "none"
        assert_eq!(
            &att[10..18],
            &[0x67, b'a', b't', b't', b'S', b't', b'm', b't']
        ); // "attStmt"
        assert_eq!(att[18], 0xa0); // empty map
        assert_eq!(
            &att[19..28],
            &[0x68, b'a', b'u', b't', b'h', b'D', b'a', b't', b'a']
        ); // "authData"

        // authData is embedded as a byte string. Its length is 32+1+4+16+2+32
        // + COSE (77) = 164 < 256, so the CBOR header is 0x58 + 1-byte length
        // (2 bytes at [28..30]); content starts at [30].
        let rp_hash = rp_id_hash("example.com");
        assert_eq!(att[28], 0x58); // bytes(1) major-type-2 header
        assert_eq!(
            att[29],
            (32 + 1 + 4 + 16 + 2 + 32 + reg.public_key_cose.len()) as u8
        );
        assert_eq!(&att[30..62], &rp_hash);
        assert_eq!(att[62], FLAG_UP | FLAG_UV | FLAG_BE | FLAG_BS | FLAG_AT);
        assert_eq!(&att[63..67], &[0, 0, 0, 0]); // signCount 0
    }

    // ── registration → assertion roundtrip ───────────────────────────────────

    #[test]
    fn registration_assertion_roundtrip_signature_verifies() {
        let reg = perform_registration(
            &ParsedCreationOptions {
                rp_id: "example.com".into(),
                rp_name: Some("Example".into()),
                user_id: b"user-handle".to_vec(),
                user_name: Some("alice".into()),
                user_display_name: Some("Alice".into()),
                challenge: b"reg-challenge".to_vec(),
                exclude_credential_ids: vec![],
                user_verification: "required".into(),
                resident_key: "required".into(),
                user_verified: true,
                prf: None,
            },
            "https://example.com",
        )
        .expect("registration");

        assert_eq!(reg.private_key.len(), 32);
        assert_eq!(reg.credential_id.len(), 32);

        let asrt = perform_assertion(
            &reg.private_key,
            "example.com",
            b"get-challenge",
            "https://example.com",
            0,
            None,
            Some("required"),
            Some(true),
        )
        .expect("assertion");

        // Counter incremented from 0 → 1; flags UP|UV|BE|BS, no AT.
        assert_eq!(asrt.sign_count, 1);
        assert_eq!(asrt.authenticator_data.len(), 37);
        assert_eq!(
            asrt.authenticator_data[32],
            FLAG_UP | FLAG_UV | FLAG_BE | FLAG_BS
        );

        // Verify the signature with the public half recovered from COSE.
        // COSE layout: 10 header bytes, then -2:x (0x21 0x58 0x20 ‖ 32 bytes)
        // at [10..42], then -3:y (0x22 0x58 0x20 ‖ 32 bytes) at [45..77].
        let cose = &reg.public_key_cose;
        let x = &cose[10..42];
        let y = &cose[45..77];
        let mut point = Vec::with_capacity(65);
        point.push(0x04);
        point.extend_from_slice(x);
        point.extend_from_slice(y);
        let enc = EncodedPoint::from_bytes(&point).expect("point");
        let vk = VerifyingKey::from_encoded_point(&enc).expect("verifying key");

        let mut message = asrt.authenticator_data.clone();
        message.extend_from_slice(&client_data_hash(&asrt.client_data_json));
        let sig = p256::ecdsa::Signature::from_der(&asrt.signature).expect("der");
        assert!(
            vk.verify(&message, &sig).is_ok(),
            "assertion signature must verify against the registration public key"
        );

        // Second assertion bumps the counter again.
        let asrt2 = perform_assertion(
            &reg.private_key,
            "example.com",
            b"get-challenge-2",
            "https://example.com",
            asrt.sign_count,
            None,
            Some("required"),
            Some(true),
        )
        .expect("assertion 2");
        assert_eq!(asrt2.sign_count, 2);
    }

    // ── option parsing ───────────────────────────────────────────────────────

    #[test]
    fn parse_creation_options_bare_and_wrapped_and_errors() {
        let challenge = b"challenge-bytes".to_vec();
        let bare = creation_opts_json("example.com", &challenge);
        let wrapped = format!("{{\"publicKey\": {bare}}}");

        for json in [bare, wrapped] {
            let opts = parse_creation_options(&json).expect("parse");
            assert_eq!(opts.rp_id, "example.com");
            assert_eq!(opts.challenge, challenge);
            assert_eq!(opts.user_id, b"user-handle-0001");
            assert_eq!(opts.user_verification, "required");
            assert_eq!(opts.resident_key, "preferred");
            assert_eq!(opts.user_name.as_deref(), Some("alice@example.com"));
        }

        // Top-level userVerified preserved when wrapping in publicKey
        let outer_verified = format!(
            "{{\"publicKey\": {bare_json}, \"userVerified\": true}}",
            bare_json = creation_opts_json("example.com", &challenge)
        );
        let opts_outer = parse_creation_options(&outer_verified).expect("parse outer verified");
        assert!(
            opts_outer.user_verified,
            "outer userVerified must be preserved when unwrapping publicKey"
        );

        assert!(parse_creation_options("not json").is_err());
        assert!(parse_creation_options("{}").is_err()); // missing rp
        let no_user = serde_json::json!({ "rp": { "id": "x.com" }, "challenge": "YQ" }).to_string();
        assert!(parse_creation_options(&no_user).is_err()); // missing user
    }

    #[test]
    fn parse_assertion_options_defaults_and_wrapped() {
        let challenge = b"get-ch".to_vec();
        let bare = serde_json::json!({
            "rpId": "example.com",
            "challenge": URL_SAFE_NO_PAD.encode(&challenge),
            "allowCredentials": [
                { "type": "public-key", "id": URL_SAFE_NO_PAD.encode(b"cred-a") }
            ]
        })
        .to_string();

        let opts = parse_assertion_options(&bare).expect("parse");
        assert_eq!(opts.rp_id, "example.com");
        assert_eq!(opts.challenge, challenge);
        assert_eq!(opts.allow_credential_ids, vec![b"cred-a".to_vec()]);
        assert_eq!(opts.user_verification, "preferred"); // default

        let wrapped = format!("{{\"publicKey\": {bare}}}");
        let opts = parse_assertion_options(&wrapped).expect("parse wrapped");
        assert_eq!(opts.rp_id, "example.com");

        assert!(parse_assertion_options("{}").is_err()); // missing rpId
    }

    // ── response JSON ────────────────────────────────────────────────────────

    #[test]
    fn response_json_shapes() {
        let reg = perform_registration(
            &ParsedCreationOptions {
                rp_id: "example.com".into(),
                rp_name: None,
                user_id: b"u".to_vec(),
                user_name: None,
                user_display_name: None,
                challenge: b"ch".to_vec(),
                exclude_credential_ids: vec![],
                user_verification: "preferred".into(),
                resident_key: "preferred".into(),
                user_verified: true,
                prf: None,
            },
            "https://example.com",
        )
        .expect("registration");

        let reg_json: serde_json::Value = serde_json::from_str(
            &registration_response_json(
                &reg.credential_id,
                &reg.client_data_json,
                &reg.attestation_object,
                &reg.authenticator_data,
                Some(&reg.public_key_spki),
            )
            .expect("json"),
        )
        .expect("parse");
        assert_eq!(reg_json["type"], "public-key");
        assert_eq!(reg_json["id"], URL_SAFE_NO_PAD.encode(&reg.credential_id));
        assert!(!reg_json["response"]["attestationObject"]
            .as_str()
            .unwrap()
            .is_empty());
        assert!(!reg_json["response"]["authenticatorData"]
            .as_str()
            .unwrap()
            .is_empty());
        assert_eq!(reg_json["response"]["publicKeyAlgorithm"], -7);
        assert!(!reg_json["response"]["publicKey"]
            .as_str()
            .unwrap()
            .is_empty());
        assert_eq!(reg_json["response"]["transports"][0], "internal");

        let asrt = perform_assertion(
            &reg.private_key,
            "example.com",
            b"ch2",
            "https://example.com",
            0,
            None,
            Some("required"),
            Some(true),
        )
        .expect("assertion");
        let asrt_json: serde_json::Value = serde_json::from_str(
            &assertion_response_json(
                &reg.credential_id,
                &asrt.client_data_json,
                &asrt.authenticator_data,
                &asrt.signature,
                Some(b"user-handle"),
            )
            .expect("json"),
        )
        .expect("parse");
        assert_eq!(asrt_json["type"], "public-key");
        assert_eq!(
            asrt_json["response"]["userHandle"],
            URL_SAFE_NO_PAD.encode(b"user-handle")
        );
        assert!(asrt_json["response"]["signature"].as_str().is_some());
    }

    // ── session-level roundtrip (real vault) ─────────────────────────────────

    #[test]
    fn session_register_discover_authenticate_roundtrip() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(path.clone());
        create_vault(path.clone(), b"pw1234567890".to_vec()).expect("create");
        unlock_vault(path.clone(), b"pw1234567890".to_vec()).expect("unlock");

        let folder = add_folder("Passkeys".to_string(), None).expect("folder");
        let challenge = b"challenge-1".to_vec();
        let opts = creation_opts_json("example.com", &challenge);

        // Register a new standalone passkey.
        let reg = register_passkey(
            "https://example.com".to_string(),
            opts.clone(),
            None,
            Some(folder.clone()),
        )
        .expect("register_passkey");
        assert!(!reg.record_uuid.is_empty());

        // The record exists, is Passkey-typed, and holds the credential.
        let record = get_record(reg.record_uuid.clone()).expect("get");
        assert_eq!(record.record_type, RecordType::Passkey);
        let pk = record.passkey.expect("passkey stored");
        assert_eq!(pk.rp_id, "example.com");
        assert_eq!(pk.sign_count, 0);
        assert!(pk.discoverable, "residentKey preferred → discoverable");
        assert_eq!(pk.transports, vec!["internal".to_string()]);
        assert_eq!(record.folder_uuid.as_deref(), Some(folder.as_str()));
        assert_eq!(record.url.as_deref(), Some("https://example.com"));

        // Discovery lists it.
        let found = discover_passkeys("example.com".to_string()).expect("discover");
        assert_eq!(found.len(), 1);
        assert_eq!(found[0].record_uuid, reg.record_uuid);
        assert_eq!(found[0].credential_id, pk.credential_id);
        // A different rp finds nothing.
        assert!(discover_passkeys("other.example".to_string())
            .expect("discover other")
            .is_empty());

        // Authenticate: counter increments and the response parses.
        let allow = serde_json::json!({
            "rpId": "example.com",
            "challenge": URL_SAFE_NO_PAD.encode(b"challenge-2"),
            "allowCredentials": [
                { "type": "public-key", "id": pk.credential_id.clone() }
            ],
            "userVerification": "required",
            "userVerified": true
        })
        .to_string();
        let asrt = authenticate_passkey(
            "https://example.com".to_string(),
            allow,
            pk.credential_id.clone(),
            None,
        )
        .expect("authenticate_passkey");
        assert_eq!(asrt.sign_count, 1);
        assert_eq!(asrt.record_uuid, reg.record_uuid);

        let asrt_json: serde_json::Value =
            serde_json::from_str(&asrt.response_json).expect("response json");
        assert_eq!(asrt_json["type"], "public-key");

        // Counter was persisted.
        let record = get_record(reg.record_uuid.clone()).expect("get after");
        assert_eq!(record.passkey.expect("pk").sign_count, 1);

        // A second authentication bumps it again.
        let asrt2 = authenticate_passkey(
            "https://example.com".to_string(),
            serde_json::json!({
                "rpId": "example.com",
                "challenge": URL_SAFE_NO_PAD.encode(b"challenge-3"),
                "userVerified": true
            })
            .to_string(),
            pk.credential_id.clone(),
            None,
        )
        .expect("authenticate 2");
        assert_eq!(asrt2.sign_count, 2);
    }

    #[test]
    fn session_import_bitwarden_passkey_authenticates() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(path.clone());
        create_vault(path.clone(), b"pw1234567890".to_vec()).expect("create");
        unlock_vault(path.clone(), b"pw1234567890".to_vec()).expect("unlock");

        // A Bitwarden plaintext export: a login carrying its passkey as a
        // raw scalar (the `keyValue` shapes exports use vary; the parser
        // accepts raw, SEC1 and PKCS8 — see the importer unit tests).
        let scalar = [42u8; 32];
        let credential_id = URL_SAFE_NO_PAD.encode(b"imported-credential-01");
        let payload = serde_json::json!({
            "encrypted": false,
            "items": [{
                "type": 1,
                "name": "Example",
                "login": {
                    "username": "ada",
                    "password": "hunter2",
                    "uris": [{ "uri": "https://example.com" }],
                    "fido2Credentials": [{
                        "credentialId": credential_id.clone(),
                        "keyCurve": "P-256",
                        "keyValue": crate::vault::fido2::b64u_encode(&scalar),
                        "rpId": "example.com",
                        "rpName": "Example",
                        "userName": "ada@example.com",
                        "counter": "3",
                        "discoverable": "true"
                    }]
                }
            }]
        })
        .to_string();

        let result = import_vault_records(
            payload.into_bytes(),
            crate::api::types::ImportFormat::BitwardenJson,
        )
        .expect("import");
        assert_eq!(result.imported_count, 1, "errors: {:?}", result.errors);

        // The stored record is a login that holds the credential.
        let items = list_records().expect("list");
        assert_eq!(items.len(), 1);
        let record = get_record(items[0].uuid.clone()).expect("get");
        assert_eq!(record.record_type, RecordType::Login);
        assert_eq!(record.password, "hunter2");
        let pk = record.passkey.expect("passkey stored");
        assert_eq!(pk.credential_id, credential_id);
        assert_eq!(pk.rp_id, "example.com");
        assert_eq!(pk.private_key, crate::vault::fido2::b64u_encode(&scalar));
        assert_eq!(pk.sign_count, 3);
        assert!(pk.discoverable);

        // The session accepts the imported credential and bumps its counter.
        let asrt = authenticate_passkey(
            "https://example.com".to_string(),
            serde_json::json!({
                "rpId": "example.com",
                "challenge": URL_SAFE_NO_PAD.encode(b"import-challenge"),
                "allowCredentials": [
                    { "type": "public-key", "id": pk.credential_id.clone() }
                ],
                "userVerification": "required",
                "userVerified": true
            })
            .to_string(),
            pk.credential_id.clone(),
            None,
        )
        .expect("authenticate imported credential");
        assert_eq!(asrt.sign_count, 4);
        assert_eq!(asrt.record_uuid, record.uuid);

        // The imported scalar signs, and the derived public half verifies —
        // the key material survived the import byte for byte.
        let out = perform_assertion(
            &scalar,
            "example.com",
            b"verify-challenge",
            "https://example.com",
            4,
            None,
            Some("required"),
            Some(true),
        )
        .expect("assertion from imported scalar");
        let cose = crate::vault::fido2::b64u_decode(&pk.public_key_cose).expect("cose");
        let x = &cose[10..42];
        let y = &cose[45..77];
        let mut point = Vec::with_capacity(65);
        point.push(0x04);
        point.extend_from_slice(x);
        point.extend_from_slice(y);
        let enc = EncodedPoint::from_bytes(&point).expect("point");
        let vk = VerifyingKey::from_encoded_point(&enc).expect("verifying key");
        let mut message = out.authenticator_data.clone();
        message.extend_from_slice(&client_data_hash(&out.client_data_json));
        let sig = p256::ecdsa::Signature::from_der(&out.signature).expect("der");
        assert!(
            vk.verify(&message, &sig).is_ok(),
            "imported key must sign an assertion its own COSE half verifies"
        );
    }

    #[test]
    fn session_register_excludes_existing_and_enforces_folder() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(path.clone());
        create_vault(path.clone(), b"pw1234567890".to_vec()).expect("create");
        unlock_vault(path.clone(), b"pw1234567890".to_vec()).expect("unlock");

        let folder = add_folder("Passkeys".to_string(), None).expect("folder");
        let reg = register_passkey(
            "https://example.com".to_string(),
            creation_opts_json("example.com", b"c1"),
            None,
            Some(folder.clone()),
        )
        .expect("first register");

        let cred_id = get_record(reg.record_uuid.clone())
            .expect("get")
            .passkey
            .expect("pk")
            .credential_id;

        // excludeCredentials carrying the existing credential → refused.
        let mut opts = serde_json::json!({
            "rp": { "id": "example.com", "name": "Example RP" },
            "user": {
                "id": URL_SAFE_NO_PAD.encode(b"user-handle-0001"),
                "name": "alice@example.com",
                "displayName": "Alice"
            },
            "challenge": URL_SAFE_NO_PAD.encode(b"c2"),
            "excludeCredentials": [
                { "type": "public-key", "id": cred_id.clone() }
            ]
        });
        // Reuse the helper by inserting excludeCredentials manually.
        opts["excludeCredentials"] = serde_json::json!([
            { "type": "public-key", "id": cred_id.clone() }
        ]);
        let excluded = register_passkey(
            "https://example.com".to_string(),
            opts.to_string(),
            None,
            Some(folder.clone()),
        );
        assert!(
            matches!(excluded, Err(NexxError::InvalidRecord(_))),
            "excludeCredentials must refuse a duplicate, got: {excluded:?}"
        );

        // A non-existent folder must be refused (nothing outside a folder).
        let bad_folder = register_passkey(
            "https://example.com".to_string(),
            creation_opts_json("other.example", b"c3"),
            None,
            Some("no-such-folder".to_string()),
        );
        assert!(
            matches!(bad_folder, Err(NexxError::FolderNotFound)),
            "unknown folder must be FolderNotFound, got: {bad_folder:?}"
        );
    }

    #[test]
    fn session_authenticate_rejects_wrong_rp_and_disallowed_credential() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(path.clone());
        create_vault(path.clone(), b"pw1234567890".to_vec()).expect("create");
        unlock_vault(path.clone(), b"pw1234567890".to_vec()).expect("unlock");

        let folder = add_folder("Passkeys".to_string(), None).expect("folder");
        register_passkey(
            "https://example.com".to_string(),
            creation_opts_json("example.com", b"c1"),
            None,
            Some(folder),
        )
        .expect("register");
        let cred_id = discover_passkeys("example.com".to_string())
            .expect("discover")
            .remove(0)
            .credential_id;

        // Wrong rpId for this credential → not found.
        let wrong_rp = authenticate_passkey(
            "https://example.com".to_string(),
            serde_json::json!({
                "rpId": "other.example",
                "challenge": URL_SAFE_NO_PAD.encode(b"c"),
            })
            .to_string(),
            cred_id.clone(),
            None,
        );
        assert!(matches!(wrong_rp, Err(NexxError::RecordNotFound)));

        // allowCredentials naming a different credential → not found.
        let disallowed = authenticate_passkey(
            "https://example.com".to_string(),
            serde_json::json!({
                "rpId": "example.com",
                "challenge": URL_SAFE_NO_PAD.encode(b"c"),
                "allowCredentials": [
                    { "type": "public-key", "id": URL_SAFE_NO_PAD.encode(b"other-cred") }
                ],
            })
            .to_string(),
            cred_id.clone(),
            None,
        );
        assert!(matches!(disallowed, Err(NexxError::RecordNotFound)));
    }

    #[test]
    fn session_attach_passkey_to_existing_login_preserves_payload() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(path.clone());
        create_vault(path.clone(), b"pw1234567890".to_vec()).expect("create");
        unlock_vault(path.clone(), b"pw1234567890".to_vec()).expect("unlock");

        let folder = add_folder("Work".to_string(), None).expect("folder");
        let login_uuid = add_record(NewRecord {
            title: "GitHub".to_string(),
            username: "alice".to_string(),
            password: "s3cret!".to_string(),
            url: Some("https://github.com".to_string()),
            folder_uuid: Some(folder.clone()),
            ..Default::default()
        })
        .expect("login");

        // Attach a passkey to the existing login record.
        let reg = register_passkey(
            "https://github.com".to_string(),
            creation_opts_json("github.com", b"c1"),
            Some(login_uuid.clone()),
            None,
        )
        .expect("attach");

        let record = get_record(login_uuid.clone()).expect("get");
        assert_eq!(reg.record_uuid, login_uuid);
        assert_eq!(record.record_type, RecordType::Login);
        assert_eq!(record.username, "alice");
        assert!(record.login.is_some(), "login payload preserved");
        assert!(record.passkey.is_some(), "passkey attached");

        // A second attach to the same record must be refused.
        let again = register_passkey(
            "https://github.com".to_string(),
            creation_opts_json("github.com", b"c2"),
            Some(login_uuid.clone()),
            None,
        );
        assert!(
            matches!(again, Err(NexxError::InvalidRecord(_))),
            "double attach must be refused, got: {again:?}"
        );
    }

    #[test]
    fn assertion_with_explicit_client_data_hash_verifies() {
        let reg = perform_registration(
            &ParsedCreationOptions {
                rp_id: "webauthn.io".into(),
                rp_name: Some("WebAuthn.io".into()),
                user_id: b"test-user".to_vec(),
                user_name: Some("bob".into()),
                user_display_name: Some("Bob".into()),
                challenge: b"browser-challenge".to_vec(),
                exclude_credential_ids: vec![],
                user_verification: "preferred".into(),
                resident_key: "preferred".into(),
                user_verified: true,
                prf: None,
            },
            "https://webauthn.io",
        )
        .expect("registration");

        // Simulate browser-provided clientDataHash (e.g. Android Credential Manager).
        let browser_client_data_json = b"{\"type\":\"webauthn.get\",\"challenge\":\"browser-challenge\",\"origin\":\"https://webauthn.io\",\"androidPackageName\":\"org.chromium.chrome\"}";
        let browser_hash: [u8; 32] = client_data_hash(browser_client_data_json);

        let asrt = perform_assertion(
            &reg.private_key,
            "webauthn.io",
            b"browser-challenge",
            "https://webauthn.io",
            0,
            Some(&browser_hash),
            Some("required"),
            Some(true),
        )
        .expect("assertion with client_data_hash");

        let cose = &reg.public_key_cose;
        let x = &cose[10..42];
        let y = &cose[45..77];
        let mut point = Vec::with_capacity(65);
        point.push(0x04);
        point.extend_from_slice(x);
        point.extend_from_slice(y);
        let enc = EncodedPoint::from_bytes(&point).expect("point");
        let vk = VerifyingKey::from_encoded_point(&enc).expect("verifying key");

        // The RP verifies signature against its own SHA-256(clientDataJSON) = browser_hash.
        let mut message = asrt.authenticator_data.clone();
        message.extend_from_slice(&browser_hash);
        let sig = p256::ecdsa::Signature::from_der(&asrt.signature).expect("der");
        assert!(
            vk.verify(&message, &sig).is_ok(),
            "assertion signature must verify against browser clientDataHash"
        );
    }

    #[test]
    fn origin_validation_rules() {
        assert!(validate_origin_matches_rpid("https://example.com", "example.com").is_ok());
        assert!(validate_origin_matches_rpid("https://example.com/", "example.com").is_ok());
        assert!(validate_origin_matches_rpid("https://sub.example.com", "example.com").is_ok());
        assert!(validate_origin_matches_rpid("http://localhost:8080", "localhost").is_ok());
        assert!(validate_origin_matches_rpid("http://127.0.0.1:3000", "127.0.0.1").is_ok());
        assert!(validate_origin_matches_rpid("http://[::1]:8080", "localhost").is_ok());
        assert!(validate_origin_matches_rpid("https://example.com.", "example.com").is_ok());
        assert!(validate_origin_matches_rpid(
            "android:apk-key-hash:abcdef1234567890abcdef1234567890abcdef123",
            "example.com"
        )
        .is_ok());

        // Invalid android:apk-key-hash rejected
        assert!(validate_origin_matches_rpid("android:apk-key-hash:short", "example.com").is_err());
        assert!(validate_origin_matches_rpid(
            "android:apk-key-hash:invalid!char!fingerprint!123456789012345",
            "example.com"
        )
        .is_err());

        // Multiple trailing slashes rejected
        assert!(validate_origin_matches_rpid("https://example.com//", "example.com").is_err());
        assert!(validate_origin_matches_rpid("https://example.com///", "example.com").is_err());

        // Malformed IPv6 literal rejected
        assert!(validate_origin_matches_rpid("http://[not-an-ip]:8080", "localhost").is_err());

        // Insecure remote HTTP origins are rejected
        assert!(validate_origin_matches_rpid("http://example.com", "example.com").is_err());
        assert!(
            validate_origin_matches_rpid("http://sub.example.com:8080", "example.com").is_err()
        );
        assert!(validate_origin_matches_rpid("http://[2001:db8::1]:8080", "example.com").is_err());
        // Userinfo injection is rejected
        assert!(validate_origin_matches_rpid("https://user@example.com", "example.com").is_err());
        // Malformed port is rejected
        assert!(validate_origin_matches_rpid("https://example.com:abc", "example.com").is_err());
        // Path, query, and fragment in origin are rejected
        assert!(validate_origin_matches_rpid("https://example.com/path", "example.com").is_err());
        assert!(
            validate_origin_matches_rpid("https://example.com?query=1", "example.com").is_err()
        );
        assert!(
            validate_origin_matches_rpid("https://example.com#fragment", "example.com").is_err()
        );
        assert!(validate_origin_matches_rpid("https://notexample.com", "example.com").is_err());
        assert!(validate_origin_matches_rpid("https://attacker.com", "example.com").is_err());
        assert!(validate_origin_matches_rpid("javascript:alert(1)", "example.com").is_err());
    }

    #[test]
    fn user_verification_discouraged_clears_flag() {
        let reg = perform_registration(
            &ParsedCreationOptions {
                rp_id: "example.com".into(),
                rp_name: Some("Example".into()),
                user_id: b"user-handle".to_vec(),
                user_name: Some("alice".into()),
                user_display_name: Some("Alice".into()),
                challenge: b"reg-challenge".to_vec(),
                exclude_credential_ids: vec![],
                user_verification: "discouraged".into(),
                resident_key: "preferred".into(),
                user_verified: false,
                prf: None,
            },
            "https://example.com",
        )
        .expect("registration");

        // FLAG_UV (0x04) must NOT be set when discouraged
        assert_eq!(reg.authenticator_data[32] & FLAG_UV, 0);

        let asrt = perform_assertion(
            &reg.private_key,
            "example.com",
            b"get-challenge",
            "https://example.com",
            0,
            None,
            Some("discouraged"),
            Some(false),
        )
        .expect("assertion");

        assert_eq!(asrt.authenticator_data[32] & FLAG_UV, 0);
    }

    #[test]
    fn user_verification_required_enforcement() {
        // Required user verification fails if user_verified is false
        let reg_err = perform_registration(
            &ParsedCreationOptions {
                rp_id: "example.com".into(),
                rp_name: Some("Example".into()),
                user_id: b"user-handle".to_vec(),
                user_name: Some("alice".into()),
                user_display_name: Some("Alice".into()),
                challenge: b"reg-challenge".to_vec(),
                exclude_credential_ids: vec![],
                user_verification: "required".into(),
                resident_key: "preferred".into(),
                user_verified: false,
                prf: None,
            },
            "https://example.com",
        );
        assert!(
            reg_err.is_err(),
            "registration must fail when UV required but unverified"
        );

        let valid_reg = perform_registration(
            &ParsedCreationOptions {
                rp_id: "example.com".into(),
                rp_name: Some("Example".into()),
                user_id: b"user-handle".to_vec(),
                user_name: Some("alice".into()),
                user_display_name: Some("Alice".into()),
                challenge: b"reg-challenge".to_vec(),
                exclude_credential_ids: vec![],
                user_verification: "preferred".into(),
                resident_key: "preferred".into(),
                user_verified: false,
                prf: None,
            },
            "https://example.com",
        )
        .expect("preferred with user_verified=false should succeed without UV flag");
        assert_eq!(valid_reg.authenticator_data[32] & FLAG_UV, 0);

        let asrt_err = perform_assertion(
            &valid_reg.private_key,
            "example.com",
            b"get-challenge",
            "https://example.com",
            0,
            None,
            Some("required"),
            Some(false),
        );
        assert!(
            asrt_err.is_err(),
            "assertion must fail when UV required but unverified"
        );

        let asrt_preferred = perform_assertion(
            &valid_reg.private_key,
            "example.com",
            b"get-challenge",
            "https://example.com",
            0,
            None,
            Some("preferred"),
            Some(false),
        )
        .expect("preferred assertion with user_verified=false should succeed");
        assert_eq!(asrt_preferred.authenticator_data[32] & FLAG_UV, 0);

        // Raw options without explicit userVerified field default to user_verified = false
        let raw_opts_json = r#"{"rp":{"id":"example.com"},"user":{"id":"dXNlcg"},"challenge":"Y2hhbGxlbmdl","pubKeyCredParams":[],"authenticatorSelection":{"userVerification":"required"}}"#;
        let parsed = parse_creation_options(raw_opts_json).expect("parse options");
        assert!(
            !parsed.user_verified,
            "absence of userVerified field MUST default to false"
        );
        let reg_from_raw = perform_registration(&parsed, "https://example.com");
        assert!(
            reg_from_raw.is_err(),
            "registration with required UV but omitted userVerified must fail"
        );
    }

    #[test]
    fn aaguid_string_matches_bytes() {
        use crate::vault::fido2::{AAGUID, AAGUID_STR};
        let hex: String = AAGUID.iter().map(|b| format!("{b:02x}")).collect();
        assert_eq!(AAGUID_STR.replace('-', ""), hex);
        assert_ne!(AAGUID, [0u8; 16]);
    }

    // ── PRF (WebAuthn prf over hmac-secret) ──────────────────────────────────

    fn b64u(bytes: &[u8]) -> String {
        URL_SAFE_NO_PAD.encode(bytes)
    }

    #[test]
    fn prf_output_matches_reference() {
        // Computed independently: HMAC-SHA256(0..32, SHA-256("WebAuthn PRF\0" ‖ input)).
        let secret: Vec<u8> = (0u8..32).collect();
        let out = prf_output(&secret, b"nexxpass-test").expect("prf");
        let hex: String = out.iter().map(|b| format!("{b:02x}")).collect();
        assert_eq!(
            hex,
            "9bc8b557413fefef5a0cd4ff646c44b57233418bc4bfc2a11af06817501f6f1d"
        );
        // A different input or secret gives a different output.
        assert_ne!(out, prf_output(&secret, b"other").unwrap());
        assert_ne!(out, prf_output(&[7u8; 32], b"nexxpass-test").unwrap());
    }

    #[test]
    fn prf_request_parsing_and_credential_precedence() {
        let cred = b"cred-a".to_vec();
        let opts = parse_assertion_options(
            &serde_json::json!({
                "rpId": "example.com",
                "challenge": b64u(b"c"),
                "extensions": { "prf": {
                    "eval": { "first": b64u(b"general") },
                    "evalByCredential": {
                        b64u(&cred): { "first": b64u(b"one"), "second": b64u(b"two") }
                    }
                }}
            })
            .to_string(),
        )
        .expect("parse");
        let prf = opts.prf.expect("prf requested");
        let mine = prf.inputs_for(&cred).expect("per-credential inputs");
        assert_eq!(mine.first, b"one");
        assert_eq!(mine.second.as_deref(), Some(&b"two"[..]));
        assert_eq!(prf.inputs_for(b"someone-else").unwrap().first, b"general");

        // No extension → None; a bad evalByCredential key is an error.
        let none = parse_assertion_options(
            &serde_json::json!({ "rpId": "example.com", "challenge": b64u(b"c") }).to_string(),
        )
        .unwrap();
        assert!(none.prf.is_none());
        assert!(parse_assertion_options(
            &serde_json::json!({
                "rpId": "example.com",
                "challenge": b64u(b"c"),
                "extensions": { "prf": { "evalByCredential": { "!!": { "first": b64u(b"x") } } } }
            })
            .to_string()
        )
        .is_err());
    }

    #[test]
    fn prf_results_need_user_verification() {
        let req = PrfRequest {
            eval: Some(PrfEval {
                first: b"in".to_vec(),
                second: None,
            }),
            eval_by_credential: vec![],
        };
        let secret = [3u8; 32];
        // Create: enabled is reported either way; results only with UV.
        let with_uv = creation_extension_results(Some(&req), &secret, b"id", true).unwrap();
        assert_eq!(with_uv["prf"]["enabled"], true);
        assert!(with_uv["prf"]["results"]["first"].is_string());
        let no_uv = creation_extension_results(Some(&req), &secret, b"id", false).unwrap();
        assert_eq!(no_uv["prf"]["enabled"], true);
        assert!(no_uv["prf"].get("results").is_none());
        // Not asked → nothing.
        assert_eq!(
            creation_extension_results(None, &secret, b"id", true).unwrap(),
            serde_json::json!({})
        );
        // Assertion: no UV, no secret, or not asked → empty.
        assert_eq!(
            assertion_extension_results(Some(&req), Some(&secret), b"id", false).unwrap(),
            serde_json::json!({})
        );
        assert_eq!(
            assertion_extension_results(Some(&req), None, b"id", true).unwrap(),
            serde_json::json!({})
        );
        let ok = assertion_extension_results(Some(&req), Some(&secret), b"id", true).unwrap();
        assert_eq!(
            ok["prf"]["results"]["first"],
            b64u(&prf_output(&secret, b"in").unwrap())
        );
    }

    #[test]
    fn session_prf_is_stable_and_survives_edits() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(path.clone());
        create_vault(path.clone(), b"pw1234567890".to_vec()).expect("create");
        unlock_vault(path.clone(), b"pw1234567890".to_vec()).expect("unlock");
        let folder = add_folder("Passkeys".to_string(), None).expect("folder");

        let mut opts: serde_json::Value =
            serde_json::from_str(&creation_opts_json("example.com", b"c1")).unwrap();
        opts["extensions"] = serde_json::json!({ "prf": { "eval": { "first": b64u(b"salt-1") } } });
        let reg = register_passkey(
            "https://example.com".into(),
            opts.to_string(),
            None,
            Some(folder),
        )
        .expect("register");
        let reg_json: serde_json::Value = serde_json::from_str(&reg.response_json).unwrap();
        assert_eq!(reg_json["clientExtensionResults"]["prf"]["enabled"], true);
        let at_create = reg_json["clientExtensionResults"]["prf"]["results"]["first"].clone();
        assert!(at_create.is_string());

        let record = get_record(reg.record_uuid.clone()).unwrap();
        let cred_id = record.passkey.as_ref().unwrap().credential_id.clone();
        let assert_prf = |challenge: &[u8], verified: bool| -> serde_json::Value {
            let asrt = authenticate_passkey(
                "https://example.com".into(),
                serde_json::json!({
                    "rpId": "example.com",
                    "challenge": b64u(challenge),
                    "userVerification": "preferred",
                    "userVerified": verified,
                    "extensions": { "prf": { "eval": { "first": b64u(b"salt-1") } } }
                })
                .to_string(),
                cred_id.clone(),
                None,
            )
            .expect("authenticate");
            let v: serde_json::Value = serde_json::from_str(&asrt.response_json).unwrap();
            v["clientExtensionResults"].clone()
        };

        // Same input → same output as at create, every time.
        assert_eq!(
            assert_prf(b"c2", true)["prf"]["results"]["first"],
            at_create
        );
        // Without user verification the site gets nothing.
        assert_eq!(assert_prf(b"c3", false), serde_json::json!({}));

        // Editing the record from the app (whose projection has no PRF
        // secrets) must not change the outputs.
        let mut edited = get_record(reg.record_uuid.clone()).unwrap();
        edited.title = "Renamed".into();
        update_record(edited).expect("update");
        assert_eq!(
            assert_prf(b"c4", true)["prf"]["results"]["first"],
            at_create
        );
    }

    #[test]
    fn cxf_round_trips_prf_secrets() {
        let with_uv = b64u(&[1u8; 32]);
        let without_uv = b64u(&[2u8; 32]);
        let pk = crate::vault::records::PasskeyData {
            credential_id: b64u(b"cred"),
            rp_id: "example.com".into(),
            private_key: b64u(&[5u8; 32]),
            public_key_cose: String::new(),
            rp_name: None,
            user_id: None,
            user_name: None,
            user_display_name: None,
            sign_count: 0,
            discoverable: true,
            transports: vec!["internal".into()],
            prf_cred_with_uv: Some(with_uv.clone()),
            prf_cred_without_uv: Some(without_uv.clone()),
        };
        let exported = crate::vault::cxf::passkey_cred_for_test(&pk).expect("export");
        assert_eq!(
            exported["fido2Extensions"]["hmacCredentials"]["algorithm"],
            "hmac-sha256"
        );
        let back = crate::vault::cxf::parse_passkey_for_test(&exported).expect("import");
        assert_eq!(back.prf_cred_with_uv.as_deref(), Some(with_uv.as_str()));
        assert_eq!(
            back.prf_cred_without_uv.as_deref(),
            Some(without_uv.as_str())
        );

        // A secret of the wrong size is dropped rather than kept.
        let mut bad = exported.clone();
        bad["fido2Extensions"]["hmacCredentials"]["credWithUV"] =
            serde_json::json!(b64u(&[1u8; 16]));
        assert!(crate::vault::cxf::parse_passkey_for_test(&bad)
            .unwrap()
            .prf_cred_with_uv
            .is_none());
    }

    #[test]
    fn creation_is_refused_when_the_site_does_not_accept_es256() {
        let with_params = |params: serde_json::Value| {
            let mut v: serde_json::Value =
                serde_json::from_str(&creation_opts_json("example.com", b"challenge-bytes"))
                    .unwrap();
            v["pubKeyCredParams"] = params;
            parse_creation_options(&v.to_string())
        };
        // No list, or an empty one, is the WebAuthn default (ES256, RS256).
        assert!(parse_creation_options(&creation_opts_json("example.com", b"c")).is_ok());
        assert!(with_params(serde_json::json!([])).is_ok());
        assert!(with_params(serde_json::json!([
            { "type": "public-key", "alg": -257 },
            { "type": "public-key", "alg": -7 }
        ]))
        .is_ok());
        for only in [
            serde_json::json!([{ "type": "public-key", "alg": -257 }]),
            serde_json::json!([{ "type": "public-key", "alg": -8 }]),
            serde_json::json!([{ "type": "other", "alg": -7 }]),
        ] {
            assert!(
                matches!(with_params(only.clone()), Err(NexxError::InvalidRecord(_))),
                "{only}"
            );
        }
    }
}
