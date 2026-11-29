#!/bin/bash
# hw - used machine inspection kit for macOS (full) and Linux (basic facts only).
# Run from the USB stick:  bash /Volumes/HW/go.sh        (Linux: bash /media/$USER/HW/go.sh)
#   or over the internet:  bash <(curl -sL https://raw.githubusercontent.com/NPasha1729/hw/main/go.sh)  (facts only: no tools)
# bash 3.2 compatible (macOS default). Prompts read from /dev/tty.
# STATUS: tested on GitHub macOS VMs (Apple silicon + Intel) and Ubuntu on every push; not yet on a physical Mac.
# Automation: HW_AUTO=1 (no prompts), HW_TESTS=disk,render,llm,cpu,gpu, HW_QUICK=1 (short stress), HW_OUT=<dir>.

KIT_VERSION="1.1.0"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd)"
OS="$(uname -s)"
ARCH="$(uname -m)"
NOW="$(date +%Y%m%d-%H%M)"
TTY=/dev/tty
# /dev/tty can exist but fail to open (no terminal, e.g. piped or automated): then use the defaults
{ : < /dev/tty; } 2>/dev/null || TTY=/dev/null
AUTO="${HW_AUTO:-0}"
CPU_SECS=300; GPU_SECS=420
[ "${HW_QUICK:-0}" = "1" ] && { CPU_SECS=30; GPU_SECS=40; }

ask() { # ask "prompt" default
  local a=""
  if [ -n "${HW_ANSWERS_FILE:-}" ]; then   # test hook: one answer per line, consumed in order
    a="$(head -1 "$HW_ANSWERS_FILE" 2>/dev/null)"; tail -n +2 "$HW_ANSWERS_FILE" > "$HW_ANSWERS_FILE.n" 2>/dev/null; mv "$HW_ANSWERS_FILE.n" "$HW_ANSWERS_FILE"
    printf "%s [%s]: %s
" "$1" "$2" "$a" >&2; [ -z "$a" ] && a="$2"; echo "$a"; return
  fi
  if [ "$AUTO" = "1" ] || [ "$TTY" = "/dev/null" ]; then echo "$2"; return; fi
  printf "%s [%s]: " "$1" "$2" >&2   # prompt to the screen, never into the answer
  read -r a < "$TTY" || a=""
  [ -z "$a" ] && a="$2"
  echo "$a"
}
clean() { printf "%s" "$1" | tr -cd '\40-\176' | cut -c1-160; }
say() { printf "%s\n" "$*" >&2; }
now_s() { perl -MTime::HiRes=time -e 'printf "%.2f", time' 2>/dev/null || date +%s; }
calc() { awk "BEGIN { printf \"%s\", $1 }"; }          # calc '3/4*100'
rnd() { awk -v x="$1" -v d="${2:-1}" 'BEGIN { printf "%.*f", d, x }'; }
median3() { printf "%s\n" "$@" | sort -n | awk '{a[NR]=$1} END {print a[int((NR+1)/2)]}'; }

# ---------------------------------------------------------------- state, heartbeat, crash detection
if [ "$OS" = "Darwin" ]; then STATE="$HOME/Library/Caches/hw-kit"; else STATE="${XDG_CACHE_HOME:-$HOME/.cache}/hw-kit"; fi
mkdir -p "$STATE" 2>/dev/null || STATE="/tmp/hw-kit-$USER"; mkdir -p "$STATE"
RUN="$STATE/run"
boot_id() { if [ "$OS" = "Darwin" ]; then sysctl -n kern.boottime 2>/dev/null | sed -n 's/.*sec = \([0-9]*\).*/\1/p'; else cat /proc/sys/kernel/random/boot_id 2>/dev/null; fi; }
power_src() {
  if [ "$OS" = "Darwin" ]; then case "$(pmset -g batt 2>/dev/null | head -1)" in *"AC Power"*) echo "on AC";; *Battery*) echo "on battery";; *) echo "unknown";; esac
  else for f in /sys/class/power_supply/A*/online; do [ -f "$f" ] && { [ "$(cat "$f")" = "1" ] && echo "on AC" || echo "on battery"; return; }; done; echo "unknown"; fi
}
heartbeat() { printf "test=%s\nboot=%s\nac=%s\nat=%s\n" "$1" "$(boot_id)" "$(power_src)" "$(date '+%Y-%m-%d %H:%M')" > "$STATE/heartbeat" 2>/dev/null; }
PREV=""
if [ -f "$STATE/heartbeat" ]; then
  HB_T="$(sed -n 's/^test=//p' "$STATE/heartbeat")"; HB_B="$(sed -n 's/^boot=//p' "$STATE/heartbeat")"
  HB_A="$(sed -n 's/^ac=//p' "$STATE/heartbeat")"; HB_AT="$(sed -n 's/^at=//p' "$STATE/heartbeat")"
  if [ -n "$HB_T" ] && [ "$HB_T" != "done" ]; then
    if [ -n "$HB_B" ] && [ "$HB_B" != "$(boot_id)" ]; then
      if [ "$HB_A" = "on battery" ]; then PREV="AMBER|Last run, this Mac switched off during the $HB_T test while ON BATTERY ($HB_AT): the battery may have run out"
      else PREV="RED|Last run, this Mac crashed or shut down during the $HB_T test ($HB_AT, on AC): heat or hardware fault"; fi
    else PREV="INFO|Last run stopped during the $HB_T test (window closed, no restart)"; fi
  fi
  rm -f "$STATE/heartbeat"
