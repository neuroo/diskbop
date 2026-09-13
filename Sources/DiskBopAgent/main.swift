//
//  main.swift
//  DiskBopAgent
//
//  The headless half of DiskBop: it keeps watched disks' indexes current while
//  the app is closed, so opening the window is a read of something somebody
//  else kept fresh.
//
//  Three lines of work, the way `Sources/DiskBop` is three lines over
//  `DiskBopApp.main()`. The loop itself is `DiskBopAgentCore`, where a test
//  can drive it — this file exists only to decide that "nothing left to do"
//  means this process ends, which is the one thing a test must not do.
//

import Dispatch
import DiskBopAgentCore

guard let agent = Agent.standard() else { exit(EXIT_SUCCESS) }
agent.onFinished = { exit(EXIT_SUCCESS) }

Task {
    // launchd brings the agent back when the app changes what it watches, so
    // an agent with no work stops rather than sitting in memory waiting for a
    // disk that may never arrive.
    guard await agent.start() == .running else { exit(EXIT_SUCCESS) }
}

// Entirely event-driven: FSEvents for the disks and for the app's own folder,
// and no timer anywhere. `dispatchMain()` serves the main queue, which is
// where both of those and every main-actor hop arrive.
dispatchMain()
