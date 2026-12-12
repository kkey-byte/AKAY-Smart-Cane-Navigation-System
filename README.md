# AKAY

**A Smart Cane Navigation System with Caregiver Monitoring Using LiDAR Sensor**

AKAY helps blind and low-vision navigators plan walking routes, hear directions, and share trips and safety updates with a consenting caregiver. The project includes a Flutter app for both roles, an Express API, PostgreSQL storage, Firebase integrations, and web pages for account email actions.

## Roles and features

| Module | What it does | Who uses it |
| --- | --- | --- |
| Accounts and onboarding | Register, verify email, sign in, recover or change a password, and complete role-specific onboarding. The app restores signed-in sessions and routes each account to its dashboard. | Navigator and caregiver |
| Profile and accessibility | Edit profile photo and contact information, manage theme and speech preferences, and use screen-reader-friendly controls. View the app's help, privacy policy, and terms. | Navigator and caregiver |
| Search and route planning | Search for destinations by name, category, map selection, or voice. Reuse saved and recent places and view walking routes with distance and arrival estimates. | Navigator |
| Walking navigation | Start, pause, resume, cancel, or complete a route. The app uses phone GPS for turn-by-turn guidance, voice prompts, and arrival tracking. | Navigator |
| Breadcrumbs and reports | Record and save GPS paths, reopen trips on the map, and review trip metrics, walking duration, distance summaries, and recent activity. | Navigator and paired caregiver |
| Pairing and consent | Link accounts using a QR code or an alphanumeric code, then approve or decline access. Review or revoke linked accounts. Caregiver access follows active consent. | Navigator and caregiver |
| Monitoring and destinations | Switch between linked navigators, view latest available position and trip status, assign a destination, and follow its progress. Assignment and trip updates appear in notifications. | Caregiver and paired navigator |
| Health and emergency contacts | Record patient details, conditions, medication, and emergency contact information. A paired caregiver can view shared health details. | Navigator and paired caregiver |
| Smart-cane management | Provision or authorize devices through operator scripts. Register and assign a cane to a navigator, manage ownership, and view available cane GPS, battery, and status. | Navigator, paired caregiver, and deployment operator |
| Safety and notifications | Send SOS alerts, receive cane SOS or possible fall/impact reports, and acknowledge or resolve incidents. Supported devices can receive Firebase push notifications. | Navigator and paired caregiver |
| Activity logs | View account-scoped activity across connections, navigation, devices, safety, and account events. Caregivers can see entries shared through the active pairing. | Navigator and caregiver |

The deployment operator uses command-line scripts for setup and device administration. The Flutter app provides Navigator and Caregiver sign-in. Physical cane firmware and LiDAR operation require the hardware team's source and a configured device. Phone GPS can be evaluated independently.

## Source layout

| Path | Contents |
| --- | --- |
| [`lib/`](lib) | Flutter entry point, role pages, shared widgets, services, models, theme, and configuration |
| [`app_mobile_backend/`](app_mobile_backend) | Express API, identity checks, integration services, PostgreSQL schemas and migrations, and maintenance scripts |
| [`firebase/`](firebase) and [`firebase.json`](firebase.json) | Realtime Database and Firestore rules, indexes, and emulator tests |
| [`web/`](web) | Flutter web shell, messaging worker, and account email action pages |
| [`android/`](android) and [`ios/`](ios) | Native mobile build and permission configuration |
| [`test/`](test) and [`app_mobile_backend/test/`](app_mobile_backend/test) | Flutter and Node.js tests |
| [`docs/`](docs) | Feature, storage, and rollout documentation |
| [`backend_patch/`](backend_patch) | Patch for a separate backend checkout. Run the backend in `app_mobile_backend/` for this setup. |

## Technologies

- **Client** — Flutter, Dart, Firebase client SDKs, `flutter_map`, Google Maps, geolocation, text-to-speech, speech recognition, and QR scanning.
- **API and storage** — Node.js, Express, Firebase Admin SDK, and PostgreSQL. PostgreSQL stores profiles, pairings, devices, reports, audit records, and permanent trip history. Firebase Realtime Database carries live position, status, and urgent signals. Firestore is a legacy history import source.
- **Integrations** — Firebase Authentication and Cloud Messaging, SMTP through Nodemailer, Photon and optionally Nominatim for place lookup, OSRM for walking routes, and OpenStreetMap tiles. The dashboard can also use an optional Mapbox static map token.