fi
pkill -f "$RUN/" 2>/dev/null; rm -f "$STATE/disktest.bin" "$STATE/chunk.bin" 2>/dev/null   # leftovers from a killed run
CAF=""
cleanup() { [ -n "$CAF" ] && kill "$CAF" 2>/dev/null; pkill -f "$RUN/" 2>/dev/null; rm -f "$STATE/disktest.bin" "$STATE/chunk.bin" 2>/dev/null; }
trap cleanup EXIT
trap 'cleanup; exit 130' INT TERM

say ""
say "=============================================="
say "  hw - used machine inspection kit v$KIT_VERSION ($OS)"
say "=============================================="
say "Nothing is uploaded. Step 1 only READS this machine and saves a report."
case "$PREV" in RED*|AMBER*) say "WARNING: ${PREV#*|}";; INFO*) say "Note: ${PREV#*|}";; esac
say ""

say "INTAKE - type what the seller claims (Enter = skip)."
LABEL="$(ask '  Shop / stall name' unnamed)"
PRICE="$(ask '  Asking price (INR)' '')"
C_MODEL="$(ask '  Model the seller claims' '')"
C_CHIP="$(ask '  CPU / chip claimed (e.g. M1 Pro, i7-11800H)' '')"
C_RAM="$(ask '  RAM GB claimed' '')"
C_SSD="$(ask '  Storage GB claimed' '')"
C_AGE="$(ask '  Age in years claimed' '')"

OUTBASE="${HW_OUT:-}"
if [ -z "$OUTBASE" ]; then
  if [ -n "$HERE" ] && [ -w "$HERE" ] && [ -d "$HERE/lib" ]; then OUTBASE="$HERE/reports"; else OUTBASE="$HOME/Desktop/hw-reports"; fi
fi

FLAGS=""
flag() { FLAGS="$FLAGS
- [$1] $2"; }
case "$PREV" in RED*|AMBER*) flag "${PREV%%|*}" "${PREV#*|}";; esac

