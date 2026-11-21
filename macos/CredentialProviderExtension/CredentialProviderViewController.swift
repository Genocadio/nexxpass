import Cocoa
import AuthenticationServices
import LocalAuthentication
import Security
import CryptoKit

@objc(CredentialProviderViewController)
class CredentialProviderViewController: ASCredentialProviderViewController {

    private static let appGroupIdentifier = "group.com.nexxserve.nexxpass"
    private let ipcKeychainService = "com.nexxserve.nexxpass.autofill.ipc"
    private let ipcRequestNotification = Notification.Name("com.nexxserve.nexxpass.autofill.request")
    private let ipcResponseNotification = Notification.Name("com.nexxserve.nexxpass.autofill.response")

    /// Non-sensitive identity metadata stored in the shared App Group container.
    /// Passwords and passkey private keys are NEVER stored in this struct or on disk.
    struct CredentialIdentityItem: Codable {
        let uuid: String
        let username: String
        let domain: String?
        let title: String?
        let favorite: Bool?
        let isPasskey: Bool?
        let credentialId: String?
        let rpId: String?
        let userHandleB64u: String?
    }

    private struct IdentitiesPayload: Codable {
        let identities: [CredentialIdentityItem]
    }

    private struct PendingPasskeyRegistration {
        let rpId: String
        let userName: String
        let userHandle: Data
        let clientDataHash: Data
        let recordIdentifier: String?
    }

    private var displayedMatches: [CredentialIdentityItem] = []
    private var statusLabel: NSTextField?
    private var activePasskeyClientDataHash: Data?
    private var activePasskeyRelyingParty: String?
    private var pendingRegistration: PendingPasskeyRegistration?

    // MARK: - Base64URL Helpers (WebAuthn RFC 4648 §5)

    static func encodeBase64Url(_ data: Data) -> String {
        return data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decodeBase64Url(_ str: String) -> Data? {
        var b64 = str
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = b64.count % 4
        if rem > 0 {
            b64.append(String(repeating: "=", count: 4 - rem))
        }
        return Data(base64Encoded: b64)
    }

    // MARK: - Shared App Group Container (Fix B)

    private func getSharedIdentitiesURL() -> URL? {
        let fileManager = FileManager.default
        if let groupURL = fileManager.containerURL(
            forSecurityApplicationGroupIdentifier: Self.appGroupIdentifier
        ) {
            return groupURL
                .appendingPathComponent("Library/Application Support/com.nexxserve.nexxpass", isDirectory: true)
                .appendingPathComponent("autofill_identities.json")
        }
        #if DEBUG
        if let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            return appSupport
                .appendingPathComponent("com.nexxserve.nexxpass", isDirectory: true)
                .appendingPathComponent("autofill_identities.json")
        }
        #endif
        return nil
    }

    private func loadIdentityMetadata() -> [CredentialIdentityItem] {
        guard let url = getSharedIdentitiesURL(),
              let data = try? Data(contentsOf: url),
              let payload = try? JSONDecoder().decode(IdentitiesPayload.self, from: data) else {
            return []
        }
        return payload.identities
    }

    // MARK: - Strict Host & Registrable Domain (eTLD+1) Matching (Fix D)

    private static let multiPartPublicSuffixes: Set<String> = [
        "co.uk", "org.uk", "ac.uk", "gov.uk", "me.uk", "net.uk",
        "com.au", "net.au", "org.au", "edu.au", "gov.au",
        "co.jp", "ne.jp", "or.jp", "ac.jp", "go.jp",
        "co.nz", "org.nz", "net.nz", "govt.nz",
        "co.za", "org.za", "gov.za",
        "com.br", "org.br", "gov.br",
        "com.sg", "edu.sg", "gov.sg",
        "co.rw", "gov.rw", "ac.rw", "org.rw",
        "co.ke", "or.ke", "go.ke",
        "co.in", "net.in", "org.in", "gov.in",
        "com.mx", "org.mx", "gob.mx",
        "com.cn", "net.cn", "org.cn", "gov.cn",
        "com.hk", "org.hk", "edu.hk", "gov.hk",
        "com.tw", "org.tw", "edu.tw", "gov.tw"
    ]

