//! SSH agent tests: wire parsing, sign-purpose detection, signing with keys
//! made by `ssh-keygen`, the vault-backed bridge functions, and an end-to-end
//! check that real OpenSSH clients (`ssh-add`, `ssh-keygen -Y`) talk to this
//! agent. The end-to-end test is skipped when those tools are missing.

#[cfg(test)]
mod tests {
    use crate::api::ssh_agent::*;
    use crate::api::{records::*, types::*, vault::*};
    use crate::vault::ssh_agent as agent;
    use signature::Verifier;
    use ssh_key::{PublicKey, Signature};
    use tempfile::NamedTempFile;

    const ED25519: &str = include_str!("fixtures/ssh/ed25519");
    const ED25519_PUB: &str = include_str!("fixtures/ssh/ed25519.pub");
    const ED25519_ENC: &str = include_str!("fixtures/ssh/ed25519_encrypted");
    const ED25519_ENC_PUB: &str = include_str!("fixtures/ssh/ed25519_encrypted.pub");
    const P256: &str = include_str!("fixtures/ssh/ecdsa_p256");
    const P256_PUB: &str = include_str!("fixtures/ssh/ecdsa_p256.pub");
    const RSA: &str = include_str!("fixtures/ssh/rsa2048");
    const RSA_PUB: &str = include_str!("fixtures/ssh/rsa2048.pub");
    const P384: &str = include_str!("fixtures/ssh/ecdsa_p384");
    const P384_PUB: &str = include_str!("fixtures/ssh/ecdsa_p384.pub");
    const PASSPHRASE: &str = "correct horse";

    fn put_string(out: &mut Vec<u8>, s: &[u8]) {
        out.extend_from_slice(&(s.len() as u32).to_be_bytes());
        out.extend_from_slice(s);
    }

    fn sign_request(key_blob: &[u8], data: &[u8], flags: u32) -> Vec<u8> {
        let mut m = vec![agent::SSH_AGENTC_SIGN_REQUEST];
        put_string(&mut m, key_blob);
        put_string(&mut m, data);
        m.extend_from_slice(&flags.to_be_bytes());
        m
    }

    fn userauth_data(session_id: &[u8], user: &str, key_blob: &[u8]) -> Vec<u8> {
        let mut d = Vec::new();
        put_string(&mut d, session_id);
        d.push(50);
        put_string(&mut d, user.as_bytes());
        put_string(&mut d, b"ssh-connection");
        put_string(&mut d, b"publickey");
        d.push(1);
        put_string(&mut d, b"ssh-ed25519");
        put_string(&mut d, key_blob);
        d
    }

    fn pub_blob(line: &str) -> Vec<u8> {
        PublicKey::from_openssh(line.trim())
            .expect("pub")
            .to_bytes()
            .expect("blob")
    }

    fn verify(pub_line: &str, data: &[u8], response: &[u8]) {
        assert_eq!(response[0], agent::SSH_AGENT_SIGN_RESPONSE);
        let len = u32::from_be_bytes(response[1..5].try_into().unwrap()) as usize;
        assert_eq!(response.len(), 5 + len, "response framing");
        let sig = Signature::try_from(&response[5..]).expect("signature blob");
        let public = PublicKey::from_openssh(pub_line.trim()).expect("pub");
        Verifier::verify(&public, data, &sig).expect("signature verifies");
    }

    // ── Parsing ──────────────────────────────────────────────────────────────

    #[test]
    fn parses_identities_and_refuses_key_management() {
        assert_eq!(
            ssh_agent_parse_request(vec![agent::SSH_AGENTC_REQUEST_IDENTITIES]).kind,
            SshAgentRequestKind::Identities
        );
        // 17 = ADD_IDENTITY, 18 = REMOVE_IDENTITY, 19 = REMOVE_ALL, 22 = LOCK.
        for code in [17u8, 18, 19, 22, 25] {
            assert_eq!(
                ssh_agent_parse_request(vec![code, 0, 0, 0, 0]).kind,
                SshAgentRequestKind::Unsupported,
                "code {code}"
            );
        }
        let mut ext = vec![agent::SSH_AGENTC_EXTENSION];
        put_string(&mut ext, b"query");
        assert_eq!(
            ssh_agent_parse_request(ext).kind,
            SshAgentRequestKind::Unsupported
        );
    }

