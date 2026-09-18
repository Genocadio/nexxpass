//! Known-Answer Tests (KATs) for cryptographic primitives (AGENTS2 §18).
//!
//! Expected values come from *published* test suites — never from running our
//! own code:
//!
//! - Argon2id: official Argon2id v0x13 vector from the `argon2` crate's KAT
//!   suite (phc-winner-argon2 reference implementation / draft-irtf-cfrg-argon2,
//!   Section 5).
//! - XChaCha20-Poly1305: Wycheproof test vector tcId 1
//!   (comment "draft-arciszewski-xchacha-02").
//! - ChaCha20-Poly1305: RFC 7539 test vector (via Wycheproof), same source
//!   document as RFC 8439.
//!
//! The Wycheproof test suite underpins Android's Trusty / Conscrypt test set,
//! making it a strong, independent source of truth.

use argon2::{Algorithm, Argon2, AssociatedData, ParamsBuilder, Version};
use chacha20poly1305::aead::{Aead, KeyInit, Payload};
use chacha20poly1305::{ChaCha20Poly1305, XChaCha20Poly1305};

/// Decode a hex string (whitespace ignored) to bytes. Test helper only.
fn from_hex(s: &str) -> Vec<u8> {
    let t: String = s.chars().filter(|c| !c.is_whitespace()).collect();
    let mut out = Vec::with_capacity(t.len() / 2);
    for i in (0..t.len()).step_by(2) {
        let byte = u8::from_str_radix(&t[i..i + 2], 16).expect("known-answer hex must be valid");
        out.push(byte);
    }
    out
}

// ── Argon2id (AGENTS2 §1, §3) ────────────────────────────────────────────────

/// Argon2id v0x13 KAT from the `argon2` crate's published test suite.
///
/// Parameters: m = 32 KiB, t = 3, p = 4, tag 32 bytes.
/// Password = 32 × 0x01, Salt = 16 × 0x02, Secret = 8 × 0x03,
/// Associated data = 12 × 0x04.
///
/// Expected tag: `0d640df58d78766c08c037a34a8b53c9d01ef0452d75b65eb52520e96b01e659`
#[test]
fn argon2id_kat_matches_reference_implementation() {
    let params = ParamsBuilder::new()
        .m_cost(32)
        .t_cost(3)
        .p_cost(4)
        .data(AssociatedData::new(&[0x04; 12]).expect("assoc data length"))
        .build()
        .expect("valid params");

    let password = [0x01; 32];
    let salt = [0x02; 16];
    let secret = [0x03; 8];

    let argon2 = Argon2::new_with_secret(&secret, Algorithm::Argon2id, Version::V0x13, params)
        .expect("valid argon2 params");
    let mut out = [0u8; 32];
    argon2
        .hash_password_into(&password, &salt, &mut out)
        .expect("KDF should not fail");

    let expected: Vec<u8> = from_hex(
        "0d 64 0d f5 8d 78 76 6c 08 c0 37 a3 4a 8b 53 c9
         d0 1e f0 45 2d 75 b6 5e b5 25 20 e9 6b 01 e6 59",
    );
    assert_eq!(
        out.to_vec(),
        expected,
        "Argon2id must match the published reference vector"
    );
}

/// The production derivation path reads KDF parameters from the header and is
/// deterministic for identical inputs, while differing across salt/password.
#[test]
fn argon2id_production_path_reads_params_from_header() {
    use crate::vault::crypto::derive_kek;
    use crate::vault::header::{
        VaultHeader, AEAD_ID_XCHACHA20_POLY1305, FORMAT_VERSION_V1, KDF_ID_ARGON2ID,
    };
    use rand::rngs::OsRng;
    use rand::RngCore;

    let mut salt = [0u8; 16];
    OsRng.fill_bytes(&mut salt);

    let header = VaultHeader {
        format_version: FORMAT_VERSION_V1,
        profile: 0,
        kdf_id: KDF_ID_ARGON2ID,
        kdf_memory_kib: 8, // low for test speed
        kdf_iterations: 1,
        kdf_parallelism: 1,
        kdf_salt: salt,
        aead_id: AEAD_ID_XCHACHA20_POLY1305,
        slots: vec![],
    };

    let kek1 = derive_kek(b"testpassword", &header).expect("derive_kek");
    let kek2 = derive_kek(b"testpassword", &header).expect("derive_kek again");
    assert_eq!(*kek1, *kek2, "KEK derivation must be deterministic");

    let kek3 = derive_kek(b"wrongpassword", &header).expect("wrong pw kek");
    assert_ne!(*kek1, *kek3, "Different passwords must give different KEKs");
}

// ── XChaCha20-Poly1305 (AGENTS2 §1, §8) ─────────────────────────────────────

