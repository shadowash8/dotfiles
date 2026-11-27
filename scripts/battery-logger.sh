#!/usr/bin/env bash

# Locate the battery
BAT=$(find /sys/class/power_supply/ -name "BAT*" | head -n 1)
LOGDIR="$HOME/.local/share/battery-logs"
mkdir -p "$LOGDIR"
LOGFILE="$LOGDIR/battery_$(date '+%Y-%m-%d').csv"

if [ -z "$BAT" ]; then
    echo "No battery found!"
    exit 1
fi

# Add fastfetch snapshot and CSV header if today's file is new
if [ ! -f "$LOGFILE" ]; then
    if command -v fastfetch >/dev/null 2>&1; then
        fastfetch --logo none --pipe | sed 's/^/# /' > "$LOGFILE"
        echo "#" >> "$LOGFILE"
    fi
    echo "Timestamp,Status,Capacity_Percent,Voltage_V,Energy_Wh,CPU_Used_Pct,RAM_Used_GB,RAM_Used_Pct,Top_Proc" >> "$LOGFILE"
fi

get_cpu_usage() {
    read -r _ u1 n1 s1 i1 w1 irq1 sirq1 st1 _ < /proc/stat
    sleep 1
    read -r _ u2 n2 s2 i2 w2 irq2 sirq2 st2 _ < /proc/stat

    local idle1=$((i1 + w1))
    local idle2=$((i2 + w2))
    local total1=$((u1 + n1 + s1 + idle1 + irq1 + sirq1 + st1))
    local total2=$((u2 + n2 + s2 + idle2 + irq2 + sirq2 + st2))

    local diff_total=$((total2 - total1))
    local diff_idle=$((idle2 - idle1))

    awk "BEGIN {printf \"%.1f\", ($diff_total - $diff_idle) * 100 / $diff_total}"
}

while true; do
    # Roll over to a new file if it passes midnight
    LOGFILE="$LOGDIR/battery_$(date '+%Y-%m-%d').csv"
    if [ ! -f "$LOGFILE" ]; then
        if command -v fastfetch >/dev/null 2>&1; then
            fastfetch --logo none --pipe | sed 's/^/# /' > "$LOGFILE"
            echo "#" >> "$LOGFILE"
        fi
        echo "Timestamp,Status,Capacity_Percent,Voltage_V,Energy_Wh,CPU_Used_Pct,RAM_Used_GB,RAM_Used_Pct,Top_Proc" >> "$LOGFILE"
    fi

    timestamp=$(date "+%Y-%m-%d %H:%M:%S")
    status=$(cat "$BAT/status")
    capacity=$(cat "$BAT/capacity")

    voltage_uv=$(cat "$BAT/voltage_now")
    voltage=$(awk "BEGIN {printf \"%.2f\", $voltage_uv / 1000000}")

    if [ -f "$BAT/energy_now" ]; then
        energy_uwh=$(cat "$BAT/energy_now")
        energy=$(awk "BEGIN {printf \"%.2f\", $energy_uwh / 1000000}")
    elif [ -f "$BAT/charge_now" ]; then
        charge_uah=$(cat "$BAT/charge_now")
        energy=$(awk "BEGIN {printf \"%.2f\", ($charge_uah / 1000000) * ($voltage_uv / 1000000)}")
    else
        energy="N/A"
    fi

    cpu_pct=$(get_cpu_usage)
    read -r ram_gb ram_pct <<< "$(free -m | awk '/Mem:/ {printf "%.2f %.1f", $3/1024, ($3/$2)*100}')"
    top_proc=$(ps -eo comm --sort=-%cpu --no-headers | head -n 1)

    echo "[$timestamp] $status: ${capacity}% | ${voltage}V | ${energy}Wh | CPU: ${cpu_pct}% | RAM: ${ram_gb}GB (${ram_pct}%) | Top: ${top_proc}"
    echo "$timestamp,$status,$capacity,$voltage,$energy,$cpu_pct,$ram_gb,$ram_pct,$top_proc" >> "$LOGFILE"

    sleep 149
done
