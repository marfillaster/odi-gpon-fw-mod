# odi-gpon-fw-mod

Build script and overlay that modifies a stock **ODI DFP-34X-2C2** (`RTL9601D`, Lexra RLX5281, Linux 2.6.30.9) firmware image without shipping any vendor binaries.

## What the mod adds

1. **Upgraded SSH server (Dropbear `c5c9b90e`) on port 22**
   - Static MIPS-I soft-float `dropbearmulti` (`dropbear`, `dropbearkey`, `scp`) built against musl 1.2.6 with a software thread pointer (no `rdhwr`).
   - Modern key exchange (curve25519 + mlkem768 hybrid) and per-device `ed25519` + `ecdsa-p384` host keys generated on boot by `/etc/init.d/rc36` into persistent `/var/config/dropbear/`.
   - Public-key authentication from persistent `/var/config/ssh/authorized_keys` (`-D /var/config/ssh`) alongside password login.
   - Stock Dropbear 0.48 is preserved as `/bin/dropbear-0.48` on port **2022** (`ssh-legacy`) for recovery. Telnet (`23`) and TFTP (`69`) are unchanged.

2. **Read-only GPON telemetry HTTP endpoint on port 8080**
   - `/bin/telemetry-http`, launched on demand by `inetd` (`webcache`, `8080/tcp`).
   - No authentication, no daemon, no cron. Any `GET` returns JSON with transceiver optics, PON state, uptime, running slot, and firmware version — no serial, PLOAM, or OMCI identity:
     ```json
     {"uptime":5551,"pon_state":"O5","pon_state_text":"Operation State","rx_power_dbm":-22.291480,"tx_power_dbm":2.046921,"temperature_c":53.203125,"voltage_v":3.217100,"bias_current_ma":19.150000,"slot":1,"firmware":"V1.7.1"}
     ```
   - Caches the snapshot at `/tmp/telemetry.json` (ramfs, replaced in place) for 30 seconds under a `mkdir` lock (`/tmp/telemetry.lock`, cleared after 60 seconds). Non-`GET` requests receive `405 Method Not Allowed`.

## Platform constraints

- **CPU / kernel:** Lexra RLX5281 on Realtek Linux 2.6.30.9. The kernel does not emulate `rdhwr` (delivers `SIGSEGV`), while `ll`/`sc`, `sync`, `lwl`/`lwr`/`swl`/`swr`, and `set_thread_area` work. `patches/musl-softtp/` keeps musl's thread pointer in a hidden variable instead of `rdhwr` (valid for single-threaded binaries such as Dropbear), and `scripts/isa_check.py --fail-rdhwr` fails the build if any `rdhwr` slips into `dropbearmulti`.
- **PTYs:** The kernel has no `devpts` or `/dev/ptmx`, only legacy BSD `ptyp0`/`ptyp1`, so Dropbear is configured with `--disable-openpty` (max 2 concurrent PTY sessions).
- **Archive format:** BusyBox 1.12.4 `tar` rejects macOS `bsdtar` archives. The builder packs with GNU `tar --format=gnu` inside Debian and verifies the output archive and `md5.txt` with the stick's own BusyBox 1.12.4 under `qemu-mips`.
- **Flash layout:** `k0`/`k1` (`mtd4`/`mtd6`) are `0x14c000` bytes (1,359,872 B); `r0`/`r1` (`mtd5`/`mtd7`) are `0x274000` bytes (2,572,288 B). The build checks both limits before packing.

## Requirements

- A container runtime: `docker`, `podman`, or macOS Apple `container` (auto-detected).
- A stock ODI DFP-34X-2C2 firmware tar (tested with `M110_sfp_ODI_220923.tar`).

## Build

```sh
./build.sh --stock-tar /path/to/M110_sfp_ODI_220923.tar
```

The first run builds the MIPS-I soft-float `musl-softtp` cross-toolchain (~10–15 min) and static `dropbearmulti` (~30 s) and caches both under `./cache/`. Subsequent runs finish in a few seconds.

Useful options:

