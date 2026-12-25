import Cocoa
import Darwin
import FlutterMacOS
import LocalAuthentication

/// A Unix socket in the user's home that hands length-prefixed messages to
/// Dart and returns Dart's reply. The SSH agent (`MacOSSshAgent`) and the
/// `nxp` CLI agent (`MacOSCliAgent`) are two instances of it.
///
/// This class only moves bytes and asks the user: the message is parsed and
/// answered in Dart and Rust, and no secret is kept here. Dart asks for
/// approval through `confirm`, which shows the system Touch ID / password
/// prompt.
///
/// The app is sandboxed, so the socket is bound in its container home (like
/// the browser host's `.nxp.sock`) and `~/<linkName>` is a symlink to it,
/// allowed by a home-relative file exception for that one path.
///
/// Framing: a 4-byte big-endian length, then the message. Only the logged-in
/// user's own processes are served (`getpeereid`), at most
/// `maxConnections` at once; anything but a well-formed reply in time is
/// answered with `failureReply`.
final class MacOSSocketAgent {
  struct Config {
    /// For log lines: "ssh agent", "cli agent".
    let tag: String
    let channelName: String
    /// The socket's file name in the container and in the real home.
    let linkName: String
    let maxMessage: Int
    let failureReply: Data
    /// The prompt's reason when Dart sends none.
    let defaultReason: String
  }

  /// How long one request may wait for Dart (and the user's approval).
  static let replyTimeout: DispatchTimeInterval = .seconds(120)
  /// Open connections served at once; more are closed on accept, so a
  /// runaway script cannot use up threads or file descriptors.
  static let maxConnections = 64

  let config: Config

  init(config: Config) {
    self.config = config
    acceptQueue = DispatchQueue(label: "com.nexxserve.nexxpass.\(config.linkName)")
  }

  private var channel: FlutterMethodChannel?
  private let acceptQueue: DispatchQueue
  private let stateLock = NSLock()
  private var listenFd: Int32 = -1
  private var nextConnection = 0
  private var openConnections = 0
  private var linkProblem: String?

  /// Where the socket is bound: the container home when sandboxed.
  var socketPath: String { NSHomeDirectory() + "/" + config.linkName }