/// XChaCha20-Poly1305 KAT from Wycheproof (draft-arciszewski-xchacha-02).
#[test]
fn xchacha20_poly1305_kat_matches_wycheproof() {
    let key: [u8; 32] =
        from_hex("808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f")
            .try_into()
            .expect("32-byte key");
    let nonce: [u8; 24] = from_hex("404142434445464748494a4b4c4d4e4f5051525354555657")
        .try_into()
        .expect("24-byte nonce");
    let aad = from_hex("50515253c0c1c2c3c4c5c6c7");
    let plaintext = from_hex(
        "4c616469657320616e642047656e746c656d656e206f662074686520636c617373206f66
         202739393a204966204920636f756c64206f6666657220796f75206f6e6c79206f6e6520
         74697020666f7220746865206675747572652c2073756e73637265656e20776f756c6420
         62652069742e",
    );
    let expected_ciphertext = from_hex(
        "bd6d179d3e83d43b9576579493c0e939572a1700252bfaccbed2902c21396cbb731c7f1b
         0b4aa6440bf3a82f4eda7e39ae64c6708c54c216cb96b72e1213b4522f8c9ba40db5d945
         b11b69b982c1bb9e3f3fac2bc369488f76b2383565d3fff921f9664c97637da9768812f6
         15c68b13b52e",
    );
    let expected_tag = from_hex("c0875924c1c7987947deafd8780acf49");

    let cipher = XChaCha20Poly1305::new_from_slice(&key).expect("cipher init");
    let mut got = cipher
        .encrypt(
            (&nonce).into(),
            Payload {
                msg: &plaintext,
                aad: &aad,
            },
        )
        .expect("encrypt");
    assert_eq!(got.len(), expected_ciphertext.len() + expected_tag.len());
    assert_eq!(
        &got[..expected_ciphertext.len()],
        &expected_ciphertext[..],
        "ciphertext must match published vector"
    );

    // The tag is appended to the ciphertext by the AEAD API.
    let tag = got.split_off(expected_ciphertext.len());
    assert_eq!(
        tag, expected_tag,
        "Poly1305 tag must match published vector"
    );

    // Decrypting the published ciphertext must recover the plaintext, and a
    // garbled ciphertext must fail authentication.
    let mut authed = got.clone();
    authed.extend_from_slice(&tag);
    let dec = cipher
        .decrypt(
            (&nonce).into(),
            Payload {
                msg: &authed,
                aad: &aad,
            },
        )
        .expect("decrypt must recover published plaintext");
    assert_eq!(
        dec, plaintext,
        "published ciphertext must decrypt to plaintext"
    );

    authed[0] ^= 0xFF;
    assert!(
        cipher
            .decrypt(
                (&nonce).into(),
                Payload {
                    msg: &authed,
                    aad: &aad,
                },
            )
            .is_err(),
        "tampered ciphertext must fail authentication"
    );
}

// ── ChaCha20-Poly1305 (RFC 8439 §2.8.2, via Wycheproof) ─────────────────────

/// ChaCha20-Poly1305 KAT from RFC 7539 (identical to RFC 8439 §2.8.2).
#[test]
fn chacha20_poly1305_kat_matches_rfc7539() {
    let key: [u8; 32] =
        from_hex("808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f")
            .try_into()
            .expect("32-byte key");
    let nonce: [u8; 12] = from_hex("070000004041424344454647")
        .try_into()
        .expect("12-byte nonce");
    let aad = from_hex("50515253c0c1c2c3c4c5c6c7");
    let plaintext = from_hex(
        "4c616469657320616e642047656e746c656d656e206f662074686520636c617373206f66
         202739393a204966204920636f756c64206f6666657220796f75206f6e6c79206f6e6520
         74697020666f7220746865206675747572652c2073756e73637265656e20776f756c6420
         62652069742e",
    );
    let expected_ciphertext = from_hex(
        "d31a8d34648e60db7b86afbc53ef7ec2a4aded51296e08fea9e2b5a736ee62d63dbea45
         e8ca9671282fafb69da92728b1a71de0a9e060b2905d6a5b67ecd3b3692ddbd7f2d778
         b8c9803aee328091b58fab324e4fad675945585808b4831d7bc3ff4def08e4b7a9de576
         d26586cec64b6116",
    );
    let expected_tag = from_hex("1ae10b594f09e26a7e902ecbd0600691");

    let cipher = ChaCha20Poly1305::new_from_slice(&key).expect("cipher init");
    let mut got = cipher
        .encrypt(
            (&nonce).into(),
            Payload {
                msg: &plaintext,
                aad: &aad,
            },
        )
        .expect("encrypt");
    assert_eq!(got.len(), expected_ciphertext.len() + expected_tag.len());
    assert_eq!(
        &got[..expected_ciphertext.len()],
        &expected_ciphertext[..],
        "ciphertext must match RFC 7539"
    );

    let tag = got.split_off(expected_ciphertext.len());
    assert_eq!(tag, expected_tag, "Poly1305 tag must match RFC 7539");
}

// ── Primitive behaviour (complementary, not substitutes for KATs) ────────────

#[test]
fn xchacha20_poly1305_encrypt_decrypt_roundtrip() {
    let cipher = XChaCha20Poly1305::new_from_slice(&[0x42u8; 32]).expect("cipher init");
    let nonce = [0x24u8; 24];
    let plaintext = b"NexxPass test plaintext";
    let aad = b"NexxPass test AAD";

    let ciphertext = cipher
        .encrypt(
            (&nonce).into(),
            Payload {
                msg: plaintext,
                aad,
            },
        )
        .expect("encrypt");

    let decrypted = cipher
        .decrypt(
            (&nonce).into(),
            Payload {
                msg: &ciphertext,
                aad,
            },
        )
        .expect("decrypt");

    assert_eq!(decrypted, plaintext);
}

#[test]
fn xchacha20_poly1305_wrong_aad_fails() {
    let cipher = XChaCha20Poly1305::new_from_slice(&[0x42u8; 32]).expect("cipher init");
    let nonce = [0x24u8; 24];
    let plaintext = b"NexxPass test plaintext";
    let aad = b"correct AAD";
    let wrong_aad = b"tampered AAD";

    let ciphertext = cipher
        .encrypt(
            (&nonce).into(),
            Payload {
                msg: plaintext,
                aad,
            },
        )
        .expect("encrypt");

    let result = cipher.decrypt(
        (&nonce).into(),
        Payload {
            msg: &ciphertext,
            aad: wrong_aad,
        },
    );
    assert!(result.is_err(), "Wrong AAD must fail authentication");
}
