import ExpoModulesCore

/** iOS wakes or relaunches the app when the upload session has news (a request ended in the background). */
public class BoingUploadAppDelegateSubscriber: ExpoAppDelegateSubscriber {
  public func application(
    _ application: UIApplication,
    handleEventsForBackgroundURLSession identifier: String,
    completionHandler: @escaping () -> Void
  ) {
    // Expo passes every session's wake to every subscriber and calls iOS's handler once all of them have
    // called theirs: other sessions' wakes are none of ours.
    guard identifier == Uploader.sessionId else { return completionHandler() }
    Uploader.shared.handleEvents {
      completionHandler()
      // expo-file-system's handler keeps the handler of every session it is shown and only calls it for its
      // own, so iOS's handler would never be called: let it go of ours.
      let release = NSSelectorFromString("invokeCompletionHandlerForSessionIdentifier:")
      for s in ExpoAppDelegateSubscriberRepository.subscribers where s !== self && s.responds(to: release) {
        _ = (s as AnyObject).perform(release, with: identifier)
      }
    }
  }
}