    #[test]
    fn rejects_malformed_messages() {
        let blob = pub_blob(ED25519_PUB);
        let good = sign_request(&blob, b"data", 0);
        for cut in [1, 3, 5, good.len() - 1] {
            assert_eq!(
                ssh_agent_parse_request(good[..cut].to_vec()).kind,
                SshAgentRequestKind::Malformed,
                "cut at {cut}"
            );
        }
        let mut trailing = good.clone();
        trailing.push(0);
        assert_eq!(
            ssh_agent_parse_request(trailing).kind,
            SshAgentRequestKind::Malformed
        );
        assert_eq!(
            ssh_agent_parse_request(Vec::new()).kind,
            SshAgentRequestKind::Malformed
        );
        // A length field larger than the message must not panic or allocate.
        let mut huge = vec![agent::SSH_AGENTC_SIGN_REQUEST];
        huge.extend_from_slice(&u32::MAX.to_be_bytes());
        assert_eq!(
            ssh_agent_parse_request(huge).kind,
            SshAgentRequestKind::Malformed
        );
        assert_eq!(
            ssh_agent_parse_request(vec![0u8; agent::MAX_MESSAGE_LEN + 1]).kind,
            SshAgentRequestKind::Malformed
        );
    }

    #[test]
    fn reads_login_purpose() {
        let blob = pub_blob(ED25519_PUB);
        let data = userauth_data(b"session-123", "git", &blob);
        let req = ssh_agent_parse_request(sign_request(&blob, &data, 0));
        assert_eq!(req.kind, SshAgentRequestKind::Sign);
        assert_eq!(req.purpose, SshSignPurposeKind::Login);
        assert_eq!(req.login_user, "git");
        assert_eq!(req.session_id, b"session-123");
        assert_eq!(req.key_blob, blob);
        assert_eq!(req.data, data);
    }

    #[test]
    fn reads_sshsig_namespace() {
        let mut data = b"SSHSIG".to_vec();
        put_string(&mut data, b"git");
        put_string(&mut data, b"");
        put_string(&mut data, b"sha512");
        put_string(&mut data, &[7u8; 64]);
        let req = ssh_agent_parse_request(sign_request(&pub_blob(P256_PUB), &data, 0));
        assert_eq!(req.purpose, SshSignPurposeKind::SshSig);
        assert_eq!(req.sshsig_namespace, "git");
    }

    #[test]
    fn unknown_sign_data_is_unknown_purpose() {
        let req = ssh_agent_parse_request(sign_request(&pub_blob(P256_PUB), b"\x01\x02", 0));
        assert_eq!(req.kind, SshAgentRequestKind::Sign);
        assert_eq!(req.purpose, SshSignPurposeKind::Unknown);
    }

    #[test]
    fn session_bind_is_verified_against_the_host_key() {
        let host = agent::load_private_key(P256, None).expect("host key");
        let session_id = b"bound-session".to_vec();
        let sig = agent::sign(&host, &session_id).expect("sign");
        let host_blob = agent::public_key_blob(&host).expect("blob");
        let mut m = vec![agent::SSH_AGENTC_EXTENSION];
        put_string(&mut m, b"session-bind@openssh.com");
        put_string(&mut m, &host_blob);
        put_string(&mut m, &session_id);
        put_string(&mut m, &sig);
        m.push(0);
        let req = ssh_agent_parse_request(m.clone());
        assert_eq!(req.kind, SshAgentRequestKind::SessionBind);
        assert_eq!(req.bind_status, SshBindStatus::Verified);
        assert_eq!(req.host_key_fingerprint, agent::fingerprint(&host));
        assert_eq!(req.session_id, session_id);
        assert!(!req.is_forwarding);

        // Tampered session id: still parsed, but not verified.
        let pos = m.len() - 1 - (4 + sig.len()) - 1;
        m[pos] ^= 0xff;
        let req = ssh_agent_parse_request(m);
        assert_eq!(req.kind, SshAgentRequestKind::SessionBind);
        assert_eq!(req.bind_status, SshBindStatus::Invalid);
        assert!(req.host_key_fingerprint.is_empty());
    }

    fn session_bind(host_blob: &[u8], session_id: &[u8], sig: &[u8], fwd: bool) -> Vec<u8> {
        let mut m = vec![agent::SSH_AGENTC_EXTENSION];
        put_string(&mut m, b"session-bind@openssh.com");
        put_string(&mut m, host_blob);
        put_string(&mut m, session_id);
        put_string(&mut m, sig);
        m.push(fwd as u8);
        m
    }