  /// The user's real home; `NSHomeDirectory()` is the container in a sandbox.
  static var realHome: String {
    if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
      return String(cString: dir)
    }
    return NSHomeDirectory()
  }

  var linkPath: String { Self.realHome + "/" + config.linkName }

  func register(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: config.channelName, binaryMessenger: messenger)
    self.channel = channel
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(FlutterError(code: "UNAVAILABLE", message: nil, details: nil))
        return
      }
      switch call.method {
      case "start":
        self.start { result(self.status()) }
      case "stop":
        self.stop()
        result(self.status())
      case "status":
        result(self.status())
      case "confirm":
        let args = call.arguments as? [String: Any]
        self.confirm(reason: args?["reason"] as? String ?? self.config.defaultReason, result: result)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  // MARK: - Status

  private var isRunning: Bool {
    stateLock.lock()
    defer { stateLock.unlock() }
    return listenFd >= 0
  }

  private func status() -> [String: Any] {
    let link = linkPath
    var linked = false
    if link == socketPath {
      linked = isRunning
    } else if let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: link) {
      linked = dest == socketPath
    }
    return [
      "running": isRunning,
      "socketPath": socketPath,
      "linkPath": link,
      "linked": linked,
      "linkProblem": linkProblem ?? "",
    ]
  }

  // MARK: - Listener

  private func start(_ done: @escaping () -> Void) {
    if isRunning {
      ensureLink()
      done()
      return
    }
    let path = socketPath
    acceptQueue.async { [weak self] in
      guard let self = self else { return }
      let fd = self.bindListener(path)
      self.stateLock.lock()
      self.listenFd = fd
      self.stateLock.unlock()
      DispatchQueue.main.async {
        if fd >= 0 { self.ensureLink() }
        done()
      }
      guard fd >= 0 else { return }
      while true {
        let client = accept(fd, nil, nil)
        if client < 0 {
          if errno == EINTR { continue }
          break
        }
        self.stateLock.lock()
        guard self.openConnections < Self.maxConnections else {
          self.stateLock.unlock()
          NSLog("[NexxPass] \(self.config.tag): too many connections, closing one")
          close(client)
          continue
        }
        self.openConnections += 1
        self.nextConnection += 1
        let id = self.nextConnection
        self.stateLock.unlock()
        Thread.detachNewThread { [weak self] in
          self?.serve(client, connection: id)
          self?.connectionEnded()
        }
      }
    }
  }

  private func connectionEnded() {
    stateLock.lock()
    openConnections -= 1
    stateLock.unlock()
  }

  private func bindListener(_ path: String) -> Int32 {
    unlink(path)
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return -1 }
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let pathBytes = Array(path.utf8CString)
    guard pathBytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else {
      NSLog("[NexxPass] \(config.tag): socket path too long")
      close(fd)
      return -1
    }
    withUnsafeMutableBytes(of: &addr.sun_path) { raw in
      raw.baseAddress?.copyMemory(from: pathBytes, byteCount: pathBytes.count)
    }
    let bound = withUnsafePointer(to: &addr) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    guard bound == 0, chmod(path, 0o600) == 0, listen(fd, 16) == 0 else {
      NSLog("[NexxPass] \(config.tag): bind/listen failed (\(errno))")
      close(fd)
      return -1
    }
    return fd
  }

  /// Closes the listener and tidies the socket file and its home link.
  /// Called when the agent is turned off, when the app quits, and at launch
  /// with the agent off (to clear what a crash or force-quit left behind).
  /// Leaves both alone while something else still answers on the socket:
  /// another NexxPass instance shares this container and path.
  func stop() {
    stateLock.lock()
    let fd = listenFd
    listenFd = -1
    stateLock.unlock()
    if fd >= 0 {
      shutdown(fd, SHUT_RDWR)
      close(fd)
    }
    guard !Self.socketIsLive(socketPath) else { return }
    unlink(socketPath)
    removeLink()
  }

  /// Whether a listener answers at `path`. Only a refused connection or a
  /// missing file counts as dead; any other error keeps the files.
  private static func socketIsLive(_ path: String) -> Bool {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return true }
    defer { close(fd) }
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let pathBytes = Array(path.utf8CString)
    guard pathBytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else { return false }
    withUnsafeMutableBytes(of: &addr.sun_path) { raw in
      raw.baseAddress?.copyMemory(from: pathBytes, byteCount: pathBytes.count)
    }
    let connected = withUnsafePointer(to: &addr) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    if connected == 0 { return true }
    return errno != ECONNREFUSED && errno != ENOENT
  }

  /// Points the home link at the socket. Never replaces a file that is
  /// not a symlink: that is not ours.
  private func ensureLink() {
    let link = linkPath
    let target = socketPath
    linkProblem = nil
    guard link != target else { return }
    let fm = FileManager.default
    if let dest = try? fm.destinationOfSymbolicLink(atPath: link) {
      if dest == target { return }
      unlink(link)
    } else if fm.fileExists(atPath: link) || (try? fm.attributesOfItem(atPath: link)) != nil {
      linkProblem = "\(link) already exists and is not a link NexxPass made"
      return
    }
    if symlink(target, link) != 0 {
      linkProblem = "Could not create \(link) (\(String(cString: strerror(errno))))"
    }
  }

  private func removeLink() {
    let link = linkPath
    guard link != socketPath,
          let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: link),
          dest == socketPath
    else { return }
    unlink(link)
  }

  // MARK: - One client

  private struct Peer {
    let pid: pid_t
    let name: String
    let path: String
    let parentName: String
    /// The client's working directory, from the kernel.
    let cwd: String
  }

  private func serve(_ fd: Int32, connection: Int) {
    defer {
      close(fd)
      DispatchQueue.main.async { [weak self] in
        self?.channel?.invokeMethod("closed", arguments: ["connection": connection])
      }
    }
    var noSigPipe: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
    // ssh can hold the connection for a whole session; idle ones are dropped.
    var tv = timeval(tv_sec: 600, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

    // Only the logged-in user's own processes. The socket's 0600 mode says
    // the same, but the kernel's answer is what counts.
    var uid: uid_t = 0
    var gid: gid_t = 0
    guard getpeereid(fd, &uid, &gid) == 0, uid == getuid() else {
      NSLog("[NexxPass] \(config.tag): refused a peer of another user")
      return
    }
    let peer = Self.peer(of: fd)

    while true {
      guard let header = Self.readExactly(fd, 4) else { return }
      let size = Int(header.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }.bigEndian)
      guard size > 0, size <= config.maxMessage, let body = Self.readExactly(fd, size) else { return }
      let reply = ask(message: body, peer: peer, connection: connection)
      var length = UInt32(reply.count).bigEndian
      guard Self.writeAll(fd, Data(bytes: &length, count: 4) + reply) else { return }
    }
  }

  /// Hands one message to Dart and waits for the reply bytes. Anything but
  /// a well-formed reply in time is answered with `SSH_AGENT_FAILURE`.
  private func ask(message: Data, peer: Peer, connection: Int) -> Data {
    let done = DispatchSemaphore(value: 0)
    let lock = NSLock()
    var reply = config.failureReply
    let args: [String: Any] = [
      "connection": connection,
      "message": FlutterStandardTypedData(bytes: message),
      "pid": Int(peer.pid),
      "process": peer.name,
      "path": peer.path,
      "parent": peer.parentName,
      "cwd": peer.cwd,
    ]
    DispatchQueue.main.async { [weak self] in
      guard let channel = self?.channel else {
        done.signal()
        return
      }
      channel.invokeMethod("request", arguments: args) { result in
        if let bytes = result as? FlutterStandardTypedData, !bytes.data.isEmpty {
          lock.lock()
          reply = bytes.data
          lock.unlock()
        }
        done.signal()
      }
    }
    if done.wait(timeout: .now() + Self.replyTimeout) == .timedOut {
      return config.failureReply
    }
    lock.lock()
    defer { lock.unlock() }
    return reply
  }

  // MARK: - Approval

  private func confirm(reason: String, result: @escaping FlutterResult) {
    let context = LAContext()
    context.localizedFallbackTitle = "Use Password"
    var error: NSError?
    // Touch ID, or the login password when Touch ID is unavailable.
    guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
      result(false)
      return
    }
    // No NSApp.activate: the system sheet shows over Terminal, and focus
    // stays where the user is typing.
    context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { ok, _ in
      DispatchQueue.main.async { result(ok) }
    }
  }

  // MARK: - Helpers

  private static func peer(of fd: Int32) -> Peer {
    var pid: pid_t = 0
    var len = socklen_t(MemoryLayout<pid_t>.size)
    guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &len) == 0, pid > 0 else {
      return Peer(pid: 0, name: "", path: "", parentName: "", cwd: "")
    }
    let path = processPath(pid)
    var parentName = ""
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    if proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_ppid > 1 {
      parentName = (processPath(pid_t(info.pbi_ppid)) as NSString).lastPathComponent
    }
    return Peer(
      pid: pid,
      name: (path as NSString).lastPathComponent,
      path: path,
      parentName: parentName,
      cwd: workingDirectory(pid)
    )
  }

  private static func workingDirectory(_ pid: pid_t) -> String {
    var info = proc_vnodepathinfo()
    let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return "" }
    return withUnsafeBytes(of: &info.pvi_cdir.vip_path) { raw in
      guard let base = raw.bindMemory(to: CChar.self).baseAddress else { return "" }
      return String(cString: base)
    }
  }

  private static func processPath(_ pid: pid_t) -> String {
    var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
    guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return "" }
    return String(cString: buffer)
  }

  private static func readExactly(_ fd: Int32, _ count: Int) -> Data? {
    var data = Data(count: count)
    var offset = 0
    while offset < count {
      let n = data.withUnsafeMutableBytes { raw -> Int in
        guard let base = raw.baseAddress else { return -1 }
        return read(fd, base + offset, count - offset)
      }
      if n < 0, errno == EINTR { continue }
      if n <= 0 { return nil }
      offset += n
    }
    return data
  }

  private static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
    data.withUnsafeBytes { raw -> Bool in
      guard let base = raw.baseAddress else { return false }
      var offset = 0
      while offset < data.count {
        let n = write(fd, base + offset, data.count - offset)
        if n < 0, errno == EINTR { continue }
        if n <= 0 { return false }
        offset += n
      }
      return true
    }
  }
}
