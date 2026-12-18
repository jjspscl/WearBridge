---
name: HealthKit
description: Use for health record mapping, HealthKit saves, permissions or deduplication.
---
Trace synthetic records from decoder through HealthKitWriter to ACK handling. Check that 12345 cm becomes 123.45 m and flights remain whole. Verify repeated batches avoid duplicates and denied metrics cannot block allowed metrics. Check attribution before mapping distance to walking/running. Exclude resting calories from active energy.

Separate evidence for transport, decoding, mocked persistence and confirmed HealthKit saves. Record only synthetic results.
