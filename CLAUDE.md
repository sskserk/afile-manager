# CLAUDE.md

## Rules

- **Improvements must not cost RAM or CPU.** In the best case, a change leaves the app's memory footprint and CPU
  use where they were. In practice:
  - No new always-on work: no polling timers, idle loops or background tasks that run while nothing happens. Use
    events, notifications or one-shot timers that end.
  - New caches have a limit in bytes or count and are emptied on memory pressure (see `MemoryRelief`, spec 045).
  - Release what a hidden or closed view no longer shows.
  - Work runs only for what is on screen or asked for; large folders stay as fast as before.
  - If a change does add memory or CPU, the spec says how much and why, and the user agrees to it first.
  - Check footprint changes with the launch tests (`FM_MEMORY_TESTS=1 swift test --filter MemoryLaunchTests`).