# ---------------------------------------------------------------- tools on the stick (never downloaded)
ASSETS="$HERE/assets"
SUF=arm64; [ "$ARCH" = "x86_64" ] && SUF=x64
FF_SRC="$ASSETS/mac/ffmpeg-$SUF/ffmpeg"
LLAMA_DIR="$ASSETS/mac/llama-$SUF"
SMART_SRC="$ASSETS/mac/smartctl/smartctl"
MODEL_FILE="$ASSETS/model/qwen2.5-0.5b-q4km.gguf"
verify_asset() { # verify_asset <path under assets/> ; 0 = matches MANIFEST.txt (or no manifest), 1 = altered
  local rel want got
  [ -f "$ASSETS/MANIFEST.txt" ] || return 0
  rel="${1#$ASSETS/}"
  want="$(awk -v r="$rel" '$2 == r {print $1}' "$ASSETS/MANIFEST.txt")"
  [ -z "$want" ] && return 0
  got="$(shasum -a 256 "$1" 2>/dev/null | awk '{print $1}')"
  [ "$want" = "$got" ]
}
prep_tool() { # copy a tool (and its folder) to $RUN, clear quarantine, ad-hoc sign; prints the runnable path
  local src="$1" dir dst
  [ -n "$src" ] && [ -f "$src" ] || return 1
  if ! verify_asset "$src"; then say "    $(basename "$src") on the stick does not match its checksum (altered). Not running it."; return 1; fi
  dir="$RUN/$(basename "$(dirname "$src")")"; mkdir -p "$dir"
  cp -R "$(dirname "$src")/." "$dir/" 2>/dev/null || return 1
  dst="$dir/$(basename "$src")"
  chmod +x "$dst" 2>/dev/null
  if [ "$OS" = "Darwin" ]; then
    xattr -dr com.apple.quarantine "$dir" 2>/dev/null
    codesign -s - --force "$dst" 2>/dev/null
    for f in "$dir"/*.dylib; do [ -f "$f" ] && codesign -s - --force "$f" 2>/dev/null; done
  fi
  echo "$dst"
}

# ---------------------------------------------------------------- PHASE A facts
if [ "$OS" = "Darwin" ]; then
  HW="$(system_profiler SPHardwareDataType 2>/dev/null)"
  pick() { printf "%s\n" "$HW" | awk -F': ' -v k="$1" '$0 ~ k {print $2; exit}'; }
  MODEL="$(clean "$(pick 'Model Name')")"
  MODEL_ID="$(clean "$(pick 'Model Identifier')")"
  CHIP="$(clean "$(pick 'Chip')")"; [ -z "$CHIP" ] && CHIP="$(clean "$(pick 'Processor Name')")"
  case "$CHIP" in ""|Unknown*) CHIP="$(clean "$(sysctl -n machdep.cpu.brand_string 2>/dev/null)")";; esac
  CORES="$(clean "$(pick 'Total Number of Cores')")"
  RAM="$(clean "$(pick 'Memory')")"
  SERIAL="$(clean "$(pick 'Serial Number')")"
  ALOCK="$(clean "$(pick 'Activation Lock Status')")"
  POWER="$(system_profiler SPPowerDataType 2>/dev/null)"
  CYCLES="$(printf "%s\n" "$POWER" | awk -F': ' '/Cycle Count/ {print $2; exit}')"
  CONDITION="$(printf "%s\n" "$POWER" | awk -F': ' '/Condition/ {print $2; exit}')"
  MAXCAP="$(printf "%s\n" "$POWER" | awk -F': ' '/Maximum Capacity/ {print $2; exit}')"
  D0="$(diskutil info disk0 2>/dev/null)"
  dpick() { printf "%s\n" "$D0" | awk -F': *' -v k="$1" '$1 ~ k {print $2; exit}'; }
  NVME="$(clean "$(dpick 'Device / Media Name'), $(dpick 'Disk Size' | sed 's/ *(.*//'), SMART $(dpick 'SMART Status')")"
  MDM="$(profiles status -type enrollment 2>/dev/null | tr '\n' ' ')"
  OSVER="$(sw_vers -productVersion 2>/dev/null)"
  GPU="$(system_profiler SPDisplaysDataType 2>/dev/null | awk -F': ' '/Chipset Model|Total Number of Cores|VRAM/ {printf "%s; ", $0}')"
  USERS="$(dscl . list /Users 2>/dev/null | grep -v '^_' | grep -vE '^(daemon|nobody|root|Guest)$' | wc -l | tr -d ' ')"
  FMW_PW="$(clean "$(firmwarepasswd -check 2>/dev/null)")"; [ -z "$FMW_PW" ] && FMW_PW="n/a (Apple silicon has no firmware password; Activation Lock covers it)"
  case "$ALOCK" in *Enabled*) flag RED "Activation Lock is ENABLED: the seller must sign out of iCloud/Find My in front of you";; esac
  case "$MDM" in *"MDM enrollment: Yes"*|*"Enrolled via DEP: Yes"*) flag RED "Mac is enrolled in company device management (MDM/DEP)";; esac
  case "$FMW_PW" in *"Enabled: Yes"*) flag AMBER "Firmware password is set: the seller must remove it in front of you";; esac
  case "$CONDITION" in *Service*|*Replace*) flag AMBER "Battery condition: $CONDITION";; esac
  if [ -n "$CYCLES" ] && [ "$CYCLES" -gt 800 ] 2>/dev/null; then flag AMBER "Battery has $CYCLES cycles (Apple rates ~1000)"; fi
  [ "$USERS" -gt 2 ] 2>/dev/null && flag AMBER "$USERS user accounts on this Mac"
  case "$CHIP" in *Intel*) flag AMBER "Intel Mac: near the end of macOS support, weak for local AI";; esac
  if [ -n "$C_CHIP" ] && ! printf "%s" "$CHIP" | grep -qi "$(printf "%s" "$C_CHIP" | sed 's/[^A-Za-z0-9 ]//g')"; then flag RED "Chip is '$CHIP', not '$C_CHIP'"; fi
  TESTS_OK=1
else
  MODEL="$(clean "$(cat /sys/class/dmi/id/product_name 2>/dev/null)")"
  MODEL_ID="$(clean "$(cat /sys/class/dmi/id/sys_vendor 2>/dev/null)")"
  CHIP="$(clean "$(awk -F': ' '/model name/ {print $2; exit}' /proc/cpuinfo 2>/dev/null)")"
  CORES="$(nproc 2>/dev/null)"
  RAM="$(awk '/MemTotal/ {printf "%.0f GB", $2/1048576}' /proc/meminfo 2>/dev/null)"
  SERIAL="$(clean "$(cat /sys/class/dmi/id/product_serial 2>/dev/null)")"; [ -z "$SERIAL" ] && SERIAL="UNKNOWN(needs root)"
  ALOCK="n/a"; MDM="n/a"; FMW_PW="n/a"
  BAT="$(ls -d /sys/class/power_supply/BAT* 2>/dev/null | head -1)"
  if [ -n "$BAT" ]; then
    CYCLES="$(cat "$BAT/cycle_count" 2>/dev/null)"
    F="$(cat "$BAT/energy_full" 2>/dev/null || cat "$BAT/charge_full" 2>/dev/null)"
    D="$(cat "$BAT/energy_full_design" 2>/dev/null || cat "$BAT/charge_full_design" 2>/dev/null)"
    if [ -n "$F" ] && [ -n "$D" ] && [ "$D" -gt 0 ] 2>/dev/null; then MAXCAP="$((100 * F / D))%"; fi
  fi
  NVME="$(lsblk -d -o NAME,MODEL,SIZE,ROTA 2>/dev/null | tr '\n' ';')"
  OSVER="$(. /etc/os-release 2>/dev/null; echo "$PRETTY_NAME")"
  GPU="$(lspci 2>/dev/null | grep -iE 'vga|3d|display' | tr '\n' ';')"
  USERS="$(awk -F: '$3>=1000 && $3<60000' /etc/passwd 2>/dev/null | wc -l | tr -d ' ')"
  TESTS_OK=0
