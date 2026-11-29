# EvenBill Push Notifications Setup Guide

Push notifications in EvenBill use **Firebase Cloud Messaging (FCM HTTP v1)** on the FastAPI backend and `firebase_core` + `firebase_messaging` + `flutter_local_notifications` on Flutter.

If Firebase project files or Render server credentials are absent, EvenBill **honestly reports `"Not configured"`** in Settings while keeping all in-app notifications active.

## Required External Credentials (Not Stored in Git)

1. **Android (`mobile/android/app/google-services.json`)**
   - In Firebase Console, register Android app package `com.evenbill.evenbill`.
   - Download `google-services.json` and place it at `mobile/android/app/google-services.json`.
   - `mobile/android/app/build.gradle.kts` automatically applies `com.google.gms.google-services` whenever `google-services.json` exists.

2. **iOS (`mobile/ios/Runner/GoogleService-Info.plist` & APNs Key)**
   - In Firebase Console, register iOS bundle ID (`com.evenbill.evenbill`).
   - Place `GoogleService-Info.plist` in `mobile/ios/Runner/` (added to the Xcode Runner target).
   - In Apple Developer Portal, create an APNs Auth Key (`.p8`) and upload it under Firebase Project Settings -> Cloud Messaging -> Apple app configuration.
   - In Xcode, open `mobile/ios/Runner.xcworkspace` and enable **Signing & Capabilities -> Push Notifications** and **Background Modes -> Remote notifications** (`UIBackgroundModes: remote-notification` is already configured in `Info.plist`).

3. **Backend (`Render` Environment Secrets & Migration)**
   - Run database migration `0005_push_device_tokens` against a verified Postgres backup (`alembic upgrade head`).
   - Provision Render secret environment variables:
     - `PUSH_NOTIFICATIONS_ENABLED=true`
     - `FCM_PROJECT_ID=<your-firebase-project-id>`
     - `FIREBASE_SERVICE_ACCOUNT_JSON=<raw-json-of-firebase-adminsdk-service-account>`