    /// RSA host keys (older servers, corporate bastions) cannot be verified
    /// here. Their bindings are declined as unsupported, never as invalid,
    /// so an Ed25519 login to such a server keeps working.
    #[test]
    fn rsa_host_key_binding_is_unsupported_not_invalid() {
        let host_blob = pub_blob(RSA_PUB);
        let mut sig = Vec::new();
        put_string(&mut sig, b"rsa-sha2-512");
        put_string(&mut sig, &[0x42; 256]);
        let req = ssh_agent_parse_request(session_bind(&host_blob, b"sess", &sig, true));
        assert_eq!(req.kind, SshAgentRequestKind::SessionBind);
        assert_eq!(req.bind_status, SshBindStatus::UnsupportedHostKey);
        assert!(req.host_key_fingerprint.is_empty());
        // The local ssh client's own facts still come through.
        assert_eq!(req.session_id, b"sess");
        assert!(req.is_forwarding);
    }

    #[test]
    fn p384_host_keys_are_verified() {
        let host = agent::load_private_key(P384, None).expect("p384 host key");
        let sig = agent::sign(&host, b"sess").unwrap();
        let blob = agent::public_key_blob(&host).unwrap();
        let req = ssh_agent_parse_request(session_bind(&blob, b"sess", &sig, false));
        assert_eq!(req.bind_status, SshBindStatus::Verified);
        assert_eq!(req.host_key_fingerprint, agent::fingerprint(&host));
        // Wrong session id under a verifiable key: invalid.
        let req = ssh_agent_parse_request(session_bind(&blob, b"other", &sig, false));
        assert_eq!(req.bind_status, SshBindStatus::Invalid);
    }

    #[test]
    fn malformed_or_mismatched_binding_is_invalid() {
        let ed = agent::load_private_key(ED25519, None).unwrap();
        let p256 = agent::load_private_key(P256, None).unwrap();
        let ed_blob = agent::public_key_blob(&ed).unwrap();
        // An Ed25519 host key with a P-256 signature.
        let sig = agent::sign(&p256, b"sess").unwrap();
        let req = ssh_agent_parse_request(session_bind(&ed_blob, b"sess", &sig, false));
        assert_eq!(req.bind_status, SshBindStatus::Invalid);
        // A truncated key that claims to be Ed25519.
        let req = ssh_agent_parse_request(session_bind(&ed_blob[..20], b"sess", &sig, false));
        assert_eq!(req.bind_status, SshBindStatus::Invalid);
        // No algorithm name at all.
        let req = ssh_agent_parse_request(session_bind(&[0, 0], b"sess", &sig, false));
        assert_eq!(req.bind_status, SshBindStatus::Invalid);
    }

    // ── Keys and signing ─────────────────────────────────────────────────────

    #[test]
    fn signs_with_ssh_keygen_keys() {
        for (pem, pass, pub_line) in [
            (ED25519, None, ED25519_PUB),
            (ED25519_ENC, Some(PASSPHRASE), ED25519_ENC_PUB),
            (P256, None, P256_PUB),
            (P384, None, P384_PUB),
        ] {
            let key = agent::load_private_key(pem, pass).expect("load");
            assert_eq!(agent::public_key_blob(&key).unwrap(), pub_blob(pub_line));
            let data = b"payload to sign";
            let sig = agent::sign(&key, data).expect("sign");
            verify(pub_line, data, &agent::sign_response(&sig));
        }
    }

    #[test]
    fn fingerprint_and_public_line_match_ssh_keygen() {
        let key = agent::load_private_key(ED25519, None).unwrap();
        let expected = PublicKey::from_openssh(ED25519_PUB.trim()).unwrap();
        assert_eq!(
            agent::fingerprint(&key),
            expected.fingerprint(ssh_key::HashAlg::Sha256).to_string()
        );
        assert_eq!(
            agent::public_key_line(&key, "fixture-ed25519").unwrap(),
            ED25519_PUB.trim()
        );
    }

    #[test]
    fn encrypted_key_needs_the_right_passphrase() {
        for pass in [None, Some(""), Some("wrong")] {
            assert_eq!(
                agent::load_private_key(ED25519_ENC, pass).err(),
                Some(agent::AgentError::BadPassphrase),
                "{pass:?}"
            );
        }
    }

    #[test]
    fn rsa_and_garbage_are_rejected() {
        assert!(matches!(
            agent::load_private_key(RSA, None),
            Err(agent::AgentError::UnsupportedKey(_))
        ));
        assert!(matches!(
            agent::load_private_key("-----BEGIN OPENSSH PRIVATE KEY-----", None),
            Err(agent::AgentError::KeyParse(_))
        ));
    }

