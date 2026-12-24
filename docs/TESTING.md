# Testing

## QEMU (no router needed)

The `vm*.sh` scripts run inside the build container (`./build.sh shell`). They boot our images under
`qemu-system-aarch64` (virt, Cortex-A55) with a stock-config 4.19.190 kernel built by `test-kernel/`:

* `test-kernel/build.sh`: upstream 4.19.190 with the router's own configuration (`config-vendor-4.19.190`, from the
  vendor kernel's IKCFG) adapted for QEMU. VM use only: **never flash these kernels**.
* `test-kernel/build-check.sh`: the same plus the router's hidden start check (`/bin/modem_status`, see FINDINGS §4).
* `test-kernel/build-mod.sh`: firewall as modules, like the router (finds bugs a built-in firewall hides).
* `test-kernel/build-ref.sh`: an analysis-only reference build for the function-by-function kernel comparison.

The VM disk mimics the router: partition 1 `rootfs_b` (= `/dev/vda1`), plus stand-ins for other partitions to prove
they are never written. The router's drivers cannot load in the VM (different kernel build); Wi-Fi and modem are
replaced by stand-ins where needed.

| Script | Covers |
|---|---|
| `vmguard1.sh`, `vmguard2.sh a/b/c` | start guard and rescue: crashes, hangs, missing SSH, damaged counters/settings, read-only storage, factory reset, power cuts |
| `vmfull.sh`, `vmwifi-full.sh` | the full system with stand-in hardware; once-per-start Wi-Fi rules, invalid Wi-Fi settings stay off |
| `vmram.sh`, `vmcold.sh`, `vmcold-mod.sh` | the memory-only switch and the one-time cold start used by the first install |
| `vmmodem*.sh` | modem data copies, safety rules, a full modem session with stand-in programs |
| `vmflash.sh a/b/c`, `vmflash-run.sh`, `vmflash-real.sh` | `telstra-flash` and its launcher: refusals, write errors, restore, unrecoverable cases, the real image |
| `vmcheck.sh` | an image without `/bin/modem_status` loops; ours starts (kernel with the start check) |
| `vmcut.sh` | power cuts right after the critical part and halfway through the rest of the first install |
| `vmupgrade.sh a/b/c` | firmware upgrade from our system: 4 → 5 and 5 → 5 with kept settings; refusals; power cuts in both phases |

Run the suites that matter for a change, once, on the final build. Firmware writes, the start path and the storage layout
need VM coverage; a LuCI page or an LED rule does not.

Every suite ends with a non-zero exit status if a check failed.

`openwrt612/test_*.py` run without a VM or a router, and on GitHub for every push (Alpine and Debian), together with a
syntax check of every shell script. `test_slots.py` runs the real `slotA-trial-mac.sh` against a simulated router and
bootloader, including failed writes.

## On the router (memory-only, nothing written)

`ram/` builds memory-only systems and `ram/mac/run-test-mac.sh` / `ram/linux/run-test.sh` switch the running stock
router into one, test it and restart back into the stock system (a timer guarantees the restart). `tools/battery-test.sh`
is a read-only test battery for an installed system (health, firewall exposure, 5G registration, DNS/NTP, speed and
latency under load, an optional download soak).