| Flag | Purpose |
|------|---------|
| `--stock-tar <file>` | Stock ODI firmware tar (required). |
| `--rootfs <file>` | Replace the tar's `rootfs` with a raw squashfs or `mtd5.bin` dump from your own stick (for sticks whose running `r0` already carries community scripts such as `rc35` / `fix_speed.sh` / `fix_vlan_tag.sh`). |
| `--fwu-ver <ver>` | Override `fwu_ver` (e.g. `V1.7.1`) so `fwu.sh` writes that version to `sw_versionN`. Defaults to the stock tar's `fwu_ver`. |
| `--toolchain <tgz>` | Reuse an existing `toolchain-mips1-muslsf.tgz` instead of compiling GCC/musl. |
| `--dropbear-bin <bin>` | Reuse an existing static `dropbearmulti` binary (still checked with `isa_check.py --fail-rdhwr`). |
| `--out-dir <dir>` | Output directory (default: `./dist`). |
| `--out-name <file>` | Output tar filename (default: `<stock-stem>-dropbear-telemetry.tar`). |
| `--rebuild-toolchain` | Force rebuilding the toolchain. |
| `--rebuild-dropbear` | Force rebuilding `dropbearmulti`. |
| `--runtime <name>` | Force `docker`, `podman`, or `container`. |

Outputs written to `./dist/`:

- `<name>.tar` — vendor-compatible firmware tar (`fwu.sh`, `rootfs`, `uImage`, `fwu_ver`, `md5.txt`), verified with the stick's BusyBox 1.12.4.
- `uImage` and `rootfs` — raw images for direct MTD flashing over SSH.
- `FLASH-MD5SUMS.txt` — raw MD5s, tar SHA-256, and `0xFF`-padded partition MD5s for `mtd6` (`k1`) and `mtd7` (`r1`).
- `rootfs-diff.txt` — unified diff of `unsquashfs -lls` between stock and modded rootfs.

## Install (dual-slot safe flash to slot 1)

This flashes the modded image into **slot 1** (`k1`/`r1`) and leaves stock untouched in **slot 0** (`k0`/`r0`).

Slot 0 has ~2 MB of free RAM and `/var/tmp` is ramfs, so do not copy the 3 MB tar to the stick when booted on stock. Stream `uImage` and `rootfs` straight to flash over SSH.

### 1. Define a legacy SSH helper for stock slot 0

