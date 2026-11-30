import { requireOptionalNativeModule } from "expo-modules-core";

interface BoingUploadNative {
  start(dir: string, server: string, phoneId: string, key: string): void;
  stop(): void;
}

const native = requireOptionalNativeModule<BoingUploadNative>("BoingUpload");

/**
 * Starts (or wakes) the upload of every ready jump folder in `dir`: a foreground service on Android
 * (android/…/UploadService.kt), a background URLSession on iOS (ios/Uploader.swift) that carries on
 * while the app is suspended or closed. Does nothing where there is no native module (tests).
 */
export function startUploads(dir: string, server: string, phoneId: string, key: string): void {
  native?.start(dir, server, phoneId, key);
}

/** Stops the uploads, also any request in progress (consent withdrawn). */
export function stopUploads(): void {
  native?.stop();
}