fi
MAXNUM="$(printf "%s" "$MAXCAP" | tr -cd '0-9')"
if [ -n "$MAXNUM" ]; then
  if [ "$MAXNUM" -lt 60 ]; then flag RED "Battery holds $MAXCAP of original capacity"; elif [ "$MAXNUM" -lt 80 ]; then flag AMBER "Battery holds $MAXCAP of original capacity"; fi
fi
RAMNUM="$(printf "%s" "$RAM" | tr -cd '0-9')"
if [ -n "$C_RAM" ] && [ -n "$RAMNUM" ] && [ "$RAMNUM" != "$C_RAM" ]; then flag RED "RAM is $RAM, not $C_RAM GB"; fi
REF_RENDER="$(awk -F'[:,]' '/"render_secs"/ {gsub(/ /,"",$2); print $2}' "$HERE/reference/reference.json" 2>/dev/null)"
REF_LLM="$(awk -F'[:,]' '/"llm_tg"/ {gsub(/ /,"",$2); print $2}' "$HERE/reference/reference.json" 2>/dev/null)"

# ---------------------------------------------------------------- PLAN (Mac): decide everything now, then run without stopping
T_DISK="not run"; T_RENDER="not run"; T_LLM="not run"; T_CPU="not run"; T_GPU="not run"; MANUAL=""; WEAR="not read"
SEL=""; DO_MANUAL=0
if [ "$TESTS_OK" = "1" ] && [ ! -f "$FF_SRC" ] && [ ! -d "$LLAMA_DIR" ]; then
  say "Load tests need the tools on the USB stick (assets/mac). Running the facts only."; TESTS_OK=0
fi
if [ "$TESTS_OK" = "1" ]; then
  CPU_MIN=$(( (CPU_SECS + 59) / 60 )); GPU_MIN=$(( (GPU_SECS + 59) / 60 ))
  if [ "$AUTO" = "1" ]; then
    SEL="$(printf "%s" "${HW_TESTS:-}" | tr ',' ' ')"
  else
    say ""
    say "=============================================="
    say "  THE PLAN - read this once, then press Start"
    say "=============================================="
    say "  Step 1 - read the Mac (about 1 min, read-only, cannot break anything)."
    say "           After Start, the Mac asks for the admin password ONCE (for disk wear). Enter = skip."
    say "           The report is SAVED before any test runs, and again after every test."
    say "  Step 2 - load tests, one after another, without stopping:"
    say "    1. Disk speed          1-2 min   writes and reads a 4 GB temp file, then deletes it. Crash risk: very low"
    say "    2. Render benchmark    1-3 min   encodes a 20 s 1080p video (x264), probes the hardware encoder. Crash risk: low"
    say "    3. Local AI benchmark  1-3 min   small AI model on the GPU (Metal) and CPU. Crash risk: low"
    say "    4. CPU stress          $CPU_MIN-$((CPU_MIN + 1)) min   all cores at 100%, watching for heat slow-down. Crash risk: medium"
    say "    5. GPU stress          $GPU_MIN-$((GPU_MIN + 1)) min   AI model non-stop on the GPU, watching for slow-down (always last). Crash risk: HIGHEST"
    say "  Step 3 - manual checks at the end (screen, keyboard, ports, Find My): you answer y/n."
    say ""
    say "  Before you start:"
    say "   - Nothing is installed or uploaded. Temp files are deleted after each test."
    say "   - Plug in the charger and keep the lid open. Do not use the Mac during the tests."
    say "   - The Mac is kept awake during the tests (nothing is changed in its settings)."
    say "   - Tests 4 and 5 run it hot. A healthy Mac is fine; a weak one may switch off: that is a finding,"
    say "     not damage. Run the kit again afterwards and it reports the crash."
    say "   - To stop early: press Ctrl+C or close the Terminal window."
    say ""
    while :; do
      A="$(ask '  Which tests? Enter = all 5 | numbers = only those (e.g. 1,2,3) | 0 = no load tests' '')"
      if [ -z "$A" ]; then SEL="disk render llm cpu gpu"; break; fi
      if [ "$A" = "0" ]; then SEL=""; break; fi
      SEL=""
      for n in $(printf "%s" "$A" | tr ',;' '  '); do
        case "$n" in 1) SEL="$SEL disk";; 2) SEL="$SEL render";; 3) SEL="$SEL llm";; 4) SEL="$SEL cpu";; 5) SEL="$SEL gpu";; esac
      done
      [ -n "$SEL" ] && break
      say "  Type Enter, 0, or numbers from 1 to 5."
    done
    [ "$(ask '  Manual checks at the end? (y/n)' y)" != "n" ] && DO_MANUAL=1
    LO=2; HI=4
    for t in $SEL; do case $t in disk) LO=$((LO+1)); HI=$((HI+2));; render|llm) LO=$((LO+1)); HI=$((HI+3));; cpu) LO=$((LO+CPU_MIN)); HI=$((HI+CPU_MIN+1));; gpu) LO=$((LO+GPU_MIN)); HI=$((HI+GPU_MIN+1));; esac; done
    say ""
    say "  You chose: tests [${SEL:- none}], manual checks: $([ $DO_MANUAL = 1 ] && echo yes || echo no). Downloads: none."
    say "  Time: about $LO-$HI min$([ $DO_MANUAL = 1 ] && echo ', then the manual checks'). Expected finish: around $(date -v+${HI}M +%H:%M 2>/dev/null || date -d "+$HI min" +%H:%M 2>/dev/null)."
    [ "$(ask '  Start? (Enter = yes, n = cancel)' y)" = "n" ] && { say "Cancelled. Nothing was changed."; exit 0; }
  fi