    #[test]
    fn identities_answer_lists_only_usable_keys() {
        let usable = SshAgentKey {
            record_uuid: "a".into(),
            title: "Laptop".into(),
            algorithm: "ssh-ed25519".into(),
            fingerprint: String::new(),
            public_key: String::new(),
            key_blob: pub_blob(ED25519_PUB),
            usable: true,
            problem: String::new(),
        };
        let broken = SshAgentKey {
            usable: false,
            key_blob: Vec::new(),
            ..usable.clone()
        };
        let answer = ssh_agent_identities_answer(vec![usable.clone(), broken]);
        let mut expected = vec![agent::SSH_AGENT_IDENTITIES_ANSWER, 0, 0, 0, 1];
        put_string(&mut expected, &usable.key_blob);
        put_string(&mut expected, b"Laptop");
        assert_eq!(answer, expected);
        assert_eq!(ssh_agent_failure(), vec![agent::SSH_AGENT_FAILURE]);
        assert_eq!(ssh_agent_success(), vec![agent::SSH_AGENT_SUCCESS]);
    }

    // ── Vault-backed bridge functions ────────────────────────────────────────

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

    fn add_ssh(title: &str, pem: &str, passphrase: Option<&str>) -> String {
        add_record(NewRecord {
            title: title.to_string(),
            record_type: RecordType::SshKey,
            ssh_key: Some(SshKeyData {
                private_key: pem.to_string(),
                passphrase: passphrase.map(str::to_string),
                ..Default::default()
            }),
            ..Default::default()
        })
        .expect("add ssh key")
    }

    #[test]
    fn vault_lists_and_signs_with_stored_keys() {
        let (_tmp, path) = temp_db_path();
        let _guard = lock_and_set_path(path.clone());
        create_vault(path.clone(), b"pw1234567890".to_vec()).expect("create");
        unlock_vault(path.clone(), b"pw1234567890".to_vec()).expect("unlock");

        let ed = add_ssh("Work laptop", ED25519, None);
        let enc = add_ssh("Deploy", ED25519_ENC, Some(PASSPHRASE));
        let rsa = add_ssh("Old RSA", RSA, None);
        let nopass = add_ssh("Locked key", ED25519_ENC, None);
        add_record(NewRecord {
            title: "Not a key".into(),
            username: "u".into(),
            password: "p".into(),
            ..Default::default()
        })
        .expect("login");

        let keys = ssh_agent_list_keys().expect("list");
        assert_eq!(keys.len(), 4, "only SSH key records");
        let by = |uuid: &str| keys.iter().find(|k| k.record_uuid == uuid).unwrap();
        assert!(by(&ed).usable && by(&enc).usable);
        assert_eq!(by(&ed).key_blob, pub_blob(ED25519_PUB));
        assert_eq!(by(&ed).algorithm, "ssh-ed25519");
        assert!(by(&ed).public_key.starts_with("ssh-ed25519 AAAA"));
        assert!(!by(&rsa).usable && by(&rsa).problem.contains("unsupported"));
        assert!(!by(&nopass).usable && by(&nopass).problem.contains("passphrase"));
        for k in &keys {
            assert!(!format!("{k:?}").contains("PRIVATE KEY"), "no secrets");
        }

        let data = b"sign me".to_vec();
        let resp = ssh_agent_sign(ed.clone(), pub_blob(ED25519_PUB), data.clone()).expect("sign");
        verify(ED25519_PUB, &data, &resp);
        let resp = ssh_agent_sign(enc.clone(), pub_blob(ED25519_ENC_PUB), data.clone()).unwrap();
        verify(ED25519_ENC_PUB, &data, &resp);

        // Fail closed: wrong key for the record, unknown record, trashed record.
        assert!(ssh_agent_sign(ed.clone(), pub_blob(P256_PUB), data.clone()).is_err());
        assert!(ssh_agent_sign("nope".into(), pub_blob(ED25519_PUB), data.clone()).is_err());
        delete_record(ed.clone()).expect("trash");
        assert!(ssh_agent_sign(ed.clone(), pub_blob(ED25519_PUB), data.clone()).is_err());
        assert!(ssh_agent_list_keys()
            .unwrap()
            .iter()
            .all(|k| k.record_uuid != ed));

        lock_vault().expect("lock");
        assert!(ssh_agent_list_keys().is_err());
        assert!(ssh_agent_sign(enc, pub_blob(ED25519_ENC_PUB), data).is_err());
    }

    // ── Real OpenSSH clients ─────────────────────────────────────────────────

