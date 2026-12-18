# iOS

- Keep HealthKit conversion and acknowledgement handling consistent with `AncsBridge/Health`.
- Check write permissions per metric. Persist exact IDs by install nonce before sending ACKs. Keep workout and route sync identifiers stable across retries.
- Check target membership for new Swift files in the checked-in Xcode project and `project.yml`. Keep tests in `AncsBridgeTests`.
- Use the unsigned iOS 26+ simulator workflow. Keep signing and provisioning local.