fi

# disk wear (admin): ask once, right after Start
if [ "$OS" = "Darwin" ] && [ -f "$SMART_SRC" ]; then
  SUDO_OK=0
  if sudo -n true 2>/dev/null; then SUDO_OK=1
  elif [ "$AUTO" != "1" ] && [ "$TTY" != "/dev/null" ]; then
    say "  Admin password for the disk-wear check (the seller types it; press Ctrl+C at the prompt = skip only this):"
    sudo -v < "$TTY" 2>/dev/null && SUDO_OK=1
  fi
  if [ "$SUDO_OK" = "1" ] && SC="$(prep_tool "$SMART_SRC")"; then
    SJ="$STATE/smart.json"; sudo -n "$SC" -a -j disk0 > "$SJ" 2>/dev/null
    pv() { local v; v="$(plutil -extract "$1" raw -o - "$SJ" 2>/dev/null)" || return 0; printf "%s" "$v"; }
    PU="$(pv nvme_smart_health_information_log.percentage_used)"; POH="$(pv power_on_time.hours)"
    MERR="$(pv nvme_smart_health_information_log.media_errors)"; TBW="$(pv nvme_smart_health_information_log.data_units_written)"
    PASSED="$(pv smart_status.passed)"
    if [ -n "$PU$POH" ]; then
      [ -n "$TBW" ] && TBW="$(rnd "$(calc "$TBW*512000/1e12")" 1) TB written"
      WEAR="SSD ${PU:-?}% worn, ${POH:-?} power-on hours, ${MERR:-?} media errors, ${TBW:-TB written unknown}, SMART passed: ${PASSED:-?}"
      if [ -n "$PU" ] && [ "$PU" -ge 80 ] 2>/dev/null; then flag RED "SSD is $PU% worn out"; elif [ -n "$PU" ] && [ "$PU" -ge 50 ] 2>/dev/null; then flag AMBER "SSD is $PU% worn"; fi
      [ -n "$MERR" ] && [ "$MERR" -gt 0 ] 2>/dev/null && flag RED "SSD has $MERR media errors"
      [ "$PASSED" = "false" ] && flag RED "SSD self-assessment FAILED"
    else
      SMSG="$(plutil -extract smartctl.messages.0.string raw -o - "$SJ" 2>/dev/null)"
      WEAR="not readable on this disk (no NVMe health data${SMSG:+: $SMSG}); ask the seller for a Disk Utility First Aid screenshot or skip"
    fi
    rm -f "$SJ"
  elif [ "$SUDO_OK" != "1" ]; then WEAR="not read (admin password skipped)"; flag INCOMPLETE "Disk wear not read: the admin password was skipped"; fi
fi

# ---------------------------------------------------------------- report
VERDICT="GREEN"
S4="$(printf "%s" "$SERIAL" | tail -c 4)"; case "$SERIAL" in UNKNOWN*|"") S4="UNKNOWN";; esac
M4="$MODEL"; [ -z "$M4" ] && M4="UNKNOWN"
SAFE="$(printf "%s-%s" "$M4" "$S4" | tr -c 'A-Za-z0-9' '-' | cut -c1-40)"
DIR="$OUTBASE/hw-$SAFE-$NOW"
mkdir -p "$DIR" 2>/dev/null || { DIR="$HOME/Desktop/hw-reports/hw-$SAFE-$NOW"; mkdir -p "$DIR" 2>/dev/null || { DIR="/tmp/hw-$SAFE-$NOW"; mkdir -p "$DIR"; }; }
R="$DIR/REPORT.md"
write_report() {
  VERDICT="GREEN"
  case "$FLAGS" in *"[AMBER]"*) VERDICT="AMBER";; esac
  case "$FLAGS" in *"[INCOMPLETE]"*) VERDICT="INCOMPLETE";; esac
  case "$FLAGS" in *"[RED]"*) VERDICT="RED";; esac
  case "$SERIAL" in UNKNOWN*|"") [ "$VERDICT" = "GREEN" ] && VERDICT="INCOMPLETE";; esac
  {
    echo "# hw inspection report ($OS)"
    echo ""
    echo "Machine: $MODEL ($MODEL_ID) | label: $LABEL | asking price: $PRICE | kit v$KIT_VERSION | $(date)"
    echo ""
    echo "## Stall summary"
    echo ""
    echo "**VERDICT: $VERDICT**"
    echo "$FLAGS"
    [ -z "$FLAGS" ] && echo "- no red or amber findings"
    echo ""
    echo "Stall rule if you cannot reach Claude: RED = walk. AMBER/INCOMPLETE = ask for a written 3-day return window, else walk. GREEN = negotiate."
    echo ""
    echo "## Claims vs facts"
    echo ""
    echo "| What | Seller said | Measured |"
    echo "|---|---|---|"
    echo "| Model | $C_MODEL | $MODEL ($MODEL_ID) |"
    echo "| Chip | $C_CHIP | $CHIP ($CORES cores) |"
    echo "| RAM | $C_RAM GB | $RAM |"
    echo "| Storage | $C_SSD GB | $NVME |"
    echo "| Age | $C_AGE years | look up the model identifier's release year |"
    echo ""
    echo "## Load tests (Phase B)"
    echo ""
    echo "- disk : $T_DISK"
    echo "- render : $T_RENDER"
    echo "- llm : $T_LLM"
    echo "- cpu : $T_CPU"
    echo "- gpu : $T_GPU"
    echo ""
    echo "## Manual checks (Phase C)"
    echo ""
    if [ -n "$MANUAL" ]; then printf "%s\n" "$MANUAL"; else echo "- not done"; fi
    echo ""
    echo "## Key facts"
    echo ""
    echo "- Serial: $SERIAL (check it on checkcoverage.apple.com / the maker's site; compare with the sticker)"
    echo "- OS: $OSVER"
    echo "- GPU: $GPU"
    echo "- Activation Lock: $ALOCK"
    echo "- MDM: $MDM"
    echo "- Firmware password: $FMW_PW"
    echo "- Battery: cycles $CYCLES, condition $CONDITION, max capacity $MAXCAP"
    echo "- Disk wear: $WEAR"
    echo "- User accounts: $USERS"
    echo "- Power during tests: $(power_src)"
    echo ""
    echo "## Instructions for Claude"
    echo ""
    [ -f "$HERE/PROMPT.md" ] && cat "$HERE/PROMPT.md"
  } > "$R" 2>/dev/null || say "  WARNING: could not save the report to $R"
}
write_report
say ""
say "Report saved: $R"
say "  VERDICT so far: $VERDICT"
printf "%s\n" "$FLAGS" >&2

