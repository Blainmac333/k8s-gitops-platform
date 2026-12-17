# After a Pi crash: checklist

Use this when the Pi froze, rebooted by itself, or you had to pull the power.
The goal is to find **why** before the evidence is gone.

## Why this works now

- **The journal is saved on disk** (`pi/crash-logging/90-persistent-journal.conf`).
  Before, logs lived only in RAM, so a reboot wiped them. Now `journalctl -b -1`
  ("boot minus one") shows the logs from the boot that crashed.
- **Kernel messages are in the journal.** The errors you see printed on the Pi's
  screen come from the kernel. `dmesg` only shows the *current* boot, but
  `journalctl -k -b -1` shows the kernel messages from the crashed boot.
- **Alloy copies the journal into Loki** while the Pi is running, so you can also
  search it in Grafana, with labels like `transport="kernel"` and `priority="err"`.
- **Alerts warn about the usual causes before a crash:** under-voltage, high CPU
  temperature, out-of-memory kills, heavy swap use and disk errors (Discord).

What it can't catch: if the kernel freezes completely, the last few seconds may
never reach the disk. That's why the photo in step 1 matters.

## 1. Before you reboot

- **Take a photo of the screen** if anything is printed on it. This is the most
  valuable evidence for a hard freeze: those last kernel lines may never be
  written to disk.
- If you can still SSH in, run steps 2 and 3 now, before rebooting.
- Note the time, roughly. It makes the logs much easier to search.

## 2. After the reboot: read the crashed boot's logs

```bash
# List boots. -1 is the one that crashed, 0 is now.
journalctl --list-boots --no-pager | tail -5

# The last 200 warnings and errors before the crash
journalctl -b -1 -p warning --no-pager | tail -200

# Kernel messages only from the crashed boot (what was on the screen)
journalctl -b -1 -k --no-pager | tail -200

# The very last lines before it died, whatever their level
journalctl -b -1 -n 100 --no-pager
```

If `--list-boots` shows only one boot, the journal wasn't on disk yet. Check the
"Install crash logging" step of the last Monitoring run.

## 3. Quick hardware checks

```bash
# Power and heat flags. 0x0 means no problems since boot.
vcgencmd get_throttled
#   0x50000 or 0x50005 = under-voltage happened: power supply or cable is too weak
#   0x80000 / 0x80008  = got hot enough to throttle
vcgencmd measure_temp

# Disk (NVMe SSD or SD card), PCIe or filesystem trouble in the crashed boot
journalctl -b -1 -k --no-pager | grep -Ei 'nvme|pcie|aer|mmc|i/o error|ext4|blocked for more than|lockup|stall'

# Out-of-memory kills in the crashed boot
journalctl -b -1 -k --no-pager | grep -Ei 'out of memory|oom'

free -h
df -h /
```

Note: `vcgencmd get_throttled` resets on reboot, so after a crash it only shows
the new boot. Grafana keeps the history (step 4).

## 4. Look in Grafana

Open Grafana → **Explore**.

**Loki** (logs), set the time range to cover the crash:

| What | Query |
|---|---|
| Kernel messages | `{job="journal", transport="kernel"}` |
| All errors and warnings | `{job="journal", priority=~"emerg\|alert\|crit\|err\|warning"}` |
| One service | `{job="journal", unit="k3s.service"}` (or `docker.service`) |
| Disk / hang errors | `{job="journal", transport="kernel"} \|~ "(?i)nvme\|pcie\|mmc\|i/o error\|ext4\|blocked for more than\|lockup"` |

Loki only has what Alloy sent before the crash, so the final seconds may be
missing here even when `journalctl -b -1` has them.

**Prometheus** (metrics), look at the 30 minutes before the crash:

| What | Query |
|---|---|
| Under-voltage since boot (1 = yes) | `rpi_throttled{flag="under_voltage_since_boot"}` |
| All throttle flags | `rpi_throttled` |
| CPU temperature (°C) | `node_thermal_zone_temp` |
| Free memory | `node_memory_MemAvailable_bytes` |
| Swap used | `node_memory_SwapTotal_bytes - node_memory_SwapFree_bytes` |
| OOM kills | `increase(node_vmstat_oom_kill[10m])` |

A gap in every graph shows exactly when the Pi stopped.

## 5. What to send Claude

- The photo of the screen, if you took one.
- The output of the step 2 and 3 commands (paste them as text).
- Roughly when it crashed, and whether anything had changed (a deploy, new
  hardware, a power cut).
- Any Discord alerts from the hours before.

## One-time tip: keep crash text on the screen

A headless Pi with nobody logged in may blank its screen after a while, and a
frozen Pi can't wake it up again, so the error would be invisible. The
Monitoring workflow prints the current setting ("Console blanking"). If it isn't
`0`, add ` consoleblank=0` to the end of the single line in
`/boot/firmware/cmdline.txt` (keep it on one line), then reboot. Make a backup
copy first, because a broken `cmdline.txt` stops the Pi booting.

## Not done on purpose: hardware watchdog

A watchdog reboots the Pi automatically when it hangs. That's useful later, but
right now it would hide the crash we want to see. Add it once we know the cause.
