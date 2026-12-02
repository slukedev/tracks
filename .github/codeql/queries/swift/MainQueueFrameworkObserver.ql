/**
 * @name Main-queue observer for a notification a framework posts off the main thread
 * @description `NotificationCenter.addObserver(forName:object:queue:using:)` with the main
 *              queue makes the posting thread wait until the main thread has run the block.
 *              When a framework posts from its own queue while the main thread waits on that
 *              queue, both stop: the watchdog kills the app. Tracks lost CarPlay launches to
 *              exactly this.
 * @kind problem
 * @problem.severity warning
 * @security-severity 5.0
 * @precision high
 * @id swift/tracks/main-queue-framework-observer
 * @tags reliability
 *       concurrency
 *       external/cwe/cwe-833
 */

import swift
import codeql.swift.generated.ParentChild

/**
 * Types whose notifications the system posts from its own queues. Their notifications
 * reach a `queue: .main` observer while the posting thread waits.
 */
predicate postsOffMain(string typeName) {
  typeName =
    [
      "AVAudioSession", "AVPlayerItem", "AVPlayer", "AVQueuePlayer", "AVAudioEngine",
      "AVCaptureSession", "AVRouteDetector", "AVSampleBufferAudioRenderer",
      "AVSampleBufferDisplayLayer", "MPMusicPlayerController", "MPMediaLibrary", "UserDefaults",
      "NSUbiquitousKeyValueStore", "ProcessInfo", "NSPersistentCloudKitContainer",
      "NSPersistentStoreCoordinator", "NSManagedObjectContext", "ModelContext", "NSMetadataQuery"
    ]
}

/** Notifications declared on `Notification.Name` itself that the system posts off main. */
predicate isOffMainGlobalName(string memberName) {
  memberName =
    [
      "CKAccountChanged", "NSPersistentStoreRemoteChange", "NSUbiquityIdentityDidChange",
      "NSSystemClockDidChange", "NSSystemTimeZoneDidChange", "NSCalendarDayChanged",
      "NSProcessInfoPowerStateDidChange", "NSPersistentStoreCoordinatorStoresDidChange"
    ]
}

/** The type a static member such as `AVPlayerItem.didPlayToEndTimeNotification` belongs to. */
string owningTypeName(VarDecl v) {
  result = v.getDeclaringDecl().(NominalTypeDecl).getName()
  or
  result = v.getDeclaringDecl().(ExtensionDecl).getExtendedTypeDecl().getName()
}

/** A reference to a notification name posted off the main thread. */
predicate isOffMainName(Expr e) {
  exists(VarDecl v |
    v = e.getUnconverted().(MemberRefExpr).getMember() and
    (
      postsOffMain(owningTypeName(v))
      or
      owningTypeName(v) = ["Name", "NSNotification.Name"] and isOffMainGlobalName(v.getName())
    )
  )
}

/** `name` names a notification posted off main, directly or as a loop over an array of them. */
predicate namesOffMainNotification(Expr name, Expr culprit) {
  isOffMainName(name) and culprit = name
  or
  exists(ForEachStmt loop, VarDecl v, ArrayExpr names |
    v = name.getUnconverted().(DeclRefExpr).getDecl() and
    v = loop.getAVariable() and
    loop.getIteratorVar().getAnInit() = getImmediateParent*(names) and
    culprit = names.getElement(min(int i | isOffMainName(names.getElement(i))))
  )
}

/** `OperationQueue.main`, written in full or as `.main`. */
predicate isMainQueue(Expr e) {
  exists(VarDecl v |
    v = e.getUnconverted().(MemberRefExpr).getMember() and
    v.getName() = "main" and
    owningTypeName(v) = "OperationQueue"
  )
}

from CallExpr call, Expr name, Expr culprit
where
  call.getStaticTarget()
      .(Method)
      .hasQualifiedName("NotificationCenter", "addObserver(forName:object:queue:using:)") and
  isMainQueue(call.getArgumentWithLabel("queue").getExpr()) and
  name = call.getArgumentWithLabel("forName").getExpr() and
  namesOffMainNotification(name, culprit)
select call,
  "This observer runs on the main queue, so whoever posts $@ waits for the main thread. That framework can post it off the main thread; observe with queue: nil and hop to the main actor.",
  culprit, culprit.toString()
