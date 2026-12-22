# VCU118 board acceptance — 2026-12-22: image `5737b8e1…` and its switch variants

The first board session of image `5737b8e1…` and of its five switch
variants, following [the board test plan](BOARD_TEST_PLAN.md). It ran
unattended with SW12 all off from start to end: each switch setting was a
strap variant, and programming it was the power-on. **All stages, A to G,
ran, and the image is accepted with the two known exceptions** of the
[2026-11-23 record](BOARD_ACCEPTANCE-2026-11-23.md):

- translation fails with the known pristine-OpenOCD walker results
  (OpenOCD's software walker returns data for six mappings that it should
  reject);
- the OpenSSL matrix hits its 600 s limit on the board and is completed by
  the completion phase (92 pairs, none missing or bad).

All twelve authentication cases pass with algorithm `0x04`. They are the
first with this key, and the first in which `open`, `fresh-nonce`,
`no-hold`, `disabled` and `reboot-locked` ran on an image with the SHA3-256
ROM.

## Image and evidence

| Item | Value |
| --- | --- |
| Bitstream | SHA-256 `5737b8e19e7c869b276501c2f4f9d0d4c109aedb1604890a4865d3359ec4a5d7`; [build record](MEASUREMENTS.md#fpga-image--2026-12-21) |
| Bundle `vcu118_programming.tgz` | SHA-256 `4a5f9ad1…7d07` |
| Variants | `1010` `590bb7d8…`, `1000` `29552f36…`, `1100` `2562dfca…`, `0001` `d59e7924…`, `1011` `90ebb211…`; all six bitstreams and bundles matched the hashes in the test plan before the session |
| Authentication key | fingerprint `13fb308a540f01b5`; the main bundle's authentication record verified against the bitstream and the key |
| U-Boot | `2026.10-dirty (Dec 21 2026 - 10:46:01 +0000)` |
| Kernel | `7.4.0-rc7-zvk-dirty`, SHA-256 `8388a182…59ab`, served by TFTP |
| Device tree | `784e2762…`, the one in the bundle |
| SW12 | all off throughout |
| Evidence | `_build/dbg/board-accept-20261222-5737b8e1/` on the lab host, with the console log and `SHA256SUMS`. Not in the repository |

## Results

| Stage | When (EET) | What ran | Result |
| --- | --- | --- | --- |
| B | 10:50–11:17 | `linux_zkr.py`; `kaslr-seed` in `/chosen`; three software reboots with the ROM boot checked | 3 of 3; 8 bytes of seed in both boots looked at; 3 of 3 |
| E | 11:17–12:05, 12:14 | The twelve authentication cases, below | 12 of 12 |
| A | 12:05–12:13 | Boot with the entropy source off (variant `0001`), `linux_zkr.py` | U-Boot prints "No RNG device" and boots on; 3 of 3 |
| C | 12:20–12:31 | Debugger phases in `OPEN`: linux (3 cases), baremetal (9), extended (8), gdb (3), transport (4), translation (1), runcontrol (3), privilege (5), crypto-aperture (2), a 10-minute soak (1) | All pass but translation, the known exception |
| D, G | 12:31–13:05 | `getnoise` capture (7 cases), burst capture (10), restart (1), induced health-test failures (5) | None failed |
| F | 13:05–13:46 | Clean detach and boot (1); the on-board acceptance; the OpenSSL completion; a kernel breakpoint at a high virtual address (1) | Pass, with the OpenSSL exception |

The on-board acceptance of stage F: `board-accept`, `kvm-ebreak`,
`kvm-arch-timer`, `validate_v_ptrace`, `vstate_ptrace`, `vstate_prctl`,
`v_initval` and `xtest` return 0. `openssl-zvk-kat` returns 124 after
600 s with 55 of 92 pairs done; the completion phase brings it to 92 pairs
in 94 observations, none missing, none bad.

## Authentication

| Case | Setting | Checks | Seen |
| --- | --- | --- | --- |
| `locked` | `1010` | 13 | OpenOCD's examination refused |
| `authenticate` | the same power-on | 28 | unlocked 0.19 s after the REQUEST |
| `reboot` | the same power-on | 66 | the grant survives a software reboot |
| `fresh-nonce` | `1010` | 29 | a new nonce; unlocked in 0.19 s |
| `wrong-response` | `1010` | 23 | refused |
| `replay` | `1010` | 25 | an earlier accepted response refused |
| `expiry` | `1010` | 298 | window open at 14.30 s, closed at 14.35 s |
| `no-hold` | `1000` | 18 | Linux boots with the debugger locked out |
| `reboot-locked` | the same power-on | 63 | a software reboot keeps it locked |
| `disabled` | `1100` | 19 | Linux boots, debug refused |
| `entropy-off` | `1011` | 87 | no challenge; window closed after 1.77 s; Linux boots |
| `open` | `0001` | 8 | `seed` in `BIST` in 20 reads from Debug Mode |

The result files say "CPU reset button" for the power-on. That is the
harness's fixed text: the button was not used, and each power-on was a
programming of the variant.

## Soft switches

Each of the five variants gave the setting it is named for, with SW12 all
off: positions 1 to 3 as the Debug Module shows them, position 4 by what
the entropy source does. The image itself was programmed again after the
variants, and stages C, D, G and F ran on it.

## Health tests

All six readings of `mentropystat` are `0x1` (state 1, no alarm, no
strikes, 0 failures) with `mentropycfg` `0x30c0000b3c37000f`: after the
first boot, after the three reboots, before the first reset-halt, after
the soak, before the induced failures, and at the end of stage F.

## Not done on this image

Whether `/chosen` lacks a `kaslr-seed` with the entropy source off, one of
the observations of section 7.7, was not looked at in stage A.


Section 7 of the plan (the meter and the jitter captures) was not
repeated, and the noise and restart data of stages D and G were captured
but not put through the SP 800-90B estimators. The
[assessment](../doc/sp800-90b-assessment.md) remains that of image
`20f8b265…`.

The image itself, not a variant, is on the board after the session.
