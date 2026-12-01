// Test runner: calls the Swift Testing entry point that `swift test` uses with full Xcode.
// Run with `swift run SessionNotchTests` (or ./test.sh). Exit code 0 means all tests passed.
import Testing

await Testing.__swiftPMEntryPoint() as Never
