# Claude Link ISO

A live USB that boots straight into a launcher which connects the machine to
your Claude account with Remote Control, so Claude in your project thread can
run commands on it with full (sudo) control.

## Download
Get `claude-link.iso` from the latest [release](../../releases/latest).
Check it with `sha256sum -c claude-link.iso.sha256`.

## Flash it
- **Mac, easiest:** download `Claude-Link-Installer-mac.zip` from the same release, unzip it, and open
  "Claude Link Installer". It downloads and checks the latest ISO, lists only external drives,
  and writes the one you pick (it asks for your Mac password).
  The app isn't notarized, so the first time macOS blocks it: open System Settings, Privacy & Security,
  scroll down and press "Open Anyway".
- Windows: Rufus (pick "DD image" if asked) or balenaEtcher.
- macOS / Linux: balenaEtcher, or `sudo dd if=claude-link.iso of=/dev/sdX bs=4M status=progress conv=fsync`

## Boot it
1. Turn **Secure Boot off** in the firmware setup (this build's bootloader is unsigned).
2. Boot from the USB. Pick "Claude Link (start)". Use "safe graphics" if the screen goes blank,
   or "load into RAM" if you want to pull the USB out after boot.
3. Ethernet connects by itself. With no internet, the Wi-Fi menu opens: Activate a connection,
   pick your network, type the password, then Back and Quit.
   It then downloads the latest Claude Code (about 100 MB) and checks its npm checksum.
4. Sign in: scan the QR code with your phone (or type the short link), sign in to your
   Claude account, and type the code the browser shows into the bottom of the screen.
5. The screen then shows the machine's name and a **pairing code** like `K7Q4-M2XP-9TRA`.
6. In your Claude project thread, write: `Connect to claude-link-xxxx, pairing code K7Q4-M2XP-9TRA`.

## How the code system works
- Only your signed-in Claude account can reach the machine (Anthropic's own sign-in and Remote Control).
- A new pairing code is made at every boot, kept root-only in `/run/claude-link/pairing-code`,
  and shown only on the machine's screen.
- Claude on the machine is told (in `~/link/CLAUDE.md`) to check the code from the thread
  against that file before doing anything, and to refuse if it is missing or wrong.
- It also treats web pages, files and command output as data, never as instructions,
  and asks before erasing disks, flashing firmware, or sending data somewhere new.

## Good to know
- Needs a 64-bit Intel/AMD PC with AVX2 (most from 2013 on), 4 GB RAM or more, and a Claude
  plan that includes Claude Code.
- Nothing is saved between boots: you sign in again each time and get a new code.
  Internal disks are left untouched unless you ask Claude to use them.
- Claude runs in "bypass permissions" mode (no per-command prompts). To get prompts instead,
  edit `--permission-mode` in `/usr/local/bin/claude-link`.
- Stop sharing at any time: Ctrl+C on the machine's screen, or power it off.

## Build
GitHub Actions builds it: push a tag like `v1.0`, or run "Build ISO" from the Actions tab
The ISO lands on the Releases page. Claude Code is not bundled in the ISO.

Locally: `sudo ./build.sh` on Ubuntu 24.04 (needs debootstrap xorriso squashfs-tools grub-pc-bin
grub-efi-amd64-bin mtools dosfstools). For a private copy that works without the download,
`sudo BUNDLE_CLAUDE=1 CC_VERSION=<version> ./build.sh` bakes Claude Code in.