# ---------------------------------------------------------------- PHASE B tests (no questions)
test_disk() {
  local free t0 t1 w r mode i
  free="$(df -k "$STATE" | awk 'NR==2 {print int($4/1048576)}')"
  [ "${free:-0}" -lt 6 ] && { T_DISK="skipped: only ${free} GB free (needs 6)"; return; }
  head -c 67108864 /dev/urandom > "$STATE/chunk.bin" 2>/dev/null || { T_DISK="error: cannot write a temp file"; return; }
  t0="$(now_s)"; i=0; while [ $i -lt 64 ]; do cat "$STATE/chunk.bin" >> "$STATE/disktest.bin" || break; i=$((i+1)); done; sync; t1="$(now_s)"
  w="$(rnd "$(calc "4096/($t1-$t0)")" 0)"
  mode="uncached"; if [ "$OS" = "Darwin" ] && sudo -n purge 2>/dev/null; then :; else mode="may be cached (no admin)"; fi
  t0="$(now_s)"; cat "$STATE/disktest.bin" > /dev/null; t1="$(now_s)"
  r="$(rnd "$(calc "4096/($t1-$t0)")" 0)"
  rm -f "$STATE/disktest.bin" "$STATE/chunk.bin"
  T_DISK="done - burst write $w MB/s, read $r MB/s ($mode, 4 GB)"
  [ "$w" -lt 150 ] 2>/dev/null && flag AMBER "Disk writes only $w MB/s (failing or very old SSD?)"
}
FF=""
enc() { local a b; a="$(now_s)"; "$FF" -hide_banner -nostats -loglevel error -f lavfi -i testsrc2=s=1920x1080:r=30 -t "$1" -c:v libx264 -preset medium -crf 20 -f null - 2>/dev/null || return 1; b="$(now_s)"; calc "$b-$a"; }
test_render() {
  local s s2 s3 fps ratio vt
  FF="$(prep_tool "$FF_SRC")" || { T_RENDER="skipped: ffmpeg not on the stick (assets/mac)"; FF=""; return; }
  s="$(enc 20)" || { T_RENDER="error: ffmpeg failed to run (Gatekeeper or a damaged file)"; flag INCOMPLETE "Render test could not run ffmpeg"; return; }
  if [ "$(calc "($s<10)?1:0")" = "1" ]; then s2="$(enc 20)"; s3="$(enc 20)"; s="$(median3 "$s" "${s2:-$s}" "${s3:-$s}")"; fi
  fps="$(rnd "$(calc "600/$s")" 1)"; s="$(rnd "$s" 1)"
  vt="none"; "$FF" -hide_banner -nostats -loglevel error -f lavfi -i testsrc2=s=1920x1080:r=30 -t 2 -c:v h264_videotoolbox -f null - 2>/dev/null && vt="ok"
  T_RENDER="done - x264 1080p: $s s for 600 frames ($fps fps)"
  if [ -n "$REF_RENDER" ]; then ratio="$(rnd "$(calc "$REF_RENDER/$s")" 2)"; T_RENDER="$T_RENDER, ${ratio}x the reference"
    if [ "$(calc "($ratio<0.6)?1:0")" = "1" ]; then flag RED "Renders at ${ratio}x the reference machine"; elif [ "$(calc "($ratio<0.9)?1:0")" = "1" ]; then flag AMBER "Renders at ${ratio}x the reference machine"; fi
  else T_RENDER="$T_RENDER (no reference)"; fi
  T_RENDER="$T_RENDER; hardware encoder (VideoToolbox): $vt"
}
LB=""
bench_csv() { # bench_csv <ngl> <args...>: prints "pp tg backend"; on failure the last error line is in $STATE/llama.err
  local ngl="$1"; shift
  "$LB" -m "$MODEL_FILE" -ngl "$ngl" "$@" -o json 2>"$STATE/llama.err" | perl -MJSON::PP -0777 -ne '
    my $a = eval { decode_json($_) } or exit 1; my ($pp, $tg, $be);
    for my $r (@$a) { $pp = $r->{avg_ts} if $r->{n_prompt} > 0; $tg = $r->{avg_ts} if $r->{n_gen} > 0; $be = $r->{backends} }
    exit 1 unless defined $pp or defined $tg;
    printf "%s %s %s", $pp // "-", $tg // "-", ($be || "none")'
}
llama_err() { grep -v '^\s*$' "$STATE/llama.err" 2>/dev/null | tail -1 | tr -cd ' -~' | cut -c1-120; }
test_llm() {
  local g c pp tg be
  [ -f "$MODEL_FILE" ] || { T_LLM="skipped: model not on the stick"; return; }
  LB="$(prep_tool "$(find "$LLAMA_DIR" -name llama-bench -type f 2>/dev/null | head -1)")" || { T_LLM="skipped: llama-bench not on the stick"; LB=""; return; }
  g="$(bench_csv 99 -p 256 -n 64 -r 2)" || { T_LLM="error: llama-bench failed: $(llama_err)"; flag INCOMPLETE "Local AI test could not run"; return; }
  c="$(bench_csv 0 -p 256 -n 64 -r 2)"
  set -- $g; pp="$1"; tg="$2"; be="$3"; [ "$pp" != "-" ] && pp="$(rnd "$pp" 1)"; [ "$tg" != "-" ] && tg="$(rnd "$tg" 1)"
  T_LLM="done - GPU ($be): $tg tok/s generate, $pp tok/s prompt"
  [ -n "$c" ] && { set -- $c; T_LLM="$T_LLM; CPU: $(rnd "$2" 1) tok/s generate"; }
  [ -n "$REF_LLM" ] && [ "$tg" != "-" ] && T_LLM="$T_LLM; $(rnd "$(calc "$tg/$REF_LLM")" 2)x the reference"
  case "$be" in *MTL*|*Metal*) ;; *) [ "$ARCH" = "arm64" ] && flag INCOMPLETE "Local AI test did not use the GPU (Metal)";; esac
  T_LLM="$T_LLM [0.5B check model; capacity is judged from memory size]"
}
trend() { # trend <file of numbers> -> "early late drop%" from the median of the first and last 3 samples
  awk 'NF {v[++n]=$1} END { if (n<4) { print "- - -"; exit }
    k=(n<6)?2:3; for(i=1;i<=k;i++){e[i]=v[i]; l[i]=v[n-k+i]}
    for(i=1;i<=k;i++)for(j=i+1;j<=k;j++){if(e[j]<e[i]){t=e[i];e[i]=e[j];e[j]=t} if(l[j]<l[i]){t=l[i];l[i]=l[j];l[j]=t}}
    m=int((k+1)/2); d=(e[m]>0)?(100*(e[m]-l[m])/e[m]):0; printf "%.1f %.1f %.0f", e[m], l[m], d }' "$1"
}
test_cpu() {
  local end n s out early late drop lim
  [ -n "$FF" ] || FF="$(prep_tool "$FF_SRC")" || { T_CPU="skipped: ffmpeg not on the stick"; FF=""; return; }
  out="$STATE/cpu.txt"; : > "$out"; end=$(( $(date +%s) + CPU_SECS )); n=0
  while [ "$(date +%s)" -lt "$end" ]; do
    s="$(enc 5)" || break
    echo "$(calc "150/$s")" >> "$out"; n=$((n+1))
    printf "\r  CPU load %4s s / %s s   %s fps   " "$(( CPU_SECS - (end - $(date +%s)) ))" "$CPU_SECS" "$(rnd "$(calc "150/$s")" 1)" >&2
  done; say ""
  set -- $(trend "$out"); early="$1"; late="$2"; drop="$3"; rm -f "$out"
  [ "$early" = "-" ] && { T_CPU="error: too few samples ($n)"; flag INCOMPLETE "CPU stress did not collect enough samples"; return; }
  lim="$(pmset -g therm 2>/dev/null | awk -F'= *' '/CPU_Speed_Limit/ {print $2}')"
  T_CPU="done - all-core x264 load $CPU_SECS s: $early fps at start, $late fps at end ($drop% drop)${lim:+; macOS speed limit $lim%} (over 25% drop = heat throttling)"
  if [ "$drop" -gt 45 ] 2>/dev/null; then flag RED "CPU slows down $drop% under load (heat throttling: fan/paste/dust)"; elif [ "$drop" -gt 25 ] 2>/dev/null; then flag AMBER "CPU slows down $drop% under load (heat: cleaning/repaste)"; fi
}
test_gpu() {
  local end out early late drop n p
  [ "$ARCH" = "arm64" ] || { T_GPU="skipped: Intel Mac (no Metal AI load); the render and CPU tests cover it"; return; }
  [ -n "$LB" ] || LB="$(prep_tool "$(find "$LLAMA_DIR" -name llama-bench -type f 2>/dev/null | head -1)")" || { T_GPU="skipped: llama-bench not on the stick"; LB=""; return; }
  [ -f "$MODEL_FILE" ] || { T_GPU="skipped: model not on the stick"; return; }
  out="$STATE/gpu.txt"; : > "$out"; end=$(( $(date +%s) + GPU_SECS )); n=0
  while [ "$(date +%s)" -lt "$end" ]; do
    p="$(bench_csv 99 -p 512 -n 0 -r 1 | awk '{print $1}')"
    if [ -z "$p" ] || [ "$p" = "-" ]; then break; fi
    echo "$p" >> "$out"; n=$((n+1))
    printf "\r  GPU load %4s s / %s s   %s tok/s   " "$(( GPU_SECS - (end - $(date +%s)) ))" "$GPU_SECS" "$(rnd "$p" 0)" >&2
  done; say ""
  set -- $(trend "$out"); early="$1"; late="$2"; drop="$3"; rm -f "$out"
  [ "$early" = "-" ] && { T_GPU="error: GPU load did not run ($n samples): $(llama_err)"; flag INCOMPLETE "GPU stress could not run"; return; }
  T_GPU="done - Metal AI load $GPU_SECS s: $early tok/s at start, $late at end ($drop% drop) (over 25% drop = heat throttling)"
  if [ "$drop" -gt 45 ] 2>/dev/null; then flag RED "GPU slows down $drop% under load (heat throttling)"; elif [ "$drop" -gt 25 ] 2>/dev/null; then flag AMBER "GPU slows down $drop% under load (heat)"; fi
}

