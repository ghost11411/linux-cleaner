# Linux Helper Script

[![Test](https://github.com/ghost11411/linux-helper-script/actions/workflows/test.yml/badge.svg?branch=main)](https://github.com/ghost11411/linux-helper-script/actions/workflows/test.yml)

Updates, repairs, cleans, checks and sets up Linux computers. Before it changes anything it shows what would change and asks **Y or N**. Afterwards it lists what passed and what failed.

## Supported systems

| Family | Examples |
| --- | --- |
| Debian (APT) | Kali, Debian, Ubuntu, Linux Mint |
| Fedora (DNF) | Fedora, Rocky Linux, AlmaLinux |
| Arch (pacman) | Arch, Manjaro, EndeavourOS |

Systems that update as one image, such as Fedora Silverblue and SteamOS, are not supported.

Every change to the script is tested automatically on Kali, Debian, Ubuntu, Fedora, Rocky Linux, AlmaLinux, Arch and Manjaro. The tests install, update, break, repair and clean real packages, and run the check-up, security, network and big file checks. They run in containers, so removing old kernels, disk health, startup, sound and clock fixes are not covered. Try `--dry-run` first, and open an issue if something looks wrong.

## Use

```bash
git clone https://github.com/ghost11411/linux-helper-script.git
cd linux-helper-script
sudo bash linux-helper-script.sh
```

This opens a menu. To skip the menu, name a mode, for example `sudo bash linux-helper-script.sh --update`.

### Update and repair

| Mode | What it does |
| --- | --- |
| `--update` | Refreshes the package lists and installs updates |
| `--full-upgrade` | Same, but may also remove packages to finish the upgrade. Kali recommends this kind of upgrade |
| `--old-kernels` | Removes old kernels |
| `--repair` | Finishes interrupted installs and fixes broken packages |

### Clean

| Mode | What it cleans |
| --- | --- |
| `--quick` | Every user's trash, thumbnails, package cache, old temporary files |
| `--standard` | Quick, plus unused packages and config left by removed packages |
| `--deep` | Standard, plus old kernels, journal entries older than 7 days, rotated logs, crash reports |
| `--custom` | Asks about each item |

### Check

These only look. The network check can restart the network service and the disk check can install its tool, but both ask first.

| Mode | What it shows |
| --- | --- |
| `--check` | Full disks, low memory, waiting updates, broken packages, failed services, and if a restart is needed |
| `--security` | Extra admin accounts, empty passwords, risky SSH settings, a missing firewall, and ports other computers may reach |
| `--network` | If the address, router, internet and DNS work |
| `--big-files` | The largest files over 100 MB and the largest folders |
| `--disk-health` | If a disk is failing or worn out. Offers to install `smartmontools` if it is missing |

### Fix and set up

| Mode | What it does |
| --- | --- |
| `--fix` | Opens a menu with the four fixes below |
| `--fix-sound` | Restarts your sound service and turns off mute |
| `--fix-clock` | Sets the clock from the internet |
| `--fix-package-lock` | Shows which program is blocking installs, waits for it, and finishes interrupted installs |
| `--fix-kali-sources` | Adds a missing Kali package source, or replaces an old signing key |
| `--startup` | Shows what is slow at startup and offers to turn off services you may not need |
| `--setup` | Installs groups of software you pick: everyday tools, media and office, programming, and Kali tool sets on Kali |

### Options

| Option | What it does |
| --- | --- |
| `--dry-run` | Shows what would change and changes nothing |
| `--tmp-days N` | Cleans temporary files untouched for N days (default 7) |
| `--verbose` | Lists every item, not just the first 10 |
| `--help` | Shows the help |

## Good to know

- Deleted files cannot be recovered. Try `--dry-run` first.
- Old kernel removal keeps the running kernel and the newest one. If those are the same, it also keeps the one before. It stops if anything else would be removed too.
- On Arch, `--update` and `--full-upgrade` do the same, and `--setup` and `--repair` also install all updates, because Arch does not support partial upgrades. Old kernels do not apply there.
- Upgrades keep config files you have edited, and always list every package that would be removed.
- After an update, the script says if a restart is needed.
- The package lock fix never stops a running install or removes a lock in use, because that can break packages.
- The Kali key is only used if its fingerprint matches the one [published by Kali](https://www.kali.org/blog/new-kali-archive-signing-key/).
- `--startup` only offers services from a short list, and shows how to undo each change.
- The security check covers common mistakes. It is not a full security audit.
- Rotated logs can matter for an investigation. Skip `--deep` if you need them.
- The exit code is 0 when everything worked, 1 if something failed, the network is still broken or the script could not run, and 2 for a wrong option.
