# opengnss: position without MediaTek's programs

`opengnss` replaces `mnld`, `libgnsshal`, `libmnl_gnss` and the receiver helper. It loads the
chip code, controls both links (L1 and L5), decodes the measurements and the satellites'
own orbit data, calculates the position and writes NMEA once a second to
`/var/run/fg360-gnss/nmea`. It needs no network and sends nothing anywhere.

Still needed from MediaTek: the code that runs inside the GNSS core (107 KB). It is not in
this repository. Take it from the firmware of your own router and do not share it:

```sh
python3 kernel-port/gnss/open/extract-chip-code.py libmnl_gnss.so.0 "$RUNTIME/chip"
```

The tool accepts only the library version for which the start messages in `chip.h` were seen.

## Build

With the OpenWrt AArch64 musl toolchain on PATH and STAGING_DIR set:

```sh
aarch64-openwrt-linux-musl-gcc -Os -s -Wl,-z,max-page-size=4096 \
  -o "$RUNTIME/opengnss" kernel-port/gnss/open/opengnss.c -lm -pthread
python3 kernel-port/gnss/open/make-almanac.py BRDC....rnx > "$RUNTIME/almanac.txt"
```

A static build made in an arm64 Alpine container (`gcc -static`) works too. The almanac comes
from any public RINEX 3 broadcast file. It only tells the chip which satellites are up and is
used for up to 180 days; the program then keeps its own from what it receives.

If `$RUNTIME` holds `opengnss`, the image build installs it with the chip code and the almanac
and leaves all vendor programs out. The service stays off until started, as before.

## Behaviour

- Under open sky the first position took 28 to 56 seconds (five recordings
  replayed, one live run). Weak signals need longer, because
  the orbit data comes only from the satellites. Nothing is shown while the satellites stand
  so badly that errors are magnified (HDOP of 8 or more).
- GPS, Galileo, BeiDou and GLONASS on L1/B1/G1 are used. L5 is started but not used:
  in five recordings under open sky its ranges were only noise, and MediaTek's program hardly heard it either.
- In the same six, the horizontal distance to the median position of MediaTek's program
  was 4 to 13 m in the median and at most 19 m. That is a comparison, not a survey.
- The height is above the ellipsoid. `--geoid <m>` converts it to height above sea level.
- `/etc/opengnss.state` keeps orbits and the place in whole degrees (about 100 km), readable by
  root only and written at most once a day. Delete it to forget them.
- The log never contains a position. `--record` and the NMEA file do: do not share them.

`openwrt612/test_opengnss.py` checks the program with made-up satellites over a made-up place.
