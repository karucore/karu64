# VCU118 board session — 2026-12-21: image `50955c3b…`, stages B, C, D, G and F

The first board session of image `50955c3b…`, following
[the board test plan](BOARD_TEST_PLAN.md), unattended, with SW12 all off
from start to end. **Stages B, C, D, G and F pass, with the two known
exceptions** of the [2026-11-23 record](BOARD_ACCEPTANCE-2026-11-23.md):

- translation fails with the known pristine-OpenOCD walker results;
- the OpenSSL matrix hits its 600 s limit on the board and is completed by
  the completion phase (92 pairs, none missing or bad).

**This is not an acceptance of the image: stages A and E were not run.**
Authentication needs SW12 changes on an image without soft switches, and
this image has none, so no board session has authenticated with its key
(fingerprint `13fb308a540f01b5`) yet. The boot with the entropy source off
was left out as well. Both are for the next image, where each switch
setting is a strap variant ([test plan, section 3](BOARD_TEST_PLAN.md)).
`20f8b265…` stays the last accepted image.

## Image and evidence

| Item | Value |
| --- | --- |
| Bitstream | SHA-256 `50955c3ba7bf3706410c202d06983b34bdf2e2097d6230e2eec06791fd33d5e1` |
| Bundle `vcu118_programming.tgz` | SHA-256 `fce3f1db…d152` |
| U-Boot | `2026.10-dirty (Dec 20 2026 - 06:21:19 +0000)` |
| Kernel | `7.4.0-rc7-zvk-dirty`, served by TFTP |
| SW12 | all off: lifecycle `OPEN`, no boot hold, entropy source on |
| Evidence | `_build/dbg/board-accept-20261221-50955c3b/` on the lab host, with `SHA256SUMS`; the console in `_build/boot.log`. Not in the repository |

## Results

| Stage | When (EET) | What ran | Result |
| --- | --- | --- | --- |
| B | 10:40–11:07 | `linux_zkr.py`; `kaslr-seed` in `/chosen`; three software reboots with the ROM boot checked | 3 of 3; 8 bytes of seed in each boot looked at; 3 of 3 |
| C | 11:07–11:18 | Debugger phases in `OPEN`: linux (3 cases), baremetal (9), extended (8), gdb (3), transport (4), translation (1), runcontrol (3), privilege (5), crypto-aperture (2), a 10-minute soak (1) | All pass but translation, the known exception |
| D, G | 11:19–11:54 | `getnoise` capture (7 cases), burst capture (10), restart (1), induced health-test failures (5) | None failed |
| F | 11:54–12:34 | Clean detach and boot (1); the on-board acceptance; the OpenSSL completion; a kernel breakpoint at a high virtual address (1) | Pass, with the OpenSSL exception |

The on-board acceptance of stage F: `board-accept`, `kvm-ebreak`,
`kvm-arch-timer`, `validate_v_ptrace`, `vstate_ptrace`, `vstate_prctl`,
`v_initval` and `xtest` return 0. `openssl-zvk-kat` returns 124 after
600 s with 55 of 92 pairs done; the completion phase adds the other 37:
92 pairs in 94 observations, none missing, none bad.

## Health tests

All six readings of `mentropystat` are `0x1` (state 1, no alarm, no
strikes, 0 failures) with `mentropycfg` `0x30c0000b3c37000f`: after the
first boot, after the three reboots, before the first reset-halt, after
the soak, before the induced failures, and at the end of stage F.

## Not done on this image

- Stage A (boot to the login with the entropy source off) and the
  `entropy-off` case.
- Stage E, every authentication case: `locked`, `authenticate`, `reboot`,
  `fresh-nonce`, `wrong-response`, `replay`, `expiry`, `no-hold`,
  `reboot-locked`, `disabled`, and `open` as a case of its own.
- Section 7 of the plan (the meter and the jitter captures) was not
  repeated.

The board was switched off after the session.
