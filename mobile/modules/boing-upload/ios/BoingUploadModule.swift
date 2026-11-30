import ExpoModulesCore

public class BoingUploadModule: Module {
  public func definition() -> ModuleDefinition {
    Name("BoingUpload")

    // A clip was kept, or the app started: send what is ready (see Uploader.swift).
    Function("start") { (dir: String, server: String, phoneId: String, key: String) in
      var s = server
      while s.hasSuffix("/") { s.removeLast() }
      Uploader.shared.start(Uploader.Config(dir: dir, server: s, phone: phoneId, key: key))
    }

    // Consent withdrawn: cancel what is in flight.
    Function("stop") {
      Uploader.shared.stop()
    }
  }
}