if [ -n "$SEL" ]; then
  say ""
  say "PHASE B - load tests, one after another. The report above is already saved."
  [ "$(power_src)" = "on battery" ] && say "  On battery: plug in the charger now (tests on battery are slower and unfair)."
  if [ "$OS" = "Darwin" ]; then caffeinate -dimsu -w $$ & CAF=$!; fi
  N=0; TOTAL=$(echo $SEL | wc -w | tr -d ' ')
  for t in disk render llm cpu gpu; do       # fixed order: GPU always last
    case " $SEL " in *" $t "*) ;; *) continue;; esac
    N=$((N+1)); say ""; say "  [$N/$TOTAL] $t test..."
    heartbeat "$t"
    "test_$t"
    heartbeat between
    case $t in disk) say "    -> $T_DISK";; render) say "    -> $T_RENDER";; llm) say "    -> $T_LLM";; cpu) say "    -> $T_CPU";; gpu) say "    -> $T_GPU";; esac
    write_report
  done
fi
rm -f "$STATE/heartbeat"

# ---------------------------------------------------------------- PHASE C manual
if [ "$DO_MANUAL" = "1" ]; then
  say ""; say "PHASE C - manual checks. Answer y (OK), n (problem) or s (skip)."
  mq() { # mq <level> <short> <question>
    local a=""; while :; do a="$(ask "  $3 (y/n/s)" s)"; case "$a" in y|n|s) break;; esac; done
    case "$a" in y) MANUAL="$MANUAL
