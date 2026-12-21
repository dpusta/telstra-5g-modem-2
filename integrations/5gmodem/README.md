# FG360 adapter for 5gmodem

Use the Telstra OpenWrt port with the matching telstra-at, telstra-bands
and /usr/libexec/telstra/epbseh.awk. The optional adapter replaces
/usr/share/5gmodem/fg360-telstra-bands.sh in a test installation of
5gmodem. A package update can replace the adapter. No change is required
to the factory firmware backend.

The adapter queries AT+EPBSEH=? for capabilities and AT+EPBSEH? for the
current selection. GSM uses frequencies in MHz. UMTS, LTE and NR use band
numbers. The modem provides a single shared NR mask. A verified mask is
saved in network.wan, while LTE EARFCN and PCI locks are temporary. Disable
automatic band steering before manual edits. Changing bands may interrupt
the connection. Use a wired management link during tests.

Run python3 integrations/5gmodem/test_radio.py from the repository root.

Build the optional helper from the repository root with CC set to the
OpenWrt SDK AArch64 musl compiler.

```sh
"$CC" -Os -Wall -Wextra -o fg360-mipc integrations/5gmodem/fg360-mipc.c -ldl
```

Install it as /usr/share/5gmodem/fg360-mipc only with a compatible 5gmodem
adapter. It shares full/at/mipc.h and the CLI lock with the firmware tools.
The standard telstra-at command remains read-only.
