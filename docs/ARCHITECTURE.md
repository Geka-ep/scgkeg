# SCGKEG Architecture

**Project:** SCGKEG — Smart Hotspot Speed Controller  
**Author:** GEKA (`@GEKA_EP`)  
**Channel:** [https://t.me/SCGKEG](https://t.me/SCGKEG)

## Architectural goals

SCGKEG is structured as a privileged Android networking utility rather than a single interactive shell script. The architecture separates lifecycle, discovery, policy, persistence, analytics, and presentation so that a failure in one layer can be reported without producing a false success state in another layer.

The primary design priorities are **safe ownership**, **explicit capability detection**, **idempotent reconciliation**, **observable failures**, **atomic persistence**, and **no assumptions about hotspot interface names**. KernelSU and KernelSU-Next are the primary runtime targets, but the scripts use portable Android shell constructs where possible.

## Component map

```text
                         KernelSU / KernelSU-Next
                                  |
              +-------------------+-------------------+
              |                                       |
       post-fs-data.sh                          service.sh
       early state setup                    late-start supervisor
              |                                       |
              +-------------------+-------------------+
                                  |
                         scripts/common.sh
                                  |
       +------------------+------+------+------------------+
       |                  |             |                  |
  hotspot.sh       qos_engine.sh  device_manager.sh  analytics.sh
 discovery only    tc ownership    records/policies    counters/history
       |                  |             |                  |
       +------------------+-------------+------------------+
                                  |
                         scripts/database.sh
                         versioned persistence
                                  |
                         /data/adb/ksu/scgkeg

  KernelSU Manager WebView
             |
      webroot/index.html
             |
     js/api.js + ui.js + charts.js
             |
       api.cgi or direct exec bridge
             |
       controlled backend scripts
```

The WebUI is a presentation and control layer. It does not directly implement privileged networking logic. Actions are validated in the frontend for user experience and validated again in the backend before they can affect device state.

## KernelSU lifecycle

KernelSU module hooks have distinct responsibilities. The early-boot hook creates state directories and placeholders but does not probe hotspot networking. The late-start service waits for Android boot completion and supervises workers after the network stack has had an opportunity to initialize. Uninstallation first asks the supervisor to stop, delegates ownership-aware QoS cleanup, and then removes module-owned persistent state.

| Hook | Responsibility | Prohibited behavior |
|---|---|---|
| `post-fs-data.sh` | Create protected state directories and version markers | Do not modify qdiscs or assume hotspot availability |
| `service.sh` | Run the reconciliation loop and contain worker failures | Do not duplicate supervisors or spin at high CPU usage |
| `uninstall.sh` | Stop service and remove recorded SCGKEG-owned state | Do not issue a broad `tc` flush |

The scripts resolve their module root using `MODDIR`. The installed module ID is currently intended to be `scgkeg`; WebUI backend paths must remain synchronized with the final `module.prop`.

## Runtime data flow

At service start, `hotspot.sh reconcile` discovers a candidate interface using layered evidence. Private IPv4 addresses are preferred, common OEM interface names are considered next, and a validated wlan/AP-like fallback is used last. Neighbor data is collected from `ip neigh`, with `/proc/net/arp` as an IPv4 fallback. The resulting interface and client snapshots are written atomically.

`device_manager.sh` consumes the client snapshot and maintains stable records. A MAC address is the preferred identity key, with the IP address used when no MAC is available. A missing device is retained as an explicitly offline record so that historical policy metadata is not silently lost.

`qos_engine.sh` consumes saved policy state and performs the only `tc` operations in the project. It verifies the interface, validates the rate, checks root privileges and binary availability, rejects foreign root qdiscs, applies a supported qdisc, records ownership, and verifies the resulting qdisc before declaring success.

`analytics.sh` records kernel interface counters and calculates deltas between valid samples. It intentionally reports aggregate interface data and does not claim that aggregate bytes belong to individual clients. Raw samples and daily aggregates are pruned incrementally according to bounded retention periods.

## Traffic-control ownership model

Traffic control is treated as a shared kernel resource. SCGKEG must never assume that every qdisc on a hotspot interface belongs to it. Before replacing a root qdisc, the engine checks a protected ownership record containing the interface and the SCGKEG root handle. If an existing root qdisc is not recorded as SCGKEG-owned, the operation fails with a diagnostic instead of deleting or replacing the foreign configuration.

The current global implementation uses a TBF root qdisc. Per-device shaping requires a deliberate HTB hierarchy because a TBF root cannot host the required device classes. Consequently, the current engine refuses per-device application when the active root is not HTB. This is an intentional safety boundary, not a hidden fallback.

| Operation | Required verification |
|---|---|
| Global apply | Validated interface, root privilege, `tc`, qdisc result, ownership record |
| Global clear | Matching SCGKEG ownership record and exact interface |
| Device apply | Valid IPv4, owned HTB hierarchy, class/filter result, device record |
| Device remove | Recorded device class and interface only |
| Uninstall cleanup | Recorded SCGKEG-owned rules only |

## Persistence model

SCGKEG stores runtime state under `/data/adb/ksu/scgkeg`, separate from installed module code. This prevents scripts from depending on a hard-coded source path and allows state to survive module updates when appropriate.

| Path | Content |
|---|---|
| `config/` | Schema marker and user settings |
| `data/global.conf` | Global policy state |
| `data/devices.conf` | Stable device records |
| `data/qos.devices` | Device QoS ownership records |
| `data/qos.owner` | Global qdisc ownership record |
| `data/clients.snapshot` | Latest discovery output |
| `data/analytics.samples` | Bounded raw interface samples |
| `data/analytics.daily` | Bounded daily aggregates |
| `backup/` | Timestamped state backups |
| `run/` | Locks, active interface, and transient markers |
| `log/` | Service, boot, and diagnostic logs |

The persistence layer validates file and key names, uses atomic temporary-file replacement, restricts supported state files, and never evaluates stored values as shell code. Schema migration and repair are explicit operations so corruption is visible and recoverable rather than silently normalized.

## WebUI contract

The WebUI has two compatible backend paths. The modular JavaScript client can execute fixed backend scripts through the KernelSU WebUI execution bridge. The optional `api.cgi` exposes an allowlisted JSON-oriented interface for environments that provide a CGI runner. Neither path accepts arbitrary shell commands from the browser.

| Frontend module | Responsibility |
|---|---|
| `api.js` | KernelSU execution bridge, argument validation, backend calls |
| `ui.js` | Tabs, forms, tables, notices, and state refresh |
| `charts.js` | Dependency-free canvas rendering of aggregate history |
| `index.html` | Built-in WebUI entry point and standalone fallback markup |
| `api.cgi` | Validated optional JSON bridge |

A future integration pass should load the standalone CSS and JavaScript modules from `index.html` rather than retaining duplicate inline handlers. It must ensure that only one event-handler path is active and that every mutation triggers a backend-state refresh.

## Failure handling

Failures are first-class outcomes. Missing binaries, unavailable interfaces, non-root execution, netlink errors, unsupported qdiscs, permission failures, malformed records, and foreign qdisc ownership must result in diagnostics and a non-zero operation result where appropriate. The WebUI must display the failure and must not leave a permanent optimistic state.

The supervisor isolates worker failures by running each worker as a separate process. A failed optional worker is logged while the service continues to supervise other components. This containment does not turn a failed policy application into success; the QoS engine remains authoritative for rule status.

## Security boundaries

All state-changing paths require root validation. Shell arguments are quoted at the WebUI boundary, and backend actions are selected from fixed allowlists. Configuration values are read by key rather than through `eval`. State and logs receive restrictive permissions where the Android filesystem permits them.

The project does not expose a network listener as part of the built-in WebUI design. KernelSU Manager supplies the privileged execution bridge. If a future external HTTP API is added, it must introduce authentication, origin restrictions, request-size limits, replay protection, and an explicit threat model before it is enabled.

## Extension points

The architecture leaves room for a native netlink backend, more complete HTB policy construction, IPv6-aware device classification, local OUI databases, DHCP metadata, quota enforcement, priority classification, and SQLite-backed historical aggregation. Each extension should preserve the existing ownership and verification boundaries.

The next major implementation decision is the HTB hierarchy for simultaneous global and per-device shaping. It must define class IDs, filters, qdisc replacement rules, rollback behavior, and reboot recovery before device-specific bandwidth control is presented as fully supported.

## References

[1]: https://kernelsu.org/guide/module.html "KernelSU Module Guide"
[2]: https://kernelsu.org/guide/module-webui.html "KernelSU Module WebUI Guide"
[3]: https://kernelsu.org/guide/module-config.html "KernelSU Module Configuration Guide"
