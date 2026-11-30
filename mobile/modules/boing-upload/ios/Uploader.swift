import Foundation
import UIKit

/**
 Uploads the kept jumps, as android/…/UploadService.kt does. Every folder in `dir` that has a `.ready`
 file is one jump (its clip and session.json), sent in name order: its files one by one, clips first and
 session.json last (PUT <server>/upload?session=<folder>_<phone>&name=…), then POST <server>/done, then
 the folder is deleted from the phone. A folder stays until the server has confirmed everything, so a
 failed round only means another try after a wait (5 s, doubling to 5 min); after 8 rounds without
 progress it gives up until the app next asks (a new clip, a start).

 The clips go through a background URLSession, one at a time, so they keep uploading while the app is
 suspended or closed; iOS wakes (or relaunches) the app in the background when one ends. The jump is then
 finished at once with two small requests on an ordinary session (session.json, /done; inside a
 background task, before iOS is told the wake is handled), and the next jump's clip is queued. That is
 one wake per jump: iOS delays each further wake (a minute, then two, …) and treats requests made in the
 background as discretionary, so a request per wake would take minutes per jump. A retry's wait is the
 next clip's `earliestBeginDate`, so it also happens in the background.

 The folders on disk are the only state: each clip request carries where it is in its round (`Step`, in
 its taskDescription), so after a relaunch the work goes on from the request that ended, and anything
 unclear just starts a fresh round.
 */
final class Uploader: NSObject, URLSessionDataDelegate {
  static let shared = Uploader()
  static let sessionId = "\(Bundle.main.bundleIdentifier ?? "boing").upload"

  private static let maxRoundsWithoutProgress = 8
  private static let firstWait: TimeInterval = 5
  private static let maxWait: TimeInterval = 300
  private static let configKey = "boingUploadConfig"
  private static let sessionJson = "session.json"

  struct Config: Codable {
    let dir: String
    let server: String
    let phone: String
    let key: String
  }

  /** A clip request: its folder and file, and the rest of its round. */
  private struct Step: Codable {
    let folder: String
    let file: String
    let round: Round
  }

  private struct Round: Codable {
    /** The round's folders after the current one. */
    var rest: [String]
    /** A folder was sent (and deleted) in this round. */
    var progress = false
    /** Rounds in a row without progress before this one. */
    var misses = 0
    /** The wait before the next round if this one makes no progress. */
    var wait = Uploader.firstWait
  }

  /** Everything below runs on this queue (the sessions' delegate queue too). */
  private let queue = DispatchQueue(label: "boing-upload")
  private var session: URLSession?
  private lazy var direct: URLSession = {
    let c = URLSessionConfiguration.ephemeral
    c.timeoutIntervalForRequest = 20
    c.timeoutIntervalForResource = 25
    let q = OperationQueue()
    q.underlyingQueue = queue
    return URLSession(configuration: c, delegate: nil, delegateQueue: q)
  }()
  private var config: Config?
  /** The session's tasks from before this process are known (getAllTasks has answered). */
  private var synced = false
  /** start() came before `synced`. */
  private var startPending = false
  /** start() came while busy: a fresh round once this one ends. */
  private var rescan = false
  /** Clip requests in flight (normally one), with the time a waiting retry may start. */
  private var tasks: [Int: (task: URLSessionTask, step: Step, notBefore: Date?)] = [:]
  /** Clip requests cancelled on purpose: their completion is ignored. */
  private var cancelled = Set<Int>()
  /** A jump is being finished (session.json, /done) on `direct`. */
  private var finishing = false
  private var finishTask: URLSessionTask?
  /** Bumped by stop(): a finish from before it is dropped. */
  private var generation = 0
  /** iOS's completion handler for a background wake, called once the events are in and the jump finished. */
  private var eventsDone: (() -> Void)?
  private var eventsDelivered = false

  private var busy: Bool { !tasks.isEmpty || finishing }

  // MARK: - Called by the module and the app delegate

  /** Sends what is ready, or, while busy, looks again once the current round ends. */
  func start(_ c: Config) {
    queue.async {
      self.config = c
      if let data = try? JSONEncoder().encode(c) { UserDefaults.standard.set(data, forKey: Uploader.configKey) }
      self.ensureSession()
      if self.synced { self.kick() } else { self.startPending = true }
    }
  }

  /** Cancels everything (consent withdrawn); nothing is sent until the next start(). */
  func stop() {
    queue.async {
      self.config = nil
      self.startPending = false
      self.rescan = false
      self.generation += 1
      UserDefaults.standard.removeObject(forKey: Uploader.configKey)
      self.finishTask?.cancel()
      for (id, t) in self.tasks {
        self.cancelled.insert(id)
        t.task.cancel()
      }
      self.tasks.removeAll()
      // Also the requests of an earlier run of the app (the session outlives it).
      self.ensureSession()
      self.session?.getAllTasks { all in
        self.queue.async {
          // A start() since then has its own requests in `tasks`.
          for t in all where self.tasks[t.taskIdentifier] == nil && t.state != .completed {
            self.cancelled.insert(t.taskIdentifier)
            t.cancel()
          }
        }
      }
    }
  }

