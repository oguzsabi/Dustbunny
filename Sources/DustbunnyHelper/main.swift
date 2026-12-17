import Foundation
import os
import DustbunnyHelperKit

// Dustbunny's root helper (phase 35). launchd starts it when the app connects, as `Contents/Helpers/Dustbunny` in
// the app, approved once by an administrator in Login Items. Everything it decides is in DustbunnyHelperKit; this
// file only checks where and how it runs, then listens.

let log = Logger(subsystem: HelperNames.label, category: "requests")

func stop(_ why: String) -> Never {
    log.error("not serving: \(why, privacy: .public)")
    exit(1)
}

guard geteuid() == 0 else { stop("not running as root") }

// Who may talk to it: Dustbunny, signed with a Developer ID by the same team as this helper. Built from its own
// signature, so no team ID is written in the code. Unsigned, ad-hoc or development builds serve nobody.
guard let team = OwnSignature.teamID(),
      let clientRequirement = SigningRequirement.client(teamID: team),
      let ownRequirement = SigningRequirement.helper(teamID: team),
      OwnSignature.satisfies(ownRequirement) else { stop("not signed with a Developer ID") }

guard let executable = HelperLocation.ownExecutable(),
      let ownApp = HelperLocation.ownApp(executable: executable) else { stop("not inside Dustbunny.app") }

// An older helper after a newer one ran keeps listening, so the app hears why instead of finding no helper.
let refusal: HelperRefusal? = VersionRatchet.number(VersionRatchet.currentVersion)
    .map { VersionRatchet.standard.admit(version: $0) } ?? .versionFileUnsafe
if let refusal { log.error("refusing every request: \(String(describing: refusal), privacy: .public)") }

let setup = HelperSetup.standard(ownApp: ownApp, refusal: refusal) { request, uid, result in
    log.info("\(request, privacy: .public) from uid \(uid, privacy: .public): \(String(describing: result), privacy: .public)")
}
let activity = HelperActivity(grace: 10) {
    log.info("idle, quitting")
    exit(0)
}
let delegate = HelperListenerDelegate(setup: setup, activity: activity)
let listener = NSXPCListener(machServiceName: HelperNames.label)
listener.setConnectionCodeSigningRequirement(clientRequirement)
listener.delegate = delegate
listener.resume()
log.info("serving version \(VersionRatchet.currentVersion, privacy: .public)")
// Nobody may connect at all (a request that failed the signature check): quit after the grace time all the same.
activity.opened()
activity.closed()
dispatchMain()
