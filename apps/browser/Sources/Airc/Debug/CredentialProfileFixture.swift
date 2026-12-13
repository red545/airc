// Copyright 2026 The Airc Authors; SPDX-License-Identifier: Apache-2.0
#if AIRC_TESTING
import AppKit
import AircKit
import CryptoKit
#if canImport(AircCore)
import AircCore
#endif

extension SnapshotRunner {
    /// Repeat credential gates in two independent engine profiles. No effect on
    /// ordinary smoke runs; each arm uses a fresh runner data directory.
    func credentialProfileFixture(_ selected: @escaping (String) -> Void = { _ in }) {
        guard let arm = ProcessInfo.processInfo.environment["AIRC_CREDENTIAL_PROFILE"] else { return }
        step { [self] done in
            guard arm == "1" || arm == "2" else {
                check(false, "credential profile: expected arm 1 or 2"); return done()
            }
            do {
                let profileID: String
                if arm == "1" { profileID = c.store.defaultProfile.id }
                else { profileID = try c.profiles.createProfile(name: "Credential Two", emoji: "🔑", color: nil).id }
                let space = try c.store.createSpace(name: "Credential \(arm)", profileID: profileID)
                c.profiles.loadAll {
                    self.c.reloadAll(animated: false)
                    self.c.switchToSpace(space.id, animated: false)
                    self.check(self.c.store.profile(ofSpace: self.c.currentSpaceID).id == profileID &&
                               (arm == "1" || profileID != self.c.store.defaultProfile.id),
                               "credential profile \(arm): selected the requested independent profile")
                    selected(space.id)
                    done()
                }
            } catch {
                check(false, "credential profile \(arm): fixture creation failed: \(error)")
                done()
            }
        }
    }

    /// Rebase smokes must not discover credentials in the real Keychain. Keep
    /// Chromium's ordinary UI, but supply only virtual hardware. The fixture
    /// page must not start a request until this callback succeeds.
    func credentialVirtualHardware(in page: EngineTab?, credentialID: Data? = nil, completion: @escaping (Bool) -> Void) {
        guard ProcessInfo.processInfo.environment["AIRC_CREDENTIAL_PROFILE"] != nil else {
            return completion(true)
        }
        if app?.engine is WebKitEngine {
            let safe = !WebKitPasskeyNotice.entitled
            check(safe, "credential fixture: WebKit rejects before native storage without its browser passkey entitlement")
            return completion(safe)
        }
        #if canImport(AircCore)
        guard let tab = page as? ChromiumTab else {
            check(false, "credential fixture: Chromium tab missing"); return completion(false)
        }
        // The helper detaches when idle, which would remove virtual hardware.
        // Hold the session until the fixture aborts, navigates, closes or quits.
        tab.core.devToolsCall("Runtime.evaluate", params: [
            "expression": "new Promise(r => { window.__aircCredentialHold = r; })", "awaitPromise": true],
            timeout: 180) { _, _ in }
        tab.core.devToolsCall("WebAuthn.enable", params: ["enableUI": true], timeout: 10) { _, error in
            guard error == nil else {
                self.check(false, "credential fixture: virtual environment failed (\(error ?? "unknown"))")
                return completion(false)
            }
            let options: [String: Any] = ["protocol": "ctap2", "transport": "internal", "hasResidentKey": true,
                "hasUserVerification": true, "isUserVerified": true, "automaticPresenceSimulation": false]
            tab.core.devToolsCall("WebAuthn.addVirtualAuthenticator", params: ["options": options], timeout: 10) { result, error in
                let id = result?["authenticatorId"] as? String ?? ""
                let ready = error == nil && !id.isEmpty
                self.check(ready, "credential fixture: only virtual hardware, ordinary browser UI enabled (\(error ?? "ok"))")
                guard ready else { return completion(false) }
                // Software key held only by this virtual device. A resident
                // credential exercises the ordinary account chooser; disabled
                // presence keeps the request open for close/quit assertions.
                let credential: [String: Any] = [
                    "credentialId": (credentialID ?? Data("credential-ui-passkey".utf8)).base64EncodedString(),
                    "isResidentCredential": true, "rpId": "localhost", "signCount": 0,
                    "privateKey": P256.Signing.PrivateKey().derRepresentation.base64EncodedString(),
                    "userHandle": Data("credential-ui-user".utf8).base64EncodedString(),
                    "userName": "fixture@example.com", "userDisplayName": "Credential Fixture"]
                tab.core.devToolsCall("WebAuthn.addCredential", params: ["authenticatorId": id, "credential": credential], timeout: 10) { _, error in
                    self.check(error == nil, "credential fixture: resident software credential installed")
                    completion(error == nil)
                }
            }
        }
        #else
        check(false, "credential fixture: Chromium unavailable"); completion(false)
        #endif
    }
}
#endif
