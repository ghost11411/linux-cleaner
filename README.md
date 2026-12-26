# Linux Cleaner

Cleans up Kali, Debian and Ubuntu. It shows what it found, asks **Y or N**, cleans it, then lists what passed and what failed.

## Use

```bash
git clone https://github.com/ghost11411/linux-cleaner.git
cd linux-cleaner
sudo bash linux-cleaner.sh
```

This opens a menu. To skip the menu, name a mode, for example `sudo bash linux-cleaner.sh --quick`.

| Mode | What it cleans |
| --- | --- |
| `--quick` | Every user's trash, thumbnails, APT package cache, old temporary files |
| `--standard` | Quick, plus unused packages and config left by removed packages |
| `--deep` | Standard, plus journal entries older than 7 days, rotated logs, crash reports |
| `--custom` | Asks about each item |

| Option | What it does |
| --- | --- |
| `--dry-run` | Shows what would be cleaned and changes nothing |
| `--tmp-days N` | Cleans temporary files untouched for N days (default 7) |
| `--verbose` | Lists every item, not just the first 10 |
| `--help` | Shows the help |

## Good to know

- Deleted files cannot be recovered. Try `--dry-run` first.
- Rotated logs can matter for an investigation. Skip `--deep` if you need them.
- The exit code is 0 when everything worked, 1 if something failed or the script could not run, and 2 for a wrong option.

## Tests

```bash
bash tests/test-linux-cleaner.sh
```

The tests use temporary fake folders and fake system commands, so they do not clean your computer.