    /// Normalizes a URL or domain string to a clean lowercase hostname without scheme, port, or `www.`.
    static func normalizeHost(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return "" }

        var host = trimmed
        if trimmed.contains("://"), let url = URL(string: trimmed), let parsedHost = url.host {
            host = parsedHost.lowercased()
        } else if let url = URL(string: "https://\(trimmed)"), let parsedHost = url.host {
            host = parsedHost.lowercased()
        }

        if let colonIndex = host.firstIndex(of: ":") {
            host = String(host[..<colonIndex])
        }
        while host.hasSuffix(".") {
            host.removeLast()
        }
        if host.hasPrefix("www.") && host.count > 4 {
            host = String(host.dropFirst(4))
        }
        if host.isEmpty || host.contains(" ") || host.contains("/") {
            return ""
        }
        return host
    }

    private static func isIPv4Address(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        for part in parts {
            guard let val = Int(part), (0...255).contains(val) else { return false }
        }
        return true
    }

    /// Computes the registrable domain (`eTLD+1`) for a normalized hostname.
    /// Returns empty string if the host is a bare TLD or invalid.
    static func registrableDomain(for normalizedHost: String) -> String {
        guard !normalizedHost.isEmpty else { return "" }
        if isIPv4Address(normalizedHost) || normalizedHost == "localhost" {
            return normalizedHost
        }

        let labels = normalizedHost.split(separator: ".").map(String.init)
        guard labels.count >= 2 else { return "" }

        let lastTwo = "\(labels[labels.count - 2]).\(labels[labels.count - 1])"
        if multiPartPublicSuffixes.contains(lastTwo) {
            guard labels.count >= 3 else { return "" }
            return "\(labels[labels.count - 3]).\(lastTwo)"
        }
        return lastTwo
    }

    /// Strict anti-phishing domain match:
    /// Matches ONLY on exact normalized host equality or identical registrable domain (`eTLD+1`).
    /// Never uses substring matching (`evil-github.com` and `github.com.attacker.com` are rejected).
    static func domainsMatch(credentialDomain: String, requestedIdentifier: String) -> Bool {
        let credHost = normalizeHost(credentialDomain)
        let reqHost = normalizeHost(requestedIdentifier)
        guard !credHost.isEmpty, !reqHost.isEmpty else { return false }

        if credHost == reqHost {
            return true
        }

        // IP addresses must match exactly
        if isIPv4Address(credHost) || isIPv4Address(reqHost) {
            return false
        }

        let credETLDPlus1 = registrableDomain(for: credHost)
        let reqETLDPlus1 = registrableDomain(for: reqHost)
        guard !credETLDPlus1.isEmpty, credETLDPlus1 == reqETLDPlus1 else {
            return false
        }

        let credIsSubOrExact = (credHost == credETLDPlus1) || credHost.hasSuffix(".\(credETLDPlus1)")
        let reqIsSubOrExact = (reqHost == reqETLDPlus1) || reqHost.hasSuffix(".\(reqETLDPlus1)")
        return credIsSubOrExact && reqIsSubOrExact
    }

    private func findMatchingCredentials(
        for serviceIdentifiers: [ASCredentialServiceIdentifier],
        includePasskeys: Bool = false,
        passkeyRpId: String? = nil,
        allowedCredentialIds: [Data] = []
    ) -> [CredentialIdentityItem] {
        let all = loadIdentityMetadata()
        let requestedDomains = serviceIdentifiers.map { $0.identifier }
        let allowedB64uSet = Set(allowedCredentialIds.map { Self.encodeBase64Url($0) })

        let matches = all.filter { cred in
            let isPk = cred.isPasskey ?? false
            if isPk {
                guard includePasskeys else { return false }
                let targetRp = cred.rpId ?? cred.domain ?? ""
                guard !targetRp.isEmpty else { return false }
                let rpMatches: Bool
                if let passkeyRpId = passkeyRpId, !passkeyRpId.isEmpty {
                    rpMatches = Self.domainsMatch(credentialDomain: targetRp, requestedIdentifier: passkeyRpId)
                } else {
                    rpMatches = requestedDomains.contains { req in
                        Self.domainsMatch(credentialDomain: targetRp, requestedIdentifier: req)
                    }
                }
                guard rpMatches else { return false }
                if !allowedB64uSet.isEmpty {
                    guard let cid = cred.credentialId, allowedB64uSet.contains(cid) else {
                        return false
                    }
                }
                return true
            } else {
                guard let domain = cred.domain, !domain.isEmpty else { return false }
                if requestedDomains.isEmpty, let passkeyRpId = passkeyRpId, !passkeyRpId.isEmpty {
                    return Self.domainsMatch(credentialDomain: domain, requestedIdentifier: passkeyRpId)
                }
                return requestedDomains.contains { req in
                    Self.domainsMatch(credentialDomain: domain, requestedIdentifier: req)
                }
            }
        }

        return matches.sorted { a, b in
            // Prioritize Passkeys above passwords when a Passkey ceremony is active
            let pkA = (a.isPasskey ?? false) ? 1 : 0
            let pkB = (b.isPasskey ?? false) ? 1 : 0
            if pkA != pkB { return pkA > pkB }
            let favA = (a.favorite ?? false) ? 1 : 0
            let favB = (b.favorite ?? false) ? 1 : 0
            if favA != favB { return favA > favB }
            return (a.title ?? a.domain ?? "") < (b.title ?? b.domain ?? "")
        }
    }

    // MARK: - ASCredentialProviderViewController Lifecycle (Passwords & Passkeys)

    override func prepareCredentialList(for serviceIdentifiers: [ASCredentialServiceIdentifier]) {
        self.activePasskeyClientDataHash = nil
        self.activePasskeyRelyingParty = nil
        let matches = findMatchingCredentials(for: serviceIdentifiers, includePasskeys: false)
        guard !matches.isEmpty else {
            self.extensionContext.cancelRequest(
                withError: NSError(
                    domain: ASExtensionErrorDomain,
                    code: ASExtensionError.credentialIdentityNotFound.rawValue,
                    userInfo: nil
                )
            )
            return
        }

        self.displayedMatches = matches
        let requestedHost = serviceIdentifiers.first.map { Self.normalizeHost($0.identifier) } ?? ""
        buildCredentialPickerUI(matches: matches, requestedHost: requestedHost)
    }

    @available(macOS 14.0, *)
    override func prepareCredentialList(
        for serviceIdentifiers: [ASCredentialServiceIdentifier],
        requestParameters: ASPasskeyCredentialRequestParameters
    ) {
        self.activePasskeyClientDataHash = requestParameters.clientDataHash
        self.activePasskeyRelyingParty = requestParameters.relyingPartyIdentifier
        let matches = findMatchingCredentials(
            for: serviceIdentifiers,
            includePasskeys: true,
            passkeyRpId: requestParameters.relyingPartyIdentifier,
            allowedCredentialIds: requestParameters.allowedCredentials
        )
        guard !matches.isEmpty else {
            self.extensionContext.cancelRequest(
                withError: NSError(
                    domain: ASExtensionErrorDomain,
                    code: ASExtensionError.credentialIdentityNotFound.rawValue,
                    userInfo: nil
                )
            )
            return
        }

        self.displayedMatches = matches
        let requestedHost = Self.normalizeHost(requestParameters.relyingPartyIdentifier)
        buildCredentialPickerUI(matches: matches, requestedHost: requestedHost)
    }

    override func provideCredentialWithoutUserInteraction(
        for credentialIdentity: ASPasswordCredentialIdentity
    ) {
        // Always require explicit user interaction + Touch ID so credentials are never
        // released silently in the background without biometric/user confirmation.
        self.extensionContext.cancelRequest(
            withError: NSError(
                domain: ASExtensionErrorDomain,
                code: ASExtensionError.userInteractionRequired.rawValue,
                userInfo: nil
            )
        )
    }

    @available(macOS 14.0, *)
    override func provideCredentialWithoutUserInteraction(
        for credentialRequest: any ASCredentialRequest
    ) {
        // Require explicit user interaction + Touch ID for both Passkeys and Passwords.
        self.extensionContext.cancelRequest(
            withError: NSError(
                domain: ASExtensionErrorDomain,
                code: ASExtensionError.userInteractionRequired.rawValue,
                userInfo: nil
            )
        )
    }

    override func prepareInterfaceToProvideCredential(
        for credentialIdentity: ASPasswordCredentialIdentity
    ) {
        self.activePasskeyClientDataHash = nil
        self.activePasskeyRelyingParty = nil
        presentPasswordIdentity(credentialIdentity)
    }

    @available(macOS 14.0, *)
    override func prepareInterfaceToProvideCredential(
        for credentialRequest: any ASCredentialRequest
    ) {
        if let passkeyReq = credentialRequest as? ASPasskeyCredentialRequest,
           let pkIdentity = passkeyReq.credentialIdentity as? ASPasskeyCredentialIdentity {
            self.activePasskeyClientDataHash = passkeyReq.clientDataHash
            self.activePasskeyRelyingParty = pkIdentity.relyingPartyIdentifier
            let credIdB64u = Self.encodeBase64Url(pkIdentity.credentialID)
            let userHandleB64u = Self.encodeBase64Url(pkIdentity.userHandle)
            let rpHost = Self.normalizeHost(pkIdentity.relyingPartyIdentifier)
            let all = loadIdentityMetadata()
            if let existing = all.first(where: { ($0.isPasskey ?? false) && $0.credentialId == credIdB64u }) {
                self.displayedMatches = [existing]
                buildCredentialPickerUI(matches: [existing], requestedHost: rpHost)
            } else {
                let synthetic = CredentialIdentityItem(
                    uuid: pkIdentity.recordIdentifier ?? "",
                    username: pkIdentity.userName,
                    domain: rpHost,
                    title: rpHost,
                    favorite: false,
                    isPasskey: true,
                    credentialId: credIdB64u,
                    rpId: rpHost,
                    userHandleB64u: userHandleB64u
                )
                self.displayedMatches = [synthetic]
                buildCredentialPickerUI(matches: [synthetic], requestedHost: rpHost)
            }
            return
        }

        if let pwIdentity = credentialRequest.credentialIdentity as? ASPasswordCredentialIdentity {
            self.activePasskeyClientDataHash = nil
            self.activePasskeyRelyingParty = nil
            presentPasswordIdentity(pwIdentity)
            return
        }

        self.extensionContext.cancelRequest(
            withError: NSError(
                domain: ASExtensionErrorDomain,
                code: ASExtensionError.failed.rawValue,
                userInfo: nil
            )
        )
    }

    @available(macOS 14.0, *)
    override func prepareInterface(
        forPasskeyRegistration registrationRequest: any ASCredentialRequest
    ) {
        guard let passkeyReq = registrationRequest as? ASPasskeyCredentialRequest,
              let pkIdentity = passkeyReq.credentialIdentity as? ASPasskeyCredentialIdentity else {
            self.extensionContext.cancelRequest(
                withError: NSError(
                    domain: ASExtensionErrorDomain,
                    code: ASExtensionError.failed.rawValue,
                    userInfo: nil
                )
            )
            return
        }

        let rpHost = Self.normalizeHost(pkIdentity.relyingPartyIdentifier)
        let pending = PendingPasskeyRegistration(
            rpId: rpHost.isEmpty ? pkIdentity.relyingPartyIdentifier : rpHost,
            userName: pkIdentity.userName,
            userHandle: pkIdentity.userHandle,
            clientDataHash: passkeyReq.clientDataHash,
            recordIdentifier: pkIdentity.recordIdentifier
        )
        self.pendingRegistration = pending
        buildPasskeyRegistrationUI(pending: pending)
    }

    private func presentPasswordIdentity(_ credentialIdentity: ASPasswordCredentialIdentity) {
        let all = loadIdentityMetadata()
        if let match = all.first(where: { $0.uuid == credentialIdentity.recordIdentifier && ($0.isPasskey ?? false) == false }) {
            self.displayedMatches = [match]
            buildCredentialPickerUI(
                matches: [match],
                requestedHost: Self.normalizeHost(credentialIdentity.serviceIdentifier.identifier)
            )
        } else {
            let synthetic = CredentialIdentityItem(
                uuid: credentialIdentity.recordIdentifier ?? "",
                username: credentialIdentity.user,
                domain: Self.normalizeHost(credentialIdentity.serviceIdentifier.identifier),
                title: Self.normalizeHost(credentialIdentity.serviceIdentifier.identifier),
                favorite: false,
                isPasskey: false,
                credentialId: nil,
                rpId: nil,
                userHandleB64u: nil
            )
            self.displayedMatches = [synthetic]
            buildCredentialPickerUI(
                matches: [synthetic],
                requestedHost: Self.normalizeHost(credentialIdentity.serviceIdentifier.identifier)
            )
        }
    }

    override func prepareInterfaceForExtensionConfiguration() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: 130))

        let titleLabel = NSTextField(labelWithString: "NexxPass AutoFill & Passkeys")
        titleLabel.font = NSFont.systemFont(ofSize: 14, weight: .semibold)
        titleLabel.alignment = .center
        titleLabel.frame = NSRect(x: 20, y: 80, width: 380, height: 24)

        let subtitleLabel = NSTextField(
            wrappingLabelWithString: "NexxPass AutoFill is active. Credentials are verified against exact website domains and unlocked on demand with Touch ID."
        )
        subtitleLabel.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.alignment = .center
        subtitleLabel.frame = NSRect(x: 30, y: 38, width: 360, height: 36)

        let doneButton = NSButton(title: "Done", target: self, action: #selector(finishConfiguration))
        doneButton.bezelStyle = .rounded
        doneButton.keyEquivalent = "\r"
        doneButton.frame = NSRect(x: 170, y: 8, width: 80, height: 26)

        container.addSubview(titleLabel)
        container.addSubview(subtitleLabel)
        container.addSubview(doneButton)
        self.view = container
    }

    @objc private func finishConfiguration() {
        self.extensionContext.completeExtensionConfigurationRequest()
    }

    // MARK: - Picker UI, Passkey Registration UI & Touch ID On-Demand Resolution

    private func buildPasskeyRegistrationUI(pending: PendingPasskeyRegistration) {
        let totalHeight: CGFloat = 156
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: totalHeight))

        let headerLabel = NSTextField(labelWithString: "Create a Passkey for \(pending.rpId)")
        headerLabel.font = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
        headerLabel.frame = NSRect(x: 20, y: totalHeight - 34, width: 380, height: 20)
        container.addSubview(headerLabel)

        let card = NSView(frame: NSRect(x: 20, y: 54, width: 380, height: 56))
        card.wantsLayer = true
        card.layer?.cornerRadius = 8
        card.layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor

        let accountLabel = NSTextField(labelWithString: pending.userName.isEmpty ? pending.rpId : pending.userName)
        accountLabel.font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        accountLabel.frame = NSRect(x: 12, y: 28, width: 250, height: 18)

        let subLabel = NSTextField(labelWithString: "Passkey • Stored encrypted in NexxPass Vault")
        subLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
        subLabel.textColor = .secondaryLabelColor
        subLabel.frame = NSRect(x: 12, y: 8, width: 260, height: 16)

        let saveButton = NSButton(
            title: "Save Passkey",
            target: self,
            action: #selector(handleConfirmPasskeyRegistration)
        )
        saveButton.bezelStyle = .rounded
        saveButton.keyEquivalent = "\r"
        saveButton.frame = NSRect(x: 266, y: 15, width: 102, height: 26)

        card.addSubview(accountLabel)
        card.addSubview(subLabel)
        card.addSubview(saveButton)
        container.addSubview(card)

        let status = NSTextField(labelWithString: "")
        status.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        status.textColor = .systemRed
        status.frame = NSRect(x: 20, y: 14, width: 280, height: 18)
        self.statusLabel = status
        container.addSubview(status)

        let cancelButton = NSButton(
            title: "Cancel",
            target: self,
            action: #selector(handleCancelRequest)
        )
        cancelButton.bezelStyle = .rounded
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.frame = NSRect(x: 316, y: 10, width: 84, height: 26)
        container.addSubview(cancelButton)

        self.view = container
    }

    @objc private func handleConfirmPasskeyRegistration() {
        guard let pending = pendingRegistration else { return }
        let context = LAContext()
        var authError: NSError?
        let policy: LAPolicy = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &authError)
            ? .deviceOwnerAuthenticationWithBiometrics
            : .deviceOwnerAuthentication

        let reason = "Authenticate to save a NexxPass passkey for \(pending.rpId)"
        context.evaluatePolicy(policy, localizedReason: reason) { [weak self] success, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard success else {
                    self.statusLabel?.stringValue = "Authentication cancelled or failed."
                    return
                }
                self.requestPasskeyRegistrationFromHost(pending: pending)
            }
        }
    }

    private func buildCredentialPickerUI(matches: [CredentialIdentityItem], requestedHost: String) {
        let rowHeight: CGFloat = 52
        let visibleRows = min(CGFloat(matches.count), 5)
        let listHeight = visibleRows * rowHeight
        let totalHeight = 96 + listHeight

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: totalHeight))

        let hasPasskey = matches.contains { $0.isPasskey ?? false }
        let headerText: String
        if requestedHost.isEmpty {
            headerText = hasPasskey
                ? "Choose a NexxPass passkey or login"
                : "Choose a NexxPass credential to fill"
        } else {
            headerText = hasPasskey
                ? "Sign in to \(requestedHost) with NexxPass"
                : "Fill credential for \(requestedHost)"
        }
        let headerLabel = NSTextField(labelWithString: headerText)
        headerLabel.font = NSFont.systemFont(ofSize: 13.5, weight: .semibold)
        headerLabel.frame = NSRect(x: 20, y: totalHeight - 34, width: 380, height: 20)
        container.addSubview(headerLabel)

        let stackView = NSStackView()
        stackView.orientation = .vertical
        stackView.alignment = .leading
        stackView.spacing = 6
        stackView.frame = NSRect(x: 20, y: 48, width: 380, height: listHeight)

        for (index, item) in matches.prefix(5).enumerated() {
            let row = NSView(frame: NSRect(x: 0, y: 0, width: 380, height: 44))
            row.wantsLayer = true
            row.layer?.cornerRadius = 8
            row.layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor

            let isPk = item.isPasskey ?? false
            let displayTitle = (item.title?.isEmpty == false ? item.title! : (item.domain ?? "Account"))
            let titleField = NSTextField(labelWithString: displayTitle)
            titleField.font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
            titleField.frame = NSRect(x: 12, y: 22, width: 250, height: 17)

            let subtitleText = isPk ? "Passkey • \(item.username)" : item.username
            let userField = NSTextField(labelWithString: subtitleText)
            userField.font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
            userField.textColor = .secondaryLabelColor
            userField.frame = NSRect(x: 12, y: 5, width: 250, height: 16)

            let fillButton = NSButton(
                title: isPk ? "Sign In" : "Fill",
                target: self,
                action: #selector(handleSelectCredential(_:))
            )
            fillButton.tag = index
            fillButton.bezelStyle = .rounded
            if index == 0 {
                fillButton.keyEquivalent = "\r"
            }
            fillButton.frame = NSRect(x: 288, y: 9, width: 80, height: 26)

            row.addSubview(titleField)
            row.addSubview(userField)
            row.addSubview(fillButton)
            stackView.addArrangedSubview(row)
        }

        container.addSubview(stackView)

        let status = NSTextField(labelWithString: "")
        status.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        status.textColor = .systemRed
        status.frame = NSRect(x: 20, y: 14, width: 280, height: 18)
        self.statusLabel = status
        container.addSubview(status)

        let cancelButton = NSButton(
            title: "Cancel",
            target: self,
            action: #selector(handleCancelRequest)
        )
        cancelButton.bezelStyle = .rounded
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.frame = NSRect(x: 316, y: 10, width: 84, height: 26)
        container.addSubview(cancelButton)

        self.view = container
    }

    @objc private func handleSelectCredential(_ sender: NSButton) {
        let idx = sender.tag
        guard idx >= 0, idx < displayedMatches.count else { return }
        let selected = displayedMatches[idx]
        authenticateAndResolve(selected: selected)
    }

    @objc private func handleCancelRequest() {
        self.extensionContext.cancelRequest(
            withError: NSError(
                domain: ASExtensionErrorDomain,
                code: ASExtensionError.userCanceled.rawValue,
                userInfo: nil
            )
        )
    }

    private func authenticateAndResolve(selected: CredentialIdentityItem) {
        let context = LAContext()
        var authError: NSError?
        let policy: LAPolicy = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &authError)
            ? .deviceOwnerAuthenticationWithBiometrics
            : .deviceOwnerAuthentication

        let isPk = selected.isPasskey ?? false
        let domainLabel = selected.rpId ?? selected.domain ?? selected.title ?? "this site"
        let reason = isPk
            ? "Authenticate to sign in with NexxPass passkey for \(domainLabel)"
            : "Authenticate to fill NexxPass password for \(domainLabel)"

        context.evaluatePolicy(policy, localizedReason: reason) { [weak self] success, _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard success else {
                    self.statusLabel?.stringValue = "Authentication cancelled or failed."
                    return
                }
                if isPk {
                    self.requestPasskeyAssertionFromHost(item: selected)
                } else {
                    self.requestSinglePasswordFromHost(item: selected)
                }
            }
        }
    }

    private func performEncryptedIPC(
        payload: [String: Any],
        timeoutError: String,
        onDecrypted: @escaping (String) -> Void
    ) {
        let requestId = UUID().uuidString
        let ephemeralKey = SymmetricKey(size: .bits256)
        let keyData = ephemeralKey.withUnsafeBytes { Data($0) }

        guard storeEphemeralIPCKey(requestId: requestId, keyData: keyData) else {
            self.statusLabel?.stringValue = "Could not establish secure Keychain channel."
            return
        }

        final class IPCState: @unchecked Sendable {
            var completed = false
            var observerToken: NSObjectProtocol?
        }
        let state = IPCState()

        state.observerToken = DistributedNotificationCenter.default().addObserver(
            forName: ipcResponseNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self = self,
                  let userInfo = notification.userInfo,
                  let respId = userInfo["requestId"] as? String,
                  respId == requestId,
                  !state.completed else {
                return
            }
            state.completed = true
            if let token = state.observerToken {
                DistributedNotificationCenter.default().removeObserver(token)
                state.observerToken = nil
            }
            self.deleteEphemeralIPCKey(requestId: requestId)

            guard let sealedBase64 = userInfo["sealed"] as? String,
                  let combinedData = Data(base64Encoded: sealedBase64),
                  let sealedBox = try? AES.GCM.SealedBox(combined: combinedData),
                  var decryptedData = try? AES.GCM.open(sealedBox, using: ephemeralKey) else {
                self.statusLabel?.stringValue = "NexxPass vault is locked. Please unlock NexxPass first."
                return
            }

            defer {
                decryptedData.resetBytes(in: 0..<decryptedData.count)
            }

            guard let plaintext = String(data: decryptedData, encoding: .utf8), !plaintext.isEmpty else {
                self.statusLabel?.stringValue = "Credential unavailable."
                return
            }

            onDecrypted(plaintext)
        }

        var userInfo = payload
        userInfo["requestId"] = requestId

        DistributedNotificationCenter.default().postNotificationName(
            ipcRequestNotification,
            object: nil,
            userInfo: userInfo,
            deliverImmediately: true
        )

        DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) { [weak self] in
            guard let self = self, !state.completed else { return }
            state.completed = true
            if let token = state.observerToken {
                DistributedNotificationCenter.default().removeObserver(token)
                state.observerToken = nil
            }
            self.deleteEphemeralIPCKey(requestId: requestId)
            self.statusLabel?.stringValue = timeoutError
        }
    }

    private func requestSinglePasswordFromHost(item: CredentialIdentityItem) {
        performEncryptedIPC(
            payload: [
                "action": "resolve_password",
                "uuid": item.uuid
            ],
            timeoutError: "Please open and unlock NexxPass to fill this credential."
        ) { [weak self] password in
            guard let self = self else { return }
            let credential = ASPasswordCredential(user: item.username, password: password)
            self.extensionContext.completeRequest(
                withSelectedCredential: credential,
                completionHandler: nil
            )
        }
    }

    private func requestPasskeyRegistrationFromHost(pending: PendingPasskeyRegistration) {
        var payload: [String: Any] = [
            "action": "register_passkey",
            "rpId": pending.rpId,
            "userName": pending.userName,
            "userHandleB64u": Self.encodeBase64Url(pending.userHandle),
            "clientDataHashB64u": Self.encodeBase64Url(pending.clientDataHash)
        ]
        if let recordId = pending.recordIdentifier, !recordId.isEmpty {
            payload["recordUuid"] = recordId
        }

        performEncryptedIPC(
            payload: payload,
            timeoutError: "Please open and unlock NexxPass to save this passkey."
        ) { [weak self] responseJson in
            guard let self = self else { return }
            guard #available(macOS 14.0, *),
                  let jsonData = responseJson.data(using: .utf8),
                  let root = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
                  let rawIdB64u = (root["rawId"] as? String) ?? (root["id"] as? String),
                  let credentialIdData = Self.decodeBase64Url(rawIdB64u),
                  let respObj = root["response"] as? [String: Any],
                  let attestationB64u = respObj["attestationObject"] as? String,
                  let attestationData = Self.decodeBase64Url(attestationB64u) else {
                self.statusLabel?.stringValue = "Invalid passkey registration response."
                return
            }

            let registrationCredential = ASPasskeyRegistrationCredential(
                relyingParty: pending.rpId,
                clientDataHash: pending.clientDataHash,
                credentialID: credentialIdData,
                attestationObject: attestationData
            )
            self.extensionContext.completeRegistrationRequest(
                using: registrationCredential,
                completionHandler: nil
            )
        }
    }

    private func requestPasskeyAssertionFromHost(item: CredentialIdentityItem) {
        let rpId = activePasskeyRelyingParty ?? item.rpId ?? item.domain ?? ""
        guard let credIdB64u = item.credentialId, !credIdB64u.isEmpty,
              let clientDataHash = activePasskeyClientDataHash, !rpId.isEmpty else {
            self.statusLabel?.stringValue = "Missing passkey assertion challenge parameters."
            return
        }

        performEncryptedIPC(
            payload: [
                "action": "authenticate_passkey",
                "rpId": rpId,
                "credentialIdB64u": credIdB64u,
                "clientDataHashB64u": Self.encodeBase64Url(clientDataHash)
            ],
            timeoutError: "Please open and unlock NexxPass to sign in with this passkey."
        ) { [weak self] responseJson in
            guard let self = self else { return }
            guard #available(macOS 14.0, *),
                  let jsonData = responseJson.data(using: .utf8),
                  let root = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
                  let rawIdB64u = (root["rawId"] as? String) ?? (root["id"] as? String),
                  let credentialIdData = Self.decodeBase64Url(rawIdB64u),
                  let respObj = root["response"] as? [String: Any],
                  let authDataB64u = respObj["authenticatorData"] as? String,
                  let authenticatorData = Self.decodeBase64Url(authDataB64u),
                  let sigB64u = respObj["signature"] as? String,
                  let signatureData = Self.decodeBase64Url(sigB64u) else {
                self.statusLabel?.stringValue = "Invalid passkey assertion response."
                return
            }

            let userHandleData: Data
            if let handleB64u = respObj["userHandle"] as? String,
               let decoded = Self.decodeBase64Url(handleB64u) {
                userHandleData = decoded
            } else if let itemHandleB64u = item.userHandleB64u,
                      let decoded = Self.decodeBase64Url(itemHandleB64u) {
                userHandleData = decoded
            } else {
                userHandleData = Data(item.username.utf8)
            }

            let assertionCredential = ASPasskeyAssertionCredential(
                userHandle: userHandleData,
                relyingParty: rpId,
                signature: signatureData,
                clientDataHash: clientDataHash,
                authenticatorData: authenticatorData,
                credentialID: credentialIdData
            )
            self.extensionContext.completeAssertionRequest(
                using: assertionCredential,
                completionHandler: nil
            )
        }
    }

    private func storeEphemeralIPCKey(requestId: String, keyData: Data) -> Bool {
        deleteEphemeralIPCKey(requestId: requestId)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: ipcKeychainService,
            kSecAttrAccount as String: requestId,
            kSecValueData as String: keyData,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }

    private func deleteEphemeralIPCKey(requestId: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: ipcKeychainService,
            kSecAttrAccount as String: requestId
        ]
        SecItemDelete(query as CFDictionary)
    }
}
