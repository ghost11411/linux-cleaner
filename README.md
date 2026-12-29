# Linux Helper Script

Updates, repairs, cleans and checks Kali, Debian and Ubuntu. Before it changes anything it shows what would change and asks **Y or N**. Afterwards it lists what passed and what failed.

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
| `--quick` | Every user's trash, thumbnails, APT package cache, old temporary files |
| `--standard` | Quick, plus unused packages and config left by removed packages |
| `--deep` | Standard, plus old kernels, journal entries older than 7 days, rotated logs, crash reports |
| `--custom` | Asks about each item |

### Check

These only look. The network check offers to restart the network service if something is wrong, and asks first.

| Mode | What it shows |
| --- | --- |
| `--check` | Full disks, low memory, waiting updates, broken packages, failed services, and if a restart is needed |
| `--security` | Extra admin accounts, empty passwords, risky SSH settings, a missing firewall, and ports other computers may reach |
| `--network` | If the address, router, internet and DNS work |
| `--big-files` | The largest files over 100 MB and the largest folders |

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
- Upgrades keep config files you have edited, and always list every package that would be removed.
- After an update, the script says if a restart is needed.
- The security check covers common mistakes. It is not a full security audit.
- Rotated logs can matter for an investigation. Skip `--deep` if you need them.
- The exit code is 0 when everything worked, 1 if something failed, the network is still broken or the script could not run, and 2 for a wrong option.
