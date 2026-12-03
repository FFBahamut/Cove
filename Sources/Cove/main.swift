import CoveKit

#if canImport(CoveModMonitor)
    import CoveModMonitor
#endif
#if canImport(CoveModShelf)
    import CoveModShelf
#endif
#if canImport(CoveModAlerts)
    import CoveModAlerts
#endif
#if canImport(CoveModTimer)
    import CoveModTimer
#endif
#if canImport(CoveModCalendar)
    import CoveModCalendar
#endif

// Top-level code runs on the main thread; make the main-actor isolation
// explicit so this compiles identically under every Swift 6 toolchain.
MainActor.assumeIsolated {
    // Mods are picked when building (`./build_app.sh --with shelf,timer`);
    // Package.swift links only those, so the others aren't importable here.
    var mods: [any CoveMod] = []
    #if canImport(CoveModMonitor)
        mods.append(MonitorMod())
    #endif
    #if canImport(CoveModShelf)
        mods.append(ShelfMod())
    #endif
    #if canImport(CoveModAlerts)
        mods.append(AlertsMod())
    #endif
    #if canImport(CoveModTimer)
        mods.append(TimerMod())
    #endif
    #if canImport(CoveModCalendar)
        mods.append(CalendarMod())
    #endif
    CoveLauncher.run(mods: mods)
}
