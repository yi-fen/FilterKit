# Application Inventory Lifecycle

```text
App launch
   └─ sharedStore warm task ──> ApplicationCache
                                  ├─ fresh snapshot: return immediately
                                  └─ stale/expired: one detached discovery task

LaunchServices ApplicationsChanged
   └─ 500ms debounce
       └─ markStale (advance generation, cancel old publication, retain last snapshot)
           └─ forced refresh ──> publish latest snapshot ──> reconcile icon cache

UIApplication didBecomeActive
   └─ normal refresh (honors TTL)
       ├─ fresh snapshot: no device-wide scan
       └─ stale/expired: single-flight discovery
```

## Consistency rules

- `ApplicationCache` is the only owner of the application inventory snapshot and scan task.
- `FilterKitStore` is the only shared UI-state owner.
- A stale event invalidates in-flight publication but does not erase the last-known-good snapshot.
- Generation checks prevent older scans from overwriting newer inventory.
- Icon cache reconciliation occurs only after a successful inventory publication.
- Foregrounding does not force a scan when the TTL is still valid.
- The process-wide observer is attached only to `FilterKitFactory.sharedStore`; isolated stores created with `makeStore()` have no global side effects.