Stock Dropbear 0.48 requires legacy algorithms and uses a shared RSA host key (keep it in a separate `known_hosts` file so it does not conflict with slot 1's per-device keys):

```sh
alias ssh-stick0='ssh \
  -o KexAlgorithms=+diffie-hellman-group1-sha1 \
  -o HostKeyAlgorithms=+ssh-rsa \
  -o PubkeyAcceptedAlgorithms=+ssh-rsa \
  -o Ciphers=+3des-cbc \
  -o PreferredAuthentications=password \
  -o PubkeyAuthentication=no \
  -o UserKnownHostsFile=~/.ssh/odi-slot0-known_hosts \
  admin@192.168.1.1'
```

Dropbear 0.48 occasionally hangs on commands with shell globs; keep remote commands simple.

### 2. Back up all flash partitions first

```sh
mkdir -p backup && cd backup
ssh-stick0 'cat /proc/mtd'
for i in 0 1 2 3 4 5 6 7; do
  ssh-stick0 "cat /dev/mtd$i" > "mtd$i.bin"
done
ssh-stick0 'md5sum /dev/mtd0 /dev/mtd1 /dev/mtd2 /dev/mtd3 /dev/mtd4 /dev/mtd5 /dev/mtd6 /dev/mtd7' > stick-md5.txt
md5sum mtd*.bin   # compare against stick-md5.txt
```

Keep `mtd1` (`env`) and `mtd3` (`config`) private — they hold the stick's identity and calibration.

### 3. Boot into slot 0 and verify partition layout

```sh
ssh-stick0 'nv getenv sw_active; nv getenv sw_commit; cat /proc/mtd'
```

If `sw_active` is `1`, boot slot 0 first (`nv setenv sw_tryactive 0; reboot`). Confirm `/proc/mtd` shows:

- `mtd6`: `0014c000` `"k1"`
- `mtd7`: `00274000` `"r1"`

Stop if the layout differs on your stick.

### 4. Stream `uImage` and `rootfs` into slot 1

From the repo root (after `./build.sh` populated `./dist/`):

```sh
ssh-stick0 'flash_eraseall /dev/mtd6 && cat > /dev/mtd6' < dist/uImage
ssh-stick0 'flash_eraseall /dev/mtd7 && cat > /dev/mtd7' < dist/rootfs
```

Verify both partitions against the `0xFF`-padded hashes in `dist/FLASH-MD5SUMS.txt`:

```sh
ssh-stick0 'md5sum /dev/mtd6 /dev/mtd7'
cat dist/FLASH-MD5SUMS.txt
```

Both hashes must match before rebooting. If you passed `--fwu-ver`, update `sw_version1` to match:

```sh
ssh-stick0 'nv setenv sw_version1 V1.7.1'
```

### 5. One-shot test boot into slot 1

The bootloader checks `sw_tryactive`: if it is `2`, it boots `sw_commit`; otherwise it boots `sw_tryactive` **once** with the watchdog enabled (resetting `sw_tryactive=2` before booting). If slot 1 fails to boot or you power-cycle the stick without committing, the next boot returns to stock slot 0.

```sh
ssh-stick0 'nv setenv sw_commit 0; nv setenv sw_tryactive 1; reboot'
```

Wait ~30 seconds for the stick to come back and generate its host keys in `/var/config/dropbear/` on first boot, then test:

```sh
# Modern SSH on port 22 (no legacy options needed)
ssh admin@192.168.1.1 'nv getenv sw_active; ls -l /var/config/dropbear'

# Read-only GPON telemetry JSON on port 8080
curl -s http://192.168.1.1:8080/
```

Install an SSH public key (persists across reboots and slot switches on `/var/config` jffs2):

```sh
cat ~/.ssh/id_ed25519.pub | ssh admin@192.168.1.1 \
  'mkdir -p /var/config/ssh && chmod 700 /var/config/ssh && cat >> /var/config/ssh/authorized_keys && chmod 600 /var/config/ssh/authorized_keys'
```

Test key-based login:

```sh
ssh -o PubkeyAuthentication=yes -o PasswordAuthentication=no admin@192.168.1.1 'uptime'
```

### 6. Commit slot 1

Once SSH, key auth, telemetry, and GPON registration (`O5`) check out:

```sh
ssh admin@192.168.1.1 'nv setenv sw_commit 1'
```

## Revert to stock (slot 0)

Stock remains intact in slot 0 (`k0`/`r0`).

- **Try stock for one boot** (returns to slot 1 on the next reboot):
  ```sh
  ssh admin@192.168.1.1 'nv setenv sw_tryactive 0; reboot'
  ```

- **Permanently revert to stock slot 0:**
  ```sh
  ssh admin@192.168.1.1 'nv setenv sw_commit 0; nv setenv sw_tryactive 2; reboot'
  ```

- **If port 22 is unreachable while on slot 1:** connect via the stock Dropbear 0.48 fallback on port **2022** (using the legacy SSH flags above with `-p 2022`) or telnet on port **23**, then run `nv setenv sw_commit 0; nv setenv sw_tryactive 2; reboot`.

- **Optional cleanup after reverting to slot 0:** `/var/config/dropbear` and `/var/config/ssh` are ignored by stock firmware. To remove them or restore slot 1 to its pre-mod contents:
  ```sh
  ssh-stick0 'rm -rf /var/config/dropbear /var/config/ssh'
  # Optional: restore original mtd6/mtd7 from backup
  ssh-stick0 'flash_eraseall /dev/mtd6 && cat > /dev/mtd6' < backup/mtd6.bin
  ssh-stick0 'flash_eraseall /dev/mtd7 && cat > /dev/mtd7' < backup/mtd7.bin
  ```

## Related repositories

- [marfillaster/odi-gpon-cwmp](https://github.com/marfillaster/odi-gpon-cwmp): RouterOS container that reads the `:8080` telemetry JSON, reports the optics to the ISP's TR-069 ACS (read-only) and serves a LAN dashboard with GPON history graphs.
- [marfillaster/gpon-telemetry](https://github.com/marfillaster/gpon-telemetry): standalone GPON optical dashboard; reads the `:8080` JSON when `GPON_JSON_URL` is set, or scrapes the stock web UI otherwise.

## Credits

This mod builds on [Anime4000/RTL960x](https://github.com/Anime4000/RTL960x) and the community around it: the stock ODI DFP-34X-2C2 firmware images it starts from (tested with `M110_sfp_ODI_220923.tar` from that repository's `Firmware/DFP-34X-2C2/`), and its documentation of the stick's firmware slots, `flash`/`mib` settings and diagnostics.

- Anime4000, author and project lead of RTL960x, and its top contributors: jason-akw, zentavr, Strykar, tonyfulls845, pccr10001, koge97, jameywine, robkegeenen, rajkosto.
- Out-of-tree contributors to that research: rajkosto, stich86, O3, CATCrypt, tdmadam, SkateWarp, Ryukura, wackejohn, YuukiJapanTech.

This repository was written with AI assistance (Claude and Gemini). AI agents working on it follow the RTL960x rules: see [AGENTS.md](AGENTS.md).

## License

[MIT](LICENSE). This repository contains no vendor firmware or binaries; you supply your own stock image.
