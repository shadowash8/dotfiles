#!/usr/bin/env bash
set -euo pipefail

LOG_DIR="${HOME}/.local/share/battery-logs"
SAVE=0
WEEK_MODE=0
CSV_FILE=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --save)
            SAVE=1
            shift
            ;;
        -w|--week)
            WEEK_MODE=1
            shift
            ;;
        -h|--help)
            echo "Usage: $(basename "$0") [file.csv] [--week|-w] [--save]"
            exit 0
            ;;
        *)
            CSV_FILE="$1"
            shift
            ;;
    esac
done

TMP_FILES=()
cleanup() {
    if [[ ${#TMP_FILES[@]} -gt 0 ]]; then
        rm -f "${TMP_FILES[@]}"
    fi
}
trap cleanup EXIT

render_image() {
    local img="$1"
    if command -v chafa >/dev/null 2>&1; then
        chafa --size=100x26 "$img"
    elif command -v kitten >/dev/null 2>&1; then
        kitten icat --align=left "$img"
    elif command -v kitty >/dev/null 2>&1; then
        kitty +kitten icat --align=left "$img"
    fi
}

if [[ "$WEEK_MODE" -eq 1 ]]; then
    if [[ ! -d "$LOG_DIR" ]]; then
        echo "Log directory not found: $LOG_DIR" >&2
        exit 1
    fi

    cutoff_date="$(date -d '7 days ago' +%Y-%m-%d)"
    cutoff_epoch="$(date -d '7 days ago' +%s)"
    WEEK_FILES=()

    while IFS= read -r f; do
        fname="$(basename "$f")"
        if [[ "$fname" =~ ([0-9]{4}-[0-9]{2}-[0-9]{2}) ]]; then
            fdate="${BASH_REMATCH[1]}"
            if [[ ! "$fdate" < "$cutoff_date" ]]; then
                WEEK_FILES+=("$f")
            fi
        else
            fmtime="$(stat -c %Y "$f")"
            if [[ "$fmtime" -ge "$cutoff_epoch" ]]; then
                WEEK_FILES+=("$f")
            fi
        fi
    done < <(find "$LOG_DIR" -maxdepth 1 -type f -name '*.csv' | sort)

    if [[ ${#WEEK_FILES[@]} -eq 0 ]]; then
        echo "No CSV logs found from the last 7 days in $LOG_DIR" >&2
        exit 1
    fi

    WEEK_DAT="$(mktemp --suffix=.dat)"
    TMP_FILES+=("$WEEK_DAT")

    if [[ "$SAVE" -eq 1 ]]; then
        OUT_PNG="battery_week_$(date +%Y-%m-%d).png"
    else
        OUT_PNG="$(mktemp --suffix=.png)"
        TMP_FILES+=("$OUT_PNG")
    fi

    SUMMARY_OUT="$(awk -F',' -v dat_file="$WEEK_DAT" -v save_flag="$SAVE" -v out_png="$OUT_PNG" '
    function to_epoch(ts,    a, d, t) {
        split(ts, a, " ")
        split(a[1], d, "-")
        split(a[2], t, ":")
        return mktime(d[1] " " d[2] " " d[3] " " t[1] " " t[2] " " t[3])
    }
    function fmt_dur(sec,    h, m) {
        if (sec < 0) sec = 0
        h = int(sec / 3600)
        m = int((sec % 3600) / 60)
        return sprintf("%dh %02dm", h, m)
    }
    function finalize_day(    avg_w, drain_rate, est_str, d_ram_gb, d_ram_pct, d_cpu, top_p, top_n, p) {
        if (d_n == 0) return
        days++
        avg_w = (d_act_sec > 0) ? (d_wh_drain / (d_act_sec / 3600.0)) : 0
        drain_rate = (d_act_sec > 0) ? (d_pct_drain / (d_act_sec / 3600.0)) : 0
        est_str = (drain_rate > 0) ? sprintf("~%s", fmt_dur((100.0 / drain_rate) * 3600)) : "n/a (AC)"
        d_ram_gb = d_sum_ram_gb / d_n
        d_ram_pct = d_sum_ram_pct / d_n
        d_cpu = d_sum_cpu / d_n

        top_p = "-"; top_n = 0
        for (p in d_proc) {
            if (d_proc[p] > top_n) { top_n = d_proc[p]; top_p = p }
        }

        printf "%-12s %-8s %5.1f%%/h (%4.1fW)  %-11s %2dx (+%3d%%)   %4.1fG / %4.1f%%    %4.1f%% / %4.1f%%   %s\n", \
               d_label, fmt_dur(d_act_sec), drain_rate, avg_w, est_str, \
               d_chg_sess, d_pct_chg, d_ram_gb, d_max_ram_pct, d_cpu, d_max_cpu, top_p

        printf "%s %.2f %.2f %.2f\n", d_label, avg_w, d_ram_pct, d_cpu >> dat_file

        w_n += d_n
        w_act_sec += d_act_sec
        w_dis_sec += d_dis_sec
        w_pct_drain += d_pct_drain
        w_wh_drain += d_wh_drain
        w_chg_sess += d_chg_sess
        w_pct_chg += d_pct_chg
        w_wh_chg += d_wh_chg
        w_chg_sec += d_chg_sec
        w_sum_ram_gb += d_sum_ram_gb
        w_sum_ram_pct += d_sum_ram_pct
        w_sum_cpu += d_sum_cpu
    }
    BEGIN {
        printf "\n\033[1m%-12s %-8s %-15s %-11s %-13s %-16s %-15s %s\033[0m\n", \
               "Date", "Active", "Drain Rate", "Est 100->0", "Charged", "Avg/Peak RAM", "Avg/Peak CPU", "Top Proc"
        printf "%s\n", "------------------------------------------------------------------------------------------------------------"
    }
    FNR == 1 {
        if (NR > 1) finalize_day()
        d_n = 0; d_act_sec = 0; d_dis_sec = 0; d_pct_drain = 0; d_wh_drain = 0
        d_chg_sess = 0; d_pct_chg = 0; d_wh_chg = 0; d_chg_sec = 0
        d_sum_ram_gb = 0; d_sum_ram_pct = 0; d_sum_cpu = 0
        d_max_ram_pct = -1; d_max_cpu = -1
        delete d_proc

        d_label = FILENAME
        sub(/^.*\//, "", d_label)
        sub(/^battery_/, "", d_label)
        sub(/\.csv$/, "", d_label)
    }
    /^#/ || $1 == "Timestamp" || NF < 9 { next }
    {
        d_n++
        ts = $1; status = $2; cap = $3 + 0; volt = $4 + 0; wh = $5 + 0
        cpu = $6 + 0; ram_gb = $7 + 0; ram_pct = $8 + 0; proc = $9
        ep = to_epoch(ts)

        if (w_init == 0) {
            w_init = 1
            w_min_v = volt; w_max_v = volt
            w_max_ram_gb = ram_gb; w_max_ram_pct = ram_pct; w_max_ram_ts = ts; w_max_ram_proc = proc
            w_max_cpu = cpu; w_max_cpu_ts = ts; w_max_cpu_proc = proc
        }

        if (d_n == 1) {
            if (status == "Charging") d_chg_sess = 1
        } else {
            dt = ep - prev_ep
            if (status == "Charging" && prev_status != "Charging") d_chg_sess++
            if (prev_status == "Discharging") {
                d_dis_sec += dt
                if (dt <= 900) {
                    d_act_sec += dt
                    if (prev_cap > cap) d_pct_drain += (prev_cap - cap)
                    if (prev_wh > wh) d_wh_drain += (prev_wh - wh)
                }
            } else if (prev_status == "Charging") {
                d_chg_sec += dt
                if (cap > prev_cap) d_pct_chg += (cap - prev_cap)
                if (wh > prev_wh) d_wh_chg += (wh - prev_wh)
            }
        }

        if (volt < w_min_v) w_min_v = volt
        if (volt > w_max_v) w_max_v = volt
        if (ram_pct > d_max_ram_pct) d_max_ram_pct = ram_pct
        if (cpu > d_max_cpu) d_max_cpu = cpu

        if (ram_pct > w_max_ram_pct) {
            w_max_ram_gb = ram_gb; w_max_ram_pct = ram_pct; w_max_ram_ts = ts; w_max_ram_proc = proc
        }
        if (cpu > w_max_cpu) {
            w_max_cpu = cpu; w_max_cpu_ts = ts; w_max_cpu_proc = proc
        }

        d_sum_ram_gb += ram_gb; d_sum_ram_pct += ram_pct; d_sum_cpu += cpu
        d_proc[proc]++
        w_proc[proc]++

        prev_ep = ep; prev_status = status; prev_cap = cap; prev_wh = wh
    }
    END {
        finalize_day()
        if (w_n == 0 || days == 0) {
            print "No valid telemetry rows found in the last 7 days."
            exit 1
        }

        w_avg_w = (w_act_sec > 0) ? (w_wh_drain / (w_act_sec / 3600.0)) : 0
        w_drain_rate = (w_act_sec > 0) ? (w_pct_drain / (w_act_sec / 3600.0)) : 0
        w_est_100 = (w_drain_rate > 0) ? sprintf("~%s", fmt_dur((100.0 / w_drain_rate) * 3600)) : "n/a"

        # Top 3 processes across the week
        top_str = ""
        for (k = 1; k <= 3; k++) {
            best_p = ""; best_n = 0
            for (p in w_proc) {
                if (w_proc[p] > best_n) { best_n = w_proc[p]; best_p = p }
            }
            if (best_p != "") {
                if (k > 1) top_str = top_str ", "
                top_str = top_str sprintf("%s (%.0f%%)", best_p, (best_n * 100.0) / w_n)
                delete w_proc[best_p]
            }
        }

        printf "\n"
        if (save_flag == 1) printf "\033[1mSaved:\033[0m %s\n", out_png
        printf "\033[1mWeekly Window:\033[0m %d day(s) analyzed (%d total samples)\n", days, w_n
        printf "\033[1mAvg Battery:\033[0m   %s/day active (%s total) | Avg Drain: %.1f%%/h (%.1f W) | Est 100->0%%: %s\n", \
               fmt_dur(w_act_sec / days), fmt_dur(w_act_sec), w_drain_rate, w_avg_w, w_est_100
        printf "\033[1mAvg Charging:\033[0m  %.1f time(s)/day | +%.0f%%/day (+%.1f Wh/day, %s/day)\n", \
               w_chg_sess / days, w_pct_chg / days, w_wh_chg / days, fmt_dur(w_chg_sec / days)
        printf "\033[1mAvg RAM:\033[0m       %.2f GB (%.1f%%) | Weekly Peak: %.2f GB (%.1f%%) on %s (%s)\n", \
               w_sum_ram_gb / w_n, w_sum_ram_pct / w_n, w_max_ram_gb, w_max_ram_pct, w_max_ram_ts, w_max_ram_proc
        printf "\033[1mAvg CPU:\033[0m       %.1f%% | Weekly Peak: %.1f%% on %s (%s) | Voltage: %.2fV - %.2fV\n", \
               w_sum_cpu / w_n, w_max_cpu, w_max_cpu_ts, w_max_cpu_proc, w_min_v, w_max_v
        printf "\033[1mTop Procs:\033[0m     %s\n", top_str
    }' "${WEEK_FILES[@]}")"

    gnuplot -e "in_file='${WEEK_DAT}'; out_file='${OUT_PNG}'" - << 'EOF'
set xdata time
set timefmt "%Y-%m-%d"
set format x "%m-%d"
set yrange [0:100]
set y2range [0:30]
set ylabel "RAM / CPU (%)" textcolor rgb "#cccccc"
set y2label "Avg Power (W)" textcolor rgb "#4ade80"
set ytics nomirror textcolor rgb "#cccccc"
set y2tics textcolor rgb "#4ade80"
set title "Last 7 Days Telemetry Averages" textcolor rgb "#e0e0e0"
set grid lc rgb "#333333"
set border lc rgb "#666666"
set xtics textcolor rgb "#cccccc"
set key top right textcolor rgb "#e0e0e0"

set terminal pngcairo size 1200,450 enhanced font "monospace,10" background rgb "#181818"
set output out_file

plot in_file using 1:2 axes x1y2 with linespoints pt 7 ps 1.2 lw 2   lc rgb "#4ade80" title "Avg Power (W)", \
     ""      using 1:3 axes x1y1 with linespoints pt 7 ps 1.2 lw 2   lc rgb "#60a5fa" title "Avg RAM (%)", \
     ""      using 1:4 axes x1y1 with linespoints pt 7 ps 1.1 lw 1.5 lc rgb "#f87171" title "Avg CPU (%)"
EOF

    render_image "$OUT_PNG"
    printf "%s\n" "$SUMMARY_OUT"
    exit 0
fi

# --- Single-log mode ---
if [[ -z "$CSV_FILE" ]]; then
    if [[ ! -d "$LOG_DIR" ]]; then
        echo "Log directory not found: $LOG_DIR" >&2
        exit 1
    fi

    selected=$(find "$LOG_DIR" -maxdepth 1 -type f -name '*.csv' -printf '%T@ %f\n' \
        | sort -rn \
        | cut -d' ' -f2- \
        | fzf --prompt="Battery log > " \
              --height=40% \
              --reverse \
              --border \
              --preview="tail -n 15 '$LOG_DIR/{}'")

    [[ -z "${selected:-}" ]] && exit 0
    CSV_FILE="$LOG_DIR/$selected"
fi

if [[ ! -f "$CSV_FILE" ]]; then
    echo "File not found: $CSV_FILE" >&2
    exit 1
fi

base_name="$(basename "$CSV_FILE")"

if [[ "$SAVE" -eq 1 ]]; then
    OUT_PNG="${base_name%.*}.png"
else
    OUT_PNG="$(mktemp --suffix=.png)"
    TMP_FILES+=("$OUT_PNG")
fi

gnuplot -e "in_file='${CSV_FILE//\'/\'\\\'\'}'; out_file='${OUT_PNG//\'/\'\\\'\'}'; plot_title='${base_name//_/\\_}'" - << 'EOF'
set datafile separator ","
set datafile commentschars "#"
set xdata time
set timefmt "%Y-%m-%d %H:%M:%S"
set format x "%H:%M"
set yrange [0:100]
set ylabel "%"
set title plot_title textcolor rgb "#e0e0e0"
set grid lc rgb "#333333"
set border lc rgb "#666666"
set tics textcolor rgb "#cccccc"
set key top right textcolor rgb "#e0e0e0"

set terminal pngcairo size 1200,480 enhanced font "monospace,10" background rgb "#181818"
set output out_file

plot in_file every ::1 using 1:3 with lines lw 2   lc rgb "#4ade80" title "Battery %", \
     ""      every ::1 using 1:8 with lines lw 2   lc rgb "#60a5fa" title "RAM %", \
     ""      every ::1 using 1:6 with lines lw 1.4 lc rgb "#f87171" title "CPU %"
EOF

render_image "$OUT_PNG"

awk -F',' '
function to_epoch(ts,    a, d, t) {
    split(ts, a, " ")
    split(a[1], d, "-")
    split(a[2], t, ":")
    return mktime(d[1] " " d[2] " " d[3] " " t[1] " " t[2] " " t[3])
}
function fmt_dur(sec,    h, m) {
    if (sec < 0) sec = 0
    h = int(sec / 3600)
    m = int((sec % 3600) / 60)
    return sprintf("%dh %02dm", h, m)
}
/^#/ || $1 == "Timestamp" || NF < 9 { next }
{
    n++
    ts = $1; status = $2; cap = $3 + 0; volt = $4 + 0; wh = $5 + 0
    cpu = $6 + 0; ram_gb = $7 + 0; ram_pct = $8 + 0; proc = $9
    ep = to_epoch(ts)

    if (n == 1) {
        start_ts = ts; start_ep = ep; start_cap = cap
        min_v = volt; max_v = volt
        max_ram_gb = ram_gb; max_ram_pct = ram_pct; max_ram_ts = ts; max_ram_proc = proc
        max_cpu = cpu; max_cpu_ts = ts; max_cpu_proc = proc
        if (status == "Charging") charge_sessions = 1
    } else {
        dt = ep - prev_ep
        if (status == "Charging" && prev_status != "Charging") charge_sessions++
        if (prev_status == "Discharging") {
            discharge_sec += dt
            if (dt <= 900) {
                active_discharge_sec += dt
                if (prev_cap > cap) pct_drained += (prev_cap - cap)
                if (prev_wh > wh) wh_drained += (prev_wh - wh)
            }
        } else if (prev_status == "Charging") {
            charge_sec += dt
            if (cap > prev_cap) pct_charged += (cap - prev_cap)
            if (wh > prev_wh) wh_charged += (wh - prev_wh)
        }
        if (volt < min_v) min_v = volt
        if (volt > max_v) max_v = volt
        if (ram_pct > max_ram_pct) {
            max_ram_gb = ram_gb; max_ram_pct = ram_pct; max_ram_ts = ts; max_ram_proc = proc
        }
        if (cpu > max_cpu) {
            max_cpu = cpu; max_cpu_ts = ts; max_cpu_proc = proc
        }
    }

    sum_ram_gb += ram_gb; sum_ram_pct += ram_pct; sum_cpu += cpu
    proc_cnt[proc]++
    if (proc_cnt[proc] > top_proc_n) {
        top_proc_n = proc_cnt[proc]; top_proc = proc
    }

    end_ts = ts; end_ep = ep; end_cap = cap
    prev_ep = ep; prev_status = status; prev_cap = cap; prev_wh = wh
}
END {
    if (n == 0) { print "No telemetry rows found."; exit 1 }
    split(max_ram_ts, rt, " ")
    split(max_cpu_ts, ct, " ")
    avg_w = (active_discharge_sec > 0) ? (wh_drained / (active_discharge_sec / 3600.0)) : 0
    drain_rate = (active_discharge_sec > 0) ? (pct_drained / (active_discharge_sec / 3600.0)) : 0
    est_100 = (drain_rate > 0) ? sprintf("~%s", fmt_dur((100.0 / drain_rate) * 3600)) : "n/a"

    printf "\n"
    if (save_flag == 1) printf "\033[1mSaved:\033[0m %s\n", out_png
    printf "\033[1mWindow:\033[0m %s -> %s  (Span: %s, %d samples)\n", start_ts, end_ts, fmt_dur(end_ep - start_ep), n
    printf "\033[1mBattery:\033[0m %d%% -> %d%% | Active: %s (Total: %s) | Drained: %d%% (%.1f Wh, %.1f%%/h, %.1f W) | Est 100->0%%: %s\n", \
           start_cap, end_cap, fmt_dur(active_discharge_sec), fmt_dur(discharge_sec), pct_drained, wh_drained, drain_rate, avg_w, est_100
    printf "\033[1mCharging:\033[0m %d time(s) | Gained: +%d%% (+%.1f Wh over %s)\n", \
           charge_sessions, pct_charged, wh_charged, fmt_dur(charge_sec)
    printf "\033[1mPeak RAM:\033[0m %.2f GB (%.1f%%) at %s (%s) | Avg: %.2f GB (%.1f%%)\n", \
           max_ram_gb, max_ram_pct, rt[2], max_ram_proc, sum_ram_gb / n, sum_ram_pct / n
    printf "\033[1mPeak CPU:\033[0m %.1f%% at %s (%s) | Avg: %.1f%% | Voltage: %.2fV - %.2fV | Top Proc: %s (%d/%d)\n", \
           max_cpu, ct[2], max_cpu_proc, sum_cpu / n, min_v, max_v, top_proc, top_proc_n, n
}
' save_flag="$SAVE" out_png="$OUT_PNG" "$CSV_FILE"
