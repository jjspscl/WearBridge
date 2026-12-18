# Wear OS

- Prefer interval steps. Use daily steps only when interval steps are unsupported. Daily counters establish a baseline after restart or midnight; avoid replay on stale or decreasing values.
- Preserve Room buffering, retry semantics and capability checks. Keep JVM fixtures in `app/src/test`.
- Gate bond lookup and service startup on required permissions, including after an app update. Keep health grants optional. Preserve queued rows through explicit Room migrations.
- Native builds require JDK 17 and Android SDK platform 36.