    /// Serves the agent protocol on a Unix socket with the fixture keys, the
    /// way the macOS app does, then drives it with `ssh-add` and
    /// `ssh-keygen -Y sign` / `-Y verify` (what Git commit signing runs).
    #[cfg(unix)]
    #[test]
    fn openssh_clients_use_the_agent() {
        use std::io::{Read, Write};
        use std::os::unix::net::UnixListener;
        use std::process::Command;

        let have = |tool: &str| Command::new(tool).arg("-?").output().is_ok();
        if !have("ssh-add") || !have("ssh-keygen") {
            eprintln!("OpenSSH client tools missing; skipping");
            return;
        }
        let dir = tempfile::tempdir().unwrap();
        let sock = dir.path().join("agent.sock");
        let listener = UnixListener::bind(&sock).unwrap();
        let keys = [
            (
                agent::load_private_key(ED25519, None).unwrap(),
                "Work laptop",
            ),
            (agent::load_private_key(P256, None).unwrap(), "Build box"),
        ];
        std::thread::spawn(move || {
            for stream in listener.incoming() {
                let Ok(mut s) = stream else { return };
                loop {
                    let mut len = [0u8; 4];
                    if s.read_exact(&mut len).is_err() {
                        break;
                    }
                    let mut msg = vec![0u8; u32::from_be_bytes(len) as usize];
                    if s.read_exact(&mut msg).is_err() {
                        break;
                    }
                    let req = ssh_agent_parse_request(msg);
                    let reply = match req.kind {
                        SshAgentRequestKind::Identities => {
                            let pairs: Vec<_> = keys
                                .iter()
                                .map(|(k, c)| (agent::public_key_blob(k).unwrap(), c.to_string()))
                                .collect();
                            agent::identities_answer(&pairs)
                        }
                        SshAgentRequestKind::Sign => keys
                            .iter()
                            .find(|(k, _)| agent::public_key_blob(k).unwrap() == req.key_blob)
                            .map(|(k, _)| agent::sign_response(&agent::sign(k, &req.data).unwrap()))
                            .unwrap_or_else(agent::failure),
                        SshAgentRequestKind::SessionBind
                            if req.bind_status == SshBindStatus::Verified =>
                        {
                            agent::success()
                        }
                        _ => agent::failure(),
                    };
                    let mut framed = (reply.len() as u32).to_be_bytes().to_vec();
                    framed.extend_from_slice(&reply);
                    if s.write_all(&framed).is_err() {
                        break;
                    }
                }
            }
        });

        let listed = Command::new("ssh-add")
            .arg("-L")
            .env("SSH_AUTH_SOCK", &sock)
            .output()
            .unwrap();
        assert!(listed.status.success(), "ssh-add -L: {listed:?}");
        let listed = String::from_utf8(listed.stdout).unwrap();
        let ed_line = ED25519_PUB.trim().rsplit_once(' ').unwrap().0;
        assert!(listed.contains(ed_line), "{listed}");
        assert!(listed.contains("Work laptop") && listed.contains("Build box"));

        // ssh-add refuses to change a read-only agent.
        let removed = Command::new("ssh-add")
            .arg("-D")
            .env("SSH_AUTH_SOCK", &sock)
            .output()
            .unwrap();
        assert!(!removed.status.success());

        for (pub_line, name) in [(ED25519_PUB, "ed"), (P256_PUB, "p256")] {
            let pub_path = dir.path().join(format!("{name}.pub"));
            std::fs::write(&pub_path, pub_line).unwrap();
            let msg = dir.path().join(format!("{name}.txt"));
            std::fs::write(&msg, b"tree 1234\nauthor test\n\ncommit message\n").unwrap();
            let signed = Command::new("ssh-keygen")
                .args(["-Y", "sign", "-n", "git", "-f"])
                .arg(&pub_path)
                .arg(&msg)
                .env("SSH_AUTH_SOCK", &sock)
                .output()
                .unwrap();
            assert!(signed.status.success(), "{name} sign: {signed:?}");

            let allowed = dir.path().join(format!("{name}.allowed"));
            std::fs::write(&allowed, format!("test@example.com {}", pub_line.trim())).unwrap();
            let verified = Command::new("ssh-keygen")
                .args(["-Y", "verify", "-n", "git", "-I", "test@example.com", "-f"])
                .arg(&allowed)
                .arg("-s")
                .arg(dir.path().join(format!("{name}.txt.sig")))
                .stdin(std::fs::File::open(&msg).unwrap())
                .output()
                .unwrap();
            assert!(verified.status.success(), "{name} verify: {verified:?}");
        }
    }
}
