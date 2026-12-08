## MODIFIED Requirements

### Requirement: Interim store root
Debug and credential-free ad hoc Release SHALL keep the library under `~/Library/Application Support/<bundle identifier>/HaloData.noindex`, with separate bundle identifiers and a mode `0700` root. In those lanes, the store SHALL NOT resolve an app group container or require an app-group entitlement, and models SHALL remain in the existing model store. Distribution SHALL use the `release-pipeline` protected shipping storage and one-time relocation requirements.

#### Scenario: Debug and Release roots differ
- **WHEN** a Debug build and an ad hoc Release build each resolve the store root
- **THEN** the Debug path ends in `io.github.camkeith.halo.dev/HaloData.noindex` and the ad hoc Release path ends in `io.github.camkeith.halo/HaloData.noindex`

#### Scenario: Root is created privately
- **WHEN** a development lane creates the interim store root
- **THEN** the directory mode is `0700`, the name ends in `HaloData.noindex`, and `halo.db` and `recovery.bin` are mode `0600`

#### Scenario: App launched as a test host
- **WHEN** `make test` launches `Halo.app` as the host of its unit tests
- **THEN** the app does not create the store root, does not open a database, and does not write a keychain item

### Requirement: Login-keychain keys
Debug and credential-free ad hoc Release SHALL store the database key and audio key in separate per-bundle login-keychain namespaces. The items SHALL be non-synchronizable and SHALL NOT use the data protection keychain or `kSecAttrAccessible`; stored values SHALL remain sealed to the host UUID. Distribution SHALL use the app-only data protection keychain specified by `release-pipeline`; legacy access is limited to approved relocation, not normal operation.

#### Scenario: Key attributes
- **WHEN** a development lane builds a key item query
- **THEN** the query omits `kSecAttrAccessible` and `kSecUseDataProtectionKeychain`, and is not synchronizable

#### Scenario: Device binding
- **WHEN** a login-keychain value sealed for one device ID is opened with another device ID
- **THEN** the open fails and the envelope does not contain the raw key

### Requirement: Recovery secret without a screen
Debug and credential-free ad hoc Release SHALL continue to generate a 128-bit secret and wrap the database and audio keys in `recovery.bin` on first creation. Pending secret staging SHALL use the interim login keychain. Creating a development store alone SHALL NOT trigger a recovery screen; Notes write/import confirmation and validated restore, where integrated, SHALL use the single gate defined by `add-notes-vault` under its approved owner decisions. Distribution SHALL use the `release-pipeline` user-held recovery key and read-only validation requirements, not the interim login-keychain fallback.

#### Scenario: Unlock after the key items are removed
- **WHEN** the database and `recovery.bin` exist, the keychain key items are removed, and the correct recovery secret is supplied
- **THEN** the same verified database opens with its prior rows, not an empty replacement

#### Scenario: Wrong recovery secret
- **WHEN** a recovery secret other than the one that sealed `recovery.bin` is supplied
- **THEN** unlock fails without creating or replacing key items or changing the database

#### Scenario: No recovery screen on store creation alone
- **WHEN** a development build creates a store without attempting a gated Notes write or import
- **THEN** no window or sheet asks the user to save a recovery key