## System requirements

- Git, Flutter 3.44.8 with Dart 3.12.2, Node.js 24 LTS with npm, and a reachable PostgreSQL server.
- Chrome for a browser run. For Android, install Android Studio and its Android SDK. For iOS development, use macOS with Xcode and CocoaPods. Use an Android phone with location, microphone, camera, and notification permissions to check the corresponding device features.
- A development Firebase project with Email/Password Authentication, Realtime Database, and Cloud Messaging for push. Set up SMTP with an approved sender for verification and password recovery.
- Java 21+ for the Firebase rules emulator suite.

## Run locally

### 1. Get the source and dependencies

```powershell
git clone https://github.com/kkey-byte/AKAY-Smart-Cane-Navigation-System.git
cd AKAY-Smart-Cane-Navigation-System
flutter doctor
flutter pub get
cd app_mobile_backend
npm ci
Copy-Item .env.example .env
```

### 2. Configure PostgreSQL and the backend

Create an empty local PostgreSQL database named `akay` and assign ownership to your development database user. In `app_mobile_backend/.env`, set `DB_HOST=127.0.0.1`, `DB_PORT=5432`, `DB_NAME=akay`, `DB_USER`, `DB_PASSWORD`, and `DB_SSL=false` for a typical local setup. Set the `SMTP_*` variables and `AKAY_EMAIL_FROM` using an approved SMTP sender. Use `CORS_ALLOWED_ORIGINS` for additional browser origins and `PORT` to override port 5000.

From `app_mobile_backend/`, use the development bootstrap to create the account, patient profile, and place tables:

```powershell
$env:AKAY_ALLOW_SCHEMA_BOOTSTRAP = 'yes'
npm start
# After the server starts, stop it with Ctrl+C.
Remove-Item Env:AKAY_ALLOW_SCHEMA_BOOTSTRAP
```

Create the phone navigation summary table before applying the migrations. Run this on the empty local database using PostgreSQL's `psql` client and your development database user:

```powershell
@'
CREATE TABLE IF NOT EXISTS navigationsessions (
  sessionid uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES users(user_id),
  deviceid text NOT NULL,
  originlatitude double precision NOT NULL,
  originlongitude double precision NOT NULL,
  originaddress text,
  destinationlatitude double precision NOT NULL,
  destinationlongitude double precision NOT NULL,
  destinationaddress text,
  starttime timestamptz NOT NULL DEFAULT now(),
  endtime timestamptz,
  totaldistance double precision NOT NULL DEFAULT 0,
  duration double precision NOT NULL DEFAULT 0,
  averagespeed double precision,
  status text NOT NULL CHECK (status IN ('Active', 'Paused', 'Completed', 'Cancelled')),
  createdat timestamptz NOT NULL DEFAULT now(),
  updatedat timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_akay_navigation_user_start
  ON navigationsessions (user_id, starttime DESC);
'@ | psql -h 127.0.0.1 -p 5432 -U YOUR_LOCAL_DB_USER -d akay -v ON_ERROR_STOP=1
```

Apply the reviewed migrations in order from `app_mobile_backend/`:

```powershell
$env:AKAY_MIGRATION_APPROVED = 'yes'
try {
    foreach ($migration in @(
        '001_pairing', '002_integrity', '004_accessible_pairing', '005_pairings',
        '006_emergency_workflow', '007_postgres_history', '008_device_location',
        '009_cane_registration_codes', '010_cane_registration_authorizations',
        '011_activity_audit'
    )) {
        npm run migrate:pairing -- "--migration=$migration" --apply
        if ($LASTEXITCODE -ne 0) { throw "Migration $migration failed" }
    }
    node scripts/migrateHealthStatus.js --apply
    if ($LASTEXITCODE -ne 0) { throw 'Patient health status migration failed' }
} finally {
    Remove-Item Env:AKAY_MIGRATION_APPROVED
}
```

The local setup uses the database owner. Migration 003 defines a runtime role for managed deployments. The place catalog starts empty. For an existing database, review the migration and storage rollout first. [Pairing rollout](docs/pairing_and_devices.md) · [Storage rollout](docs/postgres_realtime_storage.md) · [Backend guide](app_mobile_backend/README.md)

### 3. Configure Firebase

