# PinLink 2.0 progress extension — two releases

> **Template status** — This file preserves the original planning checklist. See [PROGRESS.md](PROGRESS.md) for the current implementation, release evidence and outstanding tests.

Merge this template into existing PROGRESS.md without replacing historical implementation/test evidence. This is a new upgrade checklist; no task below is pre-marked complete. Prior baseline evidence remains in PROGRESS.md.

Read PINLINK_V2.md for master contract and Phase 1. Read PINLINK_V2_PHASE2.md for Phase 2 only after explicit user approval. Phase 1 has no network implementation. Stop after Phase 1; user separately authorizes Phase 2.

## Current checkpoint
- Active phase: Phase 1 (unless user explicitly authorizes Phase 2)
- Baseline commit / branch: TBD
- Phase 1 release commit/tag: TBD
- Phase 1 automated gate: pending
- Phase 1 physical acceptance: pending (track separately)
- Phase 2 authorization: not given in this template; record actual user instruction when received
- Phase 2 automated gate / physical acceptance: pending
- Next action: source audit and baseline tests

## Phase 1 — offline, modules, time and BLE
- [ ] P1.0 Audit current repo, AGENTS/PROGRESS reconciliation, baseline builds/tests, budgets, migration plan.
- [ ] P1.1 Driver registry/capabilities, stable IDs, resource allocator, transactional configuration.
- [ ] Raw digital/analog/PWM/button/LED/buzzer/MOSFET drivers; relay with active-low and max-on.
- [ ] HC-SR04, PIR, servo, DHT11/DHT22, DS18B20, BH1750, BME280 and analog light/soil drivers; safe wiring and fault handling.
- [ ] P1.2 Relative timers, auto-off, maximum-on, interval and sequences, cancel/generation/ownership.
- [ ] Calendar one-shot/daily/weekly/window, timezone, no catch-up or duplicates, pause/resume.
- [ ] Module-property rules, typed comparisons/variables, bounded actions and loop prevention, history and dry-run.
- [ ] P1.3 TimeManager monotonic/wall separation, authenticated automatic BLE sync, internal holdover/drift/validity, cold restart and stale clock.
- [ ] Optional DS3231 / compatible DS1307 driver and app settings, no RTC requirement; future SNTP interface only.
- [ ] P1.4 Flutter dynamic module/pin editors, dashboard real readings/history, controls, timers, visual rules and schedules, Date & Time.
- [ ] BLE reset from connected owner app preserving configuration, physical recovery, separate local forget/factory reset, existing background reconnect.
- [ ] Atomic config schema/migration, revision/epoch/hash, capabilities and shared C/Dart protocol fixtures; preserve old data.
- [ ] P1.5 Firmware target build/host tests, Flutter format/analyze/test/integration, Android build, CI and regression.
- [ ] Measured flash/static RAM; runtime heap/stack where board available, budget headroom and known limitations.
- [ ] Docs, wiring, clock semantics, threat model, migration/recovery, build/install/flash instructions and artifacts.
- [ ] Phase 1 implementation and available automated acceptance gate passed; record release checkpoint and stop.
- [ ] Physical Phase 1 acceptance: relay/LED, ultrasonic, PIR, servo, temp/humidity/analog/I2C, timers without phone/network, BLE sync/holdover, cold boot paused then resumed, pairing reset; RTC-specific tests only if available. Keep individual evidence/pending list.

## Phase 2 — Wi-Fi and Telegram (requires explicit user authorization)
- [ ] User approved Phase 2; verified Phase 1 checkpoint and pending physical limitations.
- [ ] P2.0 Phase 1 regression and measured Wi-Fi/TLS/BLE resource plan.
- [ ] P2.1 BLE Wi-Fi STA provisioning/recovery/secret storage, network status, SNTP source/validity, BLE/RTC fallback.
- [ ] Optional-at-runtime authenticated HTTPS LAN app/browser access with documented trust setup/budget tradeoffs; no WAN listener exposure or external gateway.
- [ ] P2.2 Real ESP-IDF Telegram Bot API long polling, verified TLS, bounded queues/parser, offset/backoff/cancel/reconnect.
- [ ] Dedicated bot token provisioning/test/rotate/revoke, local-confirmed numeric private chat/user enrollment.
- [ ] Fresh session callbacks, backlog discard, replay/dedupe, stale-menu denial and safe output ACK; no offline command replay.
- [ ] P2.3 Per-pin and module independent read/write settings, property/action limits, deny default, composite/indirect authorization, firmware enforcement, revocation.
- [ ] P2.4 Dynamic Telegram menus, real sensor data, timed relay/servo/PWM controls, status/history/read-only rule visibility; Telegram app/Web.
- [ ] P2.5 Configurable notifications: event selection, per-module/pin/rule recipient/template/threshold/cooldown/quiet hours/summary, allowed data only, test send, queue/backoff.
- [ ] P2.6 Flutter Network, Date & Time SNTP, Telegram setup, permissions matrix, notifications editor, open bot/status and reset integration.
- [ ] P2.7 Fake Telegram API, security/permission/indirect/replay tests, SNTP/TLS/reconnect/notification tests and Phase 1 regression; builds, CI, real memory profile where possible.
- [ ] Docs: BotFather setup/chat enrollment, permission matrix examples, alerts, Telegram Web, third-party trust/token recovery, safe networking, measured limits.
- [ ] Phase 2 implementation and available automated acceptance gate passed; artifacts/checksums, outstanding risks.
- [ ] Physical Phase 2 acceptance: original ESP32 + router only; real remote command/read from another network, hidden pin deny, dynamic menu changes, alerts, revoked account, offline local timers, reboot/sync/reconnect, stale action rejection and concurrent BLE. Mark hardware/service-specific gaps pending.

## Log template (copy for each milestone/session)
- Date / active milestone:
- Status (not started / in progress / implemented / automated verified / physical verified / blocked):
- Changed files / commit:
- Architecture decisions and deviations:
- Commands and exact results (exit code / failures / test count; no invented results):
- Flash, static RAM, runtime free heap/largest block, stack and latency measurements or unavailable:
- Security/safety checks and migration compatibility:
- Physical test evidence and pending hardware tests:
- Known limitations / blockers:
- Next concrete action:

Never treat simulated/host tests as physical hardware tests; no fabricated evidence. Keep prior successful results attributed to their correct build. Preserve secrets and user data, do not publish tokens and do not perform destructive operations without permission.
