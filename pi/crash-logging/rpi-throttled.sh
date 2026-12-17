#!/bin/sh
# Writes the Raspberry Pi's power/heat throttle flags as Prometheus metrics.
# node-exporter's textfile collector reads the .prom file and Prometheus
# scrapes it with the other node metrics. Run every 30s by rpi-throttled.timer.
#
# `vcgencmd get_throttled` prints e.g. "throttled=0x50005". Each bit is a flag:
#   bit 0  under-voltage now          bit 16 under-voltage has happened since boot
#   bit 1  CPU frequency capped now   bit 17 frequency capping has happened
#   bit 2  throttled now              bit 18 throttling has happened
#   bit 3  soft temperature limit now bit 19 soft temperature limit has happened
# Under-voltage (a weak power supply or cable) is a classic cause of Pi crashes
# and SD card corruption.
set -eu

DIR=/var/lib/node_exporter/textfile
OUT="$DIR/rpi_throttled.prom"
TMP="$OUT.$$"
mkdir -p "$DIR"

raw=""
if command -v vcgencmd >/dev/null 2>&1; then
  raw=$(vcgencmd get_throttled 2>/dev/null | sed -n 's/^throttled=//p') || raw=""
fi

{
  echo "# HELP rpi_throttled_check_ok 1 if vcgencmd get_throttled could be read."
  echo "# TYPE rpi_throttled_check_ok gauge"
  if [ -z "$raw" ]; then
    echo "rpi_throttled_check_ok 0"
  else
    val=$((raw))
    echo "rpi_throttled_check_ok 1"
    echo "# HELP rpi_throttled_raw Raw value of vcgencmd get_throttled."
    echo "# TYPE rpi_throttled_raw gauge"
    echo "rpi_throttled_raw $val"
    echo "# HELP rpi_throttled 1 if the throttle flag is set (see rpi-throttled.sh for meanings)."
    echo "# TYPE rpi_throttled gauge"
    for pair in 0:under_voltage_now 1:freq_capped_now 2:throttled_now 3:soft_temp_limit_now \
                16:under_voltage_since_boot 17:freq_capped_since_boot \
                18:throttled_since_boot 19:soft_temp_limit_since_boot; do
      bit=${pair%%:*}
      flag=${pair#*:}
      echo "rpi_throttled{flag=\"$flag\"} $(( (val >> bit) & 1 ))"
    done
  fi
} > "$TMP"

# Rename in one step so node-exporter never reads a half-written file.
chmod 644 "$TMP"
mv "$TMP" "$OUT"