Enable the Email/Password sign-in method and create a Realtime Database in your development project. Set `FIREBASE_DATABASE_URL` in the backend environment. For Firebase Admin credentials, set `GOOGLE_APPLICATION_CREDENTIALS` to the path of a private credentials file or supply `FIREBASE_SERVICE_ACCOUNT_JSON` through your server's secret settings. Install the Firebase CLI, then run these commands from the repository root to configure Flutter for the same project. [Firebase setup for Flutter](https://firebase.google.com/docs/flutter/setup)

```powershell
firebase login
dart pub global activate flutterfire_cli
flutterfire configure --project=YOUR_FIREBASE_PROJECT_ID --platforms=android,web
firebase deploy --only database --project YOUR_FIREBASE_PROJECT_ID
```

Use the project's registered app identifiers. For iOS, include `ios` when running FlutterFire and configure the native app and APNs for push. For web push, update the client configuration in [the messaging worker](web/firebase-messaging-sw.js) to match your project and pass its public VAPID key. The [Firebase rules guide](firebase/README.md) describes the current policy and its emulator tests.

### 4. Start the API and app

From `app_mobile_backend/`, start the backend with `npm start`. Open `http://localhost:5000/` on your computer to confirm the API responds. In a second terminal, run one of these commands from the repository root:

```powershell
# Chrome
flutter run -d chrome --web-port=8080 --dart-define=API_BASE_URL=http://localhost:5000/api

# Android emulator (host computer is reachable at 10.0.2.2)
flutter run -d YOUR_ANDROID_DEVICE_ID --dart-define=API_BASE_URL=http://10.0.2.2:5000/api
```

On a physical Android phone using USB debugging, run `adb reverse tcp:5000 tcp:5000` and set `API_BASE_URL=http://127.0.0.1:5000/api`. On a shared development network, use the computer's reachable LAN address and allow port 5000 through its firewall. Use HTTPS for hosted or release builds.

| Flutter build setting | Use |
| --- | --- |
| `API_BASE_URL` | Backend base URL ending in `/api`. Set this explicitly for hosted builds. |
| `API_LAN_HOST` | Optional Android development fallback when `API_BASE_URL` is empty. |
| `GOOGLE_MAPS_API_KEY` | Optional restricted native Maps client key. Android also reads it from `android/local.properties`. The app can use OpenStreetMap without it. |
| `FCM_WEB_VAPID_KEY` | Public web push key for the Firebase project. |
| `MAPBOX_ACCESS_TOKEN` | Optional public token for the dashboard's static map. |
| `NOMINATIM_BASE_URL`, `OSRM_FOOT_BASE_URL` | Optional client geocoding and routing overrides. |
| `AKAY_TRIP_RETENTION_DAYS` | Optional trip retention setting. Check the backend policy before changing it. |

Keep passwords, SMTP credentials, database credentials, Firebase Admin credentials, and device provisioning files outside Git. Flutter build settings are bundled into the app, so use them only for client configuration. The backend template contains placeholders for private values.

## Verify the system

```powershell
# From the repository root
flutter analyze
flutter test

# From app_mobile_backend/
node --test test/*.test.js
```

The PostgreSQL integration tests use a dedicated local fixture server on port 55439. The verification email integration test uses a Firebase Auth emulator and a local SMTP inbox. For a manual check with test data, register one account of each role, verify both emails, grant pairing consent, start a short route with GPS, confirm that the caregiver sees the update, review the saved trip, then revoke consent and confirm access ends. Exercise physical cane telemetry and push delivery with a provisioned prototype and supported devices. [Account email tests](app_mobile_backend/README.md#account-verification) · [Firebase emulator tests](firebase/README.md)

## Hosting and evaluator access

- **Evaluator source access** — The GitHub repository is public and can be opened without a collaborator invitation. [AKAY on GitHub](https://github.com/kkey-byte/AKAY-Smart-Cane-Navigation-System)
- **Hosted app or landing page** — Add the verified public URL for the evaluation build here when the team confirms it. This checkout contains the landing screen, Flutter web entry point, and a dedicated account email action configuration. The account email action page is used for verification and password reset.
- For a web evaluation deployment, deploy the API over HTTPS and add the web origin to `CORS_ALLOWED_ORIGINS`. Run `flutter build web --dart-define=API_BASE_URL=https://YOUR_API_HOST/api` and publish `build/web/` to your chosen static host. Verify the app URL and test both roles against the evaluation backend before submitting the link.

## Development team

- Mariel Joyce Batulanon
- Regine Kris Cadiao
- Glaisa Mae Curato
