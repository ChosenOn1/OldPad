import Foundation

// A disposable Launch Services destination for integration testing.
// Only records its own launch next to the test bundle in .build.
let log = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("probe-started")
try Data("launched\n".utf8).write(to: log, options: .atomic)