  /** iOS woke the app for this session's events: reconnect to it, and report back once they're handled. */
  func handleEvents(completion: @escaping () -> Void) {
    queue.async {
      self.eventsDone = completion
      self.eventsDelivered = false
      if self.config == nil, let data = UserDefaults.standard.data(forKey: Uploader.configKey) {
        self.config = try? JSONDecoder().decode(Config.self, from: data)
      }
      self.ensureSession()
    }
  }

  // MARK: - Rounds

  private func ensureSession() {
    guard session == nil else { return }
    let c = URLSessionConfiguration.background(withIdentifier: Uploader.sessionId)
    c.sessionSendsLaunchEvents = true
    c.isDiscretionary = false
    c.timeoutIntervalForRequest = 120
    let delegateQueue = OperationQueue()
    delegateQueue.maxConcurrentOperationCount = 1
    delegateQueue.underlyingQueue = queue
    let s = URLSession(configuration: c, delegate: self, delegateQueue: delegateQueue)
    session = s
    // Requests started by an earlier run of the app are still running (or waiting): wait for them.
    s.getAllTasks { all in
      self.queue.async {
        for t in all where self.tasks[t.taskIdentifier] == nil && !self.cancelled.contains(t.taskIdentifier)
          && t.state != .completed && t.state != .canceling {
          // Kept only while uploads are on (stop() clears the config) and the request says where it is.
          if self.config != nil, let step = Uploader.decode(t.taskDescription) {
            self.tasks[t.taskIdentifier] = (t, step, t.earliestBeginDate)
          } else {
            self.cancelled.insert(t.taskIdentifier)
            t.cancel()
          }
        }
        self.synced = true
        if self.startPending {
          self.startPending = false
          self.kick()
        }
      }
    }
  }

  private func kick() {
    guard config != nil else { return }
    if !busy { return beginRound(Round(rest: [])) }
    // Only a retry waiting for its time: a new start (a new clip, the app opened) tries now.
    let now = Date()
    if !finishing && tasks.values.allSatisfy({ ($0.notBefore ?? .distantPast) > now && $0.task.countOfBytesSent == 0 }) {
      for (id, t) in tasks {
        cancelled.insert(id)
        t.task.cancel()
      }
      tasks.removeAll()
      return beginRound(Round(rest: []))
    }
    rescan = true
  }

  /** A new round over the folders that are ready now, keeping the backoff of `previous`. */
  private func beginRound(_ previous: Round, after wait: TimeInterval = 0) {
    var r = previous
    r.rest = readyFolders()
    r.progress = false
    if r.rest.isEmpty {
      // Nothing (left) to send: done until the next start().
      rescan = false
      return
    }
    nextFolder(r, notBefore: wait > 0 ? Date().addingTimeInterval(wait) : nil)
  }

  /** Starts the next folder of the round (its first clip, or its finish), or ends the round. */
  private func nextFolder(_ round: Round, notBefore: Date? = nil) {
    var r = round
    while !r.rest.isEmpty {
      let folder = r.rest.removeFirst()
      guard let files = filesToSend(folder) else { continue } // gone meanwhile
      if let clip = files.first(where: { $0 != Uploader.sessionJson }) {
        return send(Step(folder: folder, file: clip, round: r), notBefore: notBefore)
      }
      return finish(folder, r)
    }
    endRound(r)
  }

  private func endRound(_ r: Round) {
    guard config != nil else { return }
    if r.progress || rescan {
      // As on Android: progress means another round right away; so does a start() that came meanwhile.
      rescan = false
      return beginRound(Round(rest: []))
    }
    if r.misses + 1 >= Uploader.maxRoundsWithoutProgress { return } // until the next start()
    var next = r
    next.misses += 1
    next.wait = min(r.wait * 2, Uploader.maxWait)
    beginRound(next, after: r.wait)
  }

  private func request(_ path: String, folder: String, name: String? = nil) -> URLRequest? {
    guard let config else { return nil }
    var s = "\(config.server)/\(path)?session=\(Uploader.encodeQuery("\(folder)_\(config.phone)"))"
    if let name { s += "&name=\(Uploader.encodeQuery(name))" }
    guard let url = URL(string: s) else { return nil }
    var r = URLRequest(url: url)
    if name != nil {
      r.httpMethod = "PUT"
      r.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
    } else {
      r.httpMethod = "POST"
    }
    if !config.key.isEmpty { r.setValue(config.key, forHTTPHeaderField: "X-Boing-Key") }
    return r
  }

  /** Queues a clip on the background session. */
  private func send(_ step: Step, notBefore: Date?) {
    guard let session, let request = request("upload", folder: step.folder, name: step.file) else { return endRound(step.round) }
    let task = session.uploadTask(with: request, fromFile: folderURL(step.folder).appendingPathComponent(step.file))
    task.taskDescription = Uploader.encode(step)
    if let notBefore { task.earliestBeginDate = notBefore }
    tasks[task.taskIdentifier] = (task, step, notBefore)
    task.resume()
  }

