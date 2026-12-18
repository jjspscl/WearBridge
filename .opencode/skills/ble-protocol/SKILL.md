---
name: BLE protocol
description: Use for WearBridge health packet, transport or acknowledgement changes.
---
Compare HealthTlv with the Swift decoder and ACK state against docs/health/health-ble-protocol.md. Watch writes B6 and subscribes to B5. Preserve link encryption and existing subscriptions. Verify that a failed record between two saved IDs stays retryable and workout completion counts chunks.

For tags 9 and 10, verify the 28-byte little-endian payload: u64 ID, u32 count, u64 start and end in Unix milliseconds. Test truncation, duplicate delivery and unit conversion on both sides. The original 8-bit capability bitmap cannot advertise these tags. Require negotiation before claiming mixed-version support.
