import Foundation
import Security

/// Checks who is on the other end of the AutoFill fill socket, for both its
/// ends: the app (MacOSAutofillHandler) and the Credential Provider extension
/// (FillSocketClient). build_credential_provider.sh compiles this file into the
/// extension too, so the two checks can't drift apart.
///
/// The socket file sits in the App Group container, which any process the user
/// runs can reach, so the file's permissions prove nothing. What does is the
/// peer's code, found from the audit token the kernel recorded at connect time
/// (not a pid, which can be reused):
/// - it must be the expected bundle, at the expected path (the app, or the
///   extension inside this very app), with a valid signature;
/// - its signing identifier must match that bundle's identifier;
/// - when this process is signed by a team, the peer must be signed by the
///   same team through an Apple-issued certificate. Ad-hoc development builds
///   have no team, so there the path and identifier are what is checked.
enum FillPeer {
  static func check(_ fd: Int32, bundleURL: URL, identifier: String) -> Bool {
    var peerUid: uid_t = 0
    var peerGid: gid_t = 0
    guard getpeereid(fd, &peerUid, &peerGid) == 0, peerUid == getuid() else { return false }

    var token = audit_token_t()
    var length = socklen_t(MemoryLayout<audit_token_t>.size)
    guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &length) == 0,
          Int(length) == MemoryLayout<audit_token_t>.size
    else { return false }
    let tokenData = withUnsafeBytes(of: &token) { Data($0) }

    var codeRef: SecCode?
    let attributes = [kSecGuestAttributeAudit: tokenData] as CFDictionary
    guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &codeRef) == errSecSuccess,
          let code = codeRef,
          let peerPath = path(of: code)
    else { return false }

    // SecCodeCopyPath gives a bundle's root; accept its executable too.
    let expected = bundleURL.resolvingSymlinksInPath().standardizedFileURL.path
    let expectedExec = Bundle(url: bundleURL)?.executableURL?
      .resolvingSymlinksInPath().standardizedFileURL.path
    guard peerPath == expected || peerPath == expectedExec else { return false }

    var requirementText = "identifier \"\(identifier)\""
    if let team = ownTeamIdentifier() {
      requirementText += " and anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
    }
    var requirement: SecRequirement?
    guard SecRequirementCreateWithString(requirementText as CFString, [], &requirement) == errSecSuccess,
          let req = requirement
    else { return false }
    return SecCodeCheckValidity(code, [], req) == errSecSuccess
  }

  private static func path(of code: SecCode) -> String? {
    var staticRef: SecStaticCode?
    guard SecCodeCopyStaticCode(code, [], &staticRef) == errSecSuccess, let staticCode = staticRef else {
      return nil
    }
    var urlRef: CFURL?
    guard SecCodeCopyPath(staticCode, [], &urlRef) == errSecSuccess, let url = urlRef as URL? else {
      return nil
    }
    return url.resolvingSymlinksInPath().standardizedFileURL.path
  }

  /// This process's signing team, or nil for an ad-hoc signature.
  static func ownTeamIdentifier() -> String? {
    var selfRef: SecCode?
    var staticRef: SecStaticCode?
    guard SecCodeCopySelf([], &selfRef) == errSecSuccess, let me = selfRef,
          SecCodeCopyStaticCode(me, [], &staticRef) == errSecSuccess, let staticCode = staticRef
    else { return nil }
    var info: CFDictionary?
    guard SecCodeCopySigningInformation(
      staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
      let dict = info as? [String: Any],
      let team = dict[kSecCodeInfoTeamIdentifier as String] as? String,
      !team.isEmpty
    else { return nil }
    return team
  }
}
