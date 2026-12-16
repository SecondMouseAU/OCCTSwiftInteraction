---
type: reference
title: Test baseline
resource: https://github.com/SecondMouseAU/OCCTSwiftInteraction/blob/main/okf/references/test-baseline.md
tags: [tests, baseline]
description: The expected passing test and suite counts for `swift test`, per target. Update it in the PR that changes the count.
timestamp: 2026-12-16
---

# Test baseline

Run `OCCT_SERIAL=1 swift test --parallel --num-workers 1`. All tests pass; the counts to expect:

| Target | Tests | Suites |
|---|---|---|
| OCCTSwiftToolsTests | 75 | 12 |
| OCCTSwiftCADKitTests | 272 | 27 |
| OCCTSwiftAISTests | 226 | 22 |
| **Total** | **573** | **61** |

The counts include one AIS test that runs on macOS 27 and later and is skipped before it, because
constructed mouse events drive no SwiftUI gesture there.

A count that differs from this is either a test added or lost without this page being updated, or a
suite that failed to run. Treat the second as the default suspicion.
