# SCGKEG

**SCGKEG** is an advanced Android hotspot traffic-control system for rooted devices. It is designed for KernelSU and KernelSU-Next environments and provides an observable, ownership-aware foundation for hotspot interface discovery, traffic shaping, connected-device management, analytics, persistence, and KernelSU built-in WebUI integration.

**Author:** GEKA (`@GEKA_EP`)  
**Telegram channel:** [https://t.me/SCGKEG](https://t.me/SCGKEG)  
**Project purpose:** granular hotspot bandwidth control without silently claiming success when the kernel rejected a rule.

> SCGKEG is a privileged networking utility. Incorrect traffic-control rules can affect hotspot connectivity. Test on a recoverable device, keep a root shell available, and verify the actual qdisc state after every policy change.

## Project status

The repository is being built incrementally. The current files establish the KernelSU lifecycle, shared runtime helpers, hotspot discovery, ownership-aware QoS operations, device records, analytics, persistence, WebUI entry point, WebUI API client, UI controller, chart renderer, and initial tests. The final flashable package still requires module metadata and a complete integration pass before release.

| Area | Current implementation |
|---|---|
| KernelSU lifecycle | `module/post-fs-data.sh`, `module/service.sh`, `module/uninstall.sh` |
| Interface and client discovery | `scripts/hotspot.sh` |
| Traffic control | `scripts/qos_engine.sh` |
| Device records | `scripts/device_manager.sh` |
| Interface analytics | `scripts/analytics.sh` |
| Persistent state | `scripts/database.sh` |
| Built-in WebUI | `webroot/index.html`, `webroot/api.cgi` |
| Frontend modules | `webroot/js/api.js`, `webroot/js/ui.js`, `webroot/js/charts.js` |
| Tests | `tests/test_interface_detection.sh`, `tests/test_database.sh`, `tests/test_qos.sh` |

## Architecture

SCGKEG separates lifecycle management, discovery, policy application, persistence, analytics, and presentation. The late-start service supervises idempotent workers rather than embedding all behavior in one monolithic shell script. The QoS engine is the only component that owns `tc` operations, while the WebUI calls controlled backend interfaces.

```text
KernelSU / KernelSU-Next
        |
        +-- post-fs-data.sh  -> initialize protected state
        +-- service.sh       -> supervise late-start workers
        +-- uninstall.sh     -> stop service and remove owned state
        |
        +-- scripts/common.sh
        |       |
        |       +-- hotspot.sh       -> interface and neighbor discovery
        |       +-- qos_engine.sh    -> verified tc policies
        |       +-- device_manager.sh -> stable device records
        |       +-- analytics.sh     -> bounded counter history
        |       +-- database.sh      -> versioned persistence helpers
        |
        +-- webroot/index.html       -> KernelSU Manager WebUI
        +-- webroot/api.cgi         -> allowlisted CGI bridge
        +-- webroot/js/*.js          -> API, UI, and charts
```

KernelSU modules use a module directory under `/data/adb/modules/<module-id>`. Module scripts should resolve their own root through `MODDIR`, and the built-in WebUI entry point is `webroot/index.html`.[1] KernelSU also provides a BusyBox binary at `/data/adb/ksu/bin/busybox`, which the lifecycle scripts use when available for predictable shell behavior.[1]

## Installation

A release archive must contain the module files at the archive root, not inside an additional enclosing directory. The module metadata file is required before KernelSU can recognize the package; it is planned as a subsequent repository file.

When the completed archive is available, install it through the KernelSU Manager module installer and reboot if the release notes require it. After boot, open the SCGKEG WebUI from the module entry in KernelSU Manager. The WebUI is intended to run through KernelSU's execution bridge rather than a network-exposed HTTP service.

Do not manually copy the project into `/data/adb/ksu` and assume it is installed. The source tree and the installed module directory have different purposes, and the final packaging step must preserve the module root, script permissions, WebUI files, and metadata.

## WebUI

The built-in WebUI provides dashboard, devices, analytics, and administration views. Global policy changes are sent to the QoS backend, which verifies the actual `tc` state before reporting success. Device and analytics views similarly read backend state rather than maintaining permanent optimistic browser state.

The current frontend uses module ID `scgkeg` and therefore requires the final `module.prop` to use exactly the same ID. If the module ID changes, update `webroot/js/api.js` and all generated backend paths together.

## Command-line interfaces

The backend scripts are designed to be callable from a privileged root shell or by the KernelSU service. The principal commands are listed below.

| Script | Examples | Purpose |
|---|---|---|
| `hotspot.sh` | `detect`, `list`, `reconcile`, `status` | Discover hotspot interface and neighbors |
| `qos_engine.sh` | `status`, `apply-global 512`, `clear-global`, `cleanup` | Apply and verify owned traffic-control state |
| `device_manager.sh` | `refresh`, `list`, `apply IP RATE`, `remove IP`, `clear` | Manage stable device records and policies |
| `analytics.sh` | `sample`, `status`, `history daily`, `prune` | Collect bounded interface analytics |
| `database.sh` | `init`, `get`, `set`, `backup`, `repair`, `migrate` | Maintain protected versioned state |

Rates use the project convention that plain numbers and `K/k` values represent kilobits per second, while `M/m` values use the documented 1024 multiplier. For example, `512` means 512 kps and `1M` means 1024 kps.

## State and logs

Runtime state is stored under `/data/adb/ksu/scgkeg`. The state directory is separate from the module code so that service restarts and module replacement do not require hard-coded source paths. Configuration, device records, analytics samples, backups, runtime markers, and logs are protected with restrictive permissions where Android permits them.

The service log is located at `/data/adb/ksu/scgkeg/log/service.log`. QoS diagnostics and ownership metadata are stored under `/data/adb/ksu/scgkeg/data/`. The persistence layer performs atomic replacements and avoids evaluating stored values as shell code.

## Safety model

SCGKEG does not blindly delete a root qdisc when applying a new policy. The QoS engine records the interface and ownership handle for rules it creates. If a foreign root qdisc already exists, the engine refuses to replace it and records an actionable diagnostic.

Uninstallation delegates traffic-control removal to the QoS engine and does not issue a broad interface flush. If the engine is unavailable, the uninstall hook leaves traffic-control state untouched rather than guessing which rules belong to SCGKEG.

The system distinguishes discovery failure from an empty client list. It does not rely on the obsolete `arp` command, does not treat a stale neighbor entry as proof of an active client, and does not display interface-level analytics as per-device usage.

## Testing

The test scripts use isolated temporary state and mocked commands where needed. They are intended to run on an Android or KernelSU environment because the project uses `/system/bin/sh` and Android filesystem paths.

| Test | Coverage |
|---|---|
| `test_interface_detection.sh` | Private-address preference, known-interface fallback, and name validation |
| `test_database.sh` | Initialization, safe values, replacement, deletion, backup, and repair |
| `test_qos.sh` | Mocked policy application, ownership recording, replacement, foreign-qdisc protection, and rate validation |

At minimum, syntax-check every shell script with `sh -n` before packaging. On a test device, also exercise missing binaries, absent hotspot interfaces, foreign qdiscs, service restart, reboot recovery, timer expiry, stale neighbors, permission failures, and module removal.

## Known limitations before release

The current QoS implementation intentionally refuses per-device HTB shaping while a TBF root is active. This is safer than silently installing an ineffective device rule, but the policy engine still needs a deliberate HTB hierarchy design before full per-device shaping can be advertised as release-ready.

The current analytics layer records interface counters and does not infer per-device byte usage. A future device-accounting implementation must use an explicit packet-accounting design and must not relabel aggregate interface values as individual client usage.

The current `index.html` includes inline styling for standalone operation, while `webroot/css/style.css` is also provided as the reusable stylesheet. A frontend integration pass should switch the page to the external stylesheet and import the modular `api.js`, `ui.js`, and `charts.js` files without leaving duplicate event handlers.

## License

See [`LICENSE`](LICENSE). Use SCGKEG at your own risk and retain a recovery path for the device. Critical issues and follow-up reports should include the device model, Android version, KernelSU or KernelSU-Next version, kernel details, relevant log excerpts, and the exact command or WebUI action that failed.

## References

[1]: https://kernelsu.org/guide/module.html "KernelSU Module Guide"
[2]: https://kernelsu.org/guide/module-webui.html "KernelSU Module WebUI Guide"
[3]: https://kernelsu.org/guide/module-config.html "KernelSU Module Configuration Guide"