- $2: OK";; n) MANUAL="$MANUAL
- $2: PROBLEM"; flag "$1" "$3: NO";; s) MANUAL="$MANUAL
- $2: skipped";; esac
  }
  mq AMBER screen "Screen: no dead pixels, lines, stains or pressure marks (check on a white and a black page)"
  mq AMBER keyboard "Every key types (open TextEdit and press each one)"
  mq AMBER trackpad "Trackpad: moves, clicks, force-click, two-finger scroll"
  mq AMBER speakers "Speakers: both sides play cleanly at full volume"
  mq AMBER camera "Camera works (open Photo Booth)"
  mq AMBER ports "Every port works (plug your stick or phone into each)"
  mq AMBER charger "Charger is Apple (or the original brand) and the right watts"
  mq RED lid "Lid closes evenly, no bulge under the trackpad (swollen battery)"
  mq AMBER screws "Bottom screws look untouched (no stripped heads)"
  mq RED findmy "System Settings > your name > Find My is OFF (or the seller signed out in front of you)"
  MANUAL="$(printf "%s" "$MANUAL" | sed '/^$/d')"
  STK="$(ask '  Serial number on the box/receipt/bottom case (blank = skip)' '')"
  if [ -n "$STK" ]; then
    if [ "$(printf "%s" "$STK" | tr -d ' ' | tr a-z A-Z)" = "$(printf "%s" "$SERIAL" | tr a-z A-Z)" ]; then MANUAL="$MANUAL
- serial on box/case: MATCH"; else MANUAL="$MANUAL
- serial on box/case: MISMATCH ($STK)"; flag RED "Serial on the box/case ($STK) does not match the Mac ($SERIAL)"; fi
  fi
fi

write_report
say ""
say "=============================================="
say "  VERDICT: $VERDICT"
say "=============================================="
printf "%s\n" "$FLAGS" >&2
say ""
say "Report saved: $R"
say "Send REPORT.md to Claude (copy the reports folder to your phone)."