  /** The clips are in: sends session.json and /done right away, deletes the folder, and goes on with the round. */
  private func finish(_ folder: String, _ round: Round) {
    finishing = true
    let gen = generation
    var background = UIBackgroundTaskIdentifier.invalid
    background = UIApplication.shared.beginBackgroundTask(withName: "boing-upload") { [weak self] in
      // Out of time: the folder is tried again later.
      self?.queue.async { self?.finishTask?.cancel() }
      UIApplication.shared.endBackgroundTask(background)
    }
    let end = { (ok: Bool) in
      UIApplication.shared.endBackgroundTask(background)
      self.finishTask = nil
      self.finishing = false
      guard gen == self.generation, self.config != nil else { return self.reportEvents() }
      var r = round
      if ok {
        // /done confirmed: the server has the whole jump.
        try? FileManager.default.removeItem(at: self.folderURL(folder))
        r.progress = true
      }
      self.nextFolder(r)
      self.reportEvents()
    }
    let done = {
      guard gen == self.generation, let req = self.request("done", folder: folder) else { return end(false) }
      self.run(self.direct.uploadTask(with: req, from: Data()) { _, response, error in
        end(Uploader.ok(response, error))
      })
    }
    let json = folderURL(folder).appendingPathComponent(Uploader.sessionJson)
    guard FileManager.default.fileExists(atPath: json.path) else { return done() }
    guard let req = request("upload", folder: folder, name: Uploader.sessionJson) else { return end(false) }
    run(direct.uploadTask(with: req, fromFile: json) { _, response, error in
      Uploader.ok(response, error) ? done() : end(false)
    })
  }

  private func run(_ task: URLSessionTask) {
    finishTask = task
    task.resume()
  }

  /** Tells iOS a background wake is handled: its events are delivered and no jump is being finished. */
  private func reportEvents() {
    guard eventsDelivered, !finishing, let done = eventsDone else { return }
    eventsDone = nil
    eventsDelivered = false
    DispatchQueue.main.async(execute: done)
  }

  // MARK: - URLSessionDelegate (the background session)

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    let id = task.taskIdentifier
    if cancelled.remove(id) != nil { return }
    let known = tasks.removeValue(forKey: id)?.step
    guard config != nil else { return }
    // Something else still running (not normally): it carries on the round.
    guard !busy else { return }
    guard let step = known ?? Uploader.decode(task.taskDescription) else { return beginRound(Round(rest: [])) }
    guard Uploader.ok(task.response, error) else { return nextFolder(step.round) } // tried again later
    guard let files = filesToSend(step.folder) else { return nextFolder(step.round) }
    let clips = files.filter { $0 != Uploader.sessionJson }
    if let i = clips.firstIndex(of: step.file), i + 1 < clips.count {
      return send(Step(folder: step.folder, file: clips[i + 1], round: step.round), notBefore: nil)
    }
    finish(step.folder, step.round)
  }

  func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
    eventsDelivered = true
    reportEvents()
  }

  // MARK: - Folders

  private func folderURL(_ name: String) -> URL {
    URL(fileURLWithPath: config?.dir ?? "", isDirectory: true).appendingPathComponent(name, isDirectory: true)
  }

  private func readyFolders() -> [String] {
    guard let dir = config?.dir, let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return [] }
    return names.filter { name in
      var isDir: ObjCBool = false
      return FileManager.default.fileExists(atPath: folderURL(name).path, isDirectory: &isDir) && isDir.boolValue
        && FileManager.default.fileExists(atPath: folderURL(name).appendingPathComponent(".ready").path)
    }.sorted()
  }

  /** The folder's visible files in sending order (session.json last), or nil if it isn't ready (any more). */
  private func filesToSend(_ folder: String) -> [String]? {
    let dir = folderURL(folder)
    guard FileManager.default.fileExists(atPath: dir.appendingPathComponent(".ready").path),
          let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return nil }
    return names.filter { name in
      var isDir: ObjCBool = false
      return !name.hasPrefix(".") && FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path, isDirectory: &isDir)
        && !isDir.boolValue
    }.sorted { a, b in a == Uploader.sessionJson ? false : b == Uploader.sessionJson ? true : a < b }
  }

  // MARK: - Helpers

  private static func ok(_ response: URLResponse?, _ error: Error?) -> Bool {
    error == nil && (200..<300).contains((response as? HTTPURLResponse)?.statusCode ?? 0)
  }

  /** Like Java's URLEncoder (which the Android service uses): letters, digits and `-._*` stay. */
  private static func encodeQuery(_ s: String) -> String {
    var allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
    allowed.insert(charactersIn: "-._*")
    return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
  }

  private static func encode(_ step: Step) -> String? {
    (try? JSONEncoder().encode(step)).flatMap { String(data: $0, encoding: .utf8) }
  }

  private static func decode(_ s: String?) -> Step? {
    s.flatMap { $0.data(using: .utf8) }.flatMap { try? JSONDecoder().decode(Step.self, from: $0) }
  }
}
