#!/usr/bin/env bash
# =============================================================================
#  Full Network Diagnosis Script
#  Dibuat untuk: CachyOS / Arch Linux
#  Cara pakai: sudo bash full-network-diagnosis.sh
# =============================================================================

# --- Warna ---
RED='\033[0;31m'; YELLOW='\033[1;33m'; GREEN='\033[0;32m'
CYAN='\033[0;36m'; BOLD='\033[1m'; RESET='\033[0m'

# --- Config ---
PING_COUNT=30
PING_FAST_COUNT=50
PING_INTERVAL=0.2
MTR_CYCLES=50
OUTPUT_FILE="netdiag_$(date +%Y%m%d_%H%M%S).txt"

# =============================================================================
log()  { echo -e "${BOLD}${CYAN}[INFO]${RESET} $*" | tee -a "$OUTPUT_FILE"; }
warn() { echo -e "${BOLD}${YELLOW}[WARN]${RESET} $*" | tee -a "$OUTPUT_FILE"; }
err()  { echo -e "${BOLD}${RED}[FAIL]${RESET} $*" | tee -a "$OUTPUT_FILE"; }
ok()   { echo -e "${BOLD}${GREEN}[ OK ]${RESET} $*" | tee -a "$OUTPUT_FILE"; }
hdr()  {
  echo "" | tee -a "$OUTPUT_FILE"
  echo -e "${BOLD}${CYAN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" | tee -a "$OUTPUT_FILE"
  echo -e "  $*" | tee -a "$OUTPUT_FILE"
  echo -e "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${RESET}" | tee -a "$OUTPUT_FILE"
}
run() {
  echo -e "\n${YELLOW}>> $*${RESET}" | tee -a "$OUTPUT_FILE"
  eval "$*" 2>&1 | tee -a "$OUTPUT_FILE"
}

# =============================================================================
check_and_install() {
  local pkg="$1" cmd="${2:-$1}"
  if ! command -v "$cmd" &>/dev/null; then
    warn "Tool '$cmd' tidak ditemukan. Mencoba install '$pkg'..."
    if command -v pacman &>/dev/null; then
      sudo pacman -S --noconfirm "$pkg" 2>&1 | tee -a "$OUTPUT_FILE"
    elif command -v yay &>/dev/null; then
      yay -S --noconfirm "$pkg" 2>&1 | tee -a "$OUTPUT_FILE"
    else
      err "Tidak bisa install '$pkg' otomatis. Skip section ini."
      return 1
    fi
  fi
  command -v "$cmd" &>/dev/null
}

# =============================================================================
echo "" | tee "$OUTPUT_FILE"
echo -e "${BOLD}${GREEN}" | tee -a "$OUTPUT_FILE"
echo "╔══════════════════════════════════════════════╗" | tee -a "$OUTPUT_FILE"
echo "║       FULL NETWORK DIAGNOSIS SCRIPT         ║" | tee -a "$OUTPUT_FILE"
echo "║       Output: $OUTPUT_FILE" | tee -a "$OUTPUT_FILE"
echo "╚══════════════════════════════════════════════╝" | tee -a "$OUTPUT_FILE"
echo -e "${RESET}" | tee -a "$OUTPUT_FILE"
echo "Waktu mulai: $(date)" | tee -a "$OUTPUT_FILE"
echo "Hostname   : $(hostname)" | tee -a "$OUTPUT_FILE"
echo "Kernel     : $(uname -r)" | tee -a "$OUTPUT_FILE"

# =============================================================================
hdr "LAYER 0 — DETEKSI INTERFACE & GATEWAY"
# =============================================================================

IFACE=$(ip route | grep default | awk '{print $5}' | head -1)
GATEWAY=$(ip route | grep default | awk '{print $3}' | head -1)

if [[ -z "$IFACE" || -z "$GATEWAY" ]]; then
  err "Tidak ada default route ditemukan! Koneksi tidak aktif."
  exit 1
fi

ok "Interface aktif : $IFACE"
ok "Gateway         : $GATEWAY"

run "ip addr show $IFACE"
run "ip route show"

# Deteksi apakah WiFi atau Ethernet
if [[ -d "/sys/class/net/$IFACE/wireless" ]]; then
  CONN_TYPE="WiFi"
  ok "Tipe koneksi: WiFi"
else
  CONN_TYPE="Ethernet"
  warn "Tipe koneksi: Ethernet (beberapa tes WiFi akan dilewati)"
fi

# =============================================================================
hdr "LAYER 1 — INFO HARDWARE & DRIVER WiFi"
# =============================================================================

run "lspci -k | grep -A 4 -iE 'network|wireless'"
run "lsusb 2>/dev/null | grep -i -E 'wireless|wifi|wlan' || echo 'Tidak ada USB WiFi'"

if [[ "$CONN_TYPE" == "WiFi" ]]; then
  log "Cek driver yang aktif..."
  run "lsmod | grep -E 'mt7921|iwlwifi|ath|rtw|brcm' | head -20"

  log "Cek parameter module driver..."
  DRIVER=$(cat /sys/class/net/$IFACE/device/driver/module/uevent 2>/dev/null | grep DRIVER | cut -d= -f2 || echo "unknown")
  log "Driver: $DRIVER"
  if [[ -d "/sys/module/$DRIVER/parameters" ]]; then
    run "ls /sys/module/$DRIVER/parameters/"
    run "cat /sys/module/$DRIVER/parameters/* 2>/dev/null || true"
  fi

  log "Cek firmware WiFi di dmesg..."
  run "dmesg | grep -iE 'mt7921|wlan|firmware|$IFACE' | tail -30"
fi

# =============================================================================
hdr "LAYER 1.5 — SINYAL & KUALITAS WiFi"
# =============================================================================

if [[ "$CONN_TYPE" == "WiFi" ]]; then
  run "iw dev $IFACE link"
  run "iw dev $IFACE get power_save"

  log "Cek status ASPM PCIe..."
  run "cat /sys/module/pcie_aspm/parameters/policy"

  log "Sampling sinyal 10x real-time (2 detik interval)..."
  for i in $(seq 1 10); do
    SIGNAL=$(iw dev $IFACE link 2>/dev/null | grep signal | awk '{print $2, $3}')
    TXRATE=$(iw dev $IFACE link 2>/dev/null | grep "tx bitrate" | sed 's/.*tx bitrate: //')
    echo "  [Sample $i] Signal: ${SIGNAL:-N/A} | TX Rate: ${TXRATE:-N/A}" | tee -a "$OUTPUT_FILE"
    sleep 2
  done

  log "Scan channel WiFi sekitar (bisa lama)..."
  run "iw dev $IFACE scan 2>/dev/null | grep -E 'SSID|channel|signal|freq' | head -60"
fi

# =============================================================================
hdr "LAYER 2 — PING TEST (Latency & Packet Loss)"
# =============================================================================

log "--- Ping ke Gateway (${GATEWAY}) ---"
run "ping -c $PING_COUNT -v $GATEWAY"

log "--- Ping ke DNS Google (8.8.8.8) ---"
run "ping -c $PING_COUNT 8.8.8.8"

log "--- Ping ke Cloudflare (1.1.1.1) ---"
run "ping -c $PING_COUNT 1.1.1.1"

log "--- Ping cepat ke Gateway (interval ${PING_INTERVAL}s) untuk deteksi bufferbloat ---"
run "ping -c $PING_FAST_COUNT -i $PING_INTERVAL $GATEWAY"

log "--- Ping paket BESAR 1400 bytes ke 8.8.8.8 (simulasi download) ---"
run "ping -c 30 -s 1400 8.8.8.8"

log "--- Ping paket KECIL 64 bytes ke 8.8.8.8 (simulasi request) ---"
run "ping -c 30 -s 64 8.8.8.8"

# =============================================================================
hdr "LAYER 3 — TRACEROUTE & MTR"
# =============================================================================

if check_and_install traceroute traceroute; then
  log "--- Traceroute ke GitHub ---"
  run "traceroute -n github.com"

  log "--- Traceroute ke Arch Mirror ---"
  run "traceroute -n archlinux.org"
else
  warn "traceroute tidak tersedia, skip."
fi

if check_and_install mtr mtr; then
  log "--- MTR ke 8.8.8.8 (${MTR_CYCLES} cycles) ---"
  run "mtr --report --report-cycles $MTR_CYCLES --no-dns 8.8.8.8"

  log "--- MTR ke GitHub (${MTR_CYCLES} cycles) ---"
  run "mtr --report --report-cycles $MTR_CYCLES github.com"

  log "--- MTR ke Arch Mirror (${MTR_CYCLES} cycles) ---"
  run "mtr --report --report-cycles $MTR_CYCLES archlinux.org"
else
  warn "mtr tidak tersedia, skip."
fi

# =============================================================================
hdr "LAYER 4 — DNS RESOLUTION TEST"
# =============================================================================

run "cat /etc/resolv.conf"

if check_and_install bind dig; then
  DNS_TARGETS=("8.8.8.8" "1.1.1.1" "9.9.9.9")
  DOMAINS=("archlinux.org" "github.com" "google.com")
  for dns in "${DNS_TARGETS[@]}"; do
    for domain in "${DOMAINS[@]}"; do
      echo -n "  dig $domain @$dns → " | tee -a "$OUTPUT_FILE"
      dig +stats "$domain" "@$dns" 2>&1 | grep "Query time" | tee -a "$OUTPUT_FILE"
    done
  done

  log "--- DNS default sistem ---"
  run "dig +stats archlinux.org"
else
  warn "dig tidak tersedia. Coba nslookup..."
  if check_and_install bind nslookup; then
    run "nslookup archlinux.org"
    run "nslookup archlinux.org 8.8.8.8"
  fi
fi

# =============================================================================
hdr "LAYER 5 — BANDWIDTH TEST"
# =============================================================================

if check_and_install speedtest-cli speedtest-cli; then
  log "Menjalankan speedtest..."
  run "speedtest-cli --simple"
else
  warn "speedtest-cli tidak tersedia."
  log "Coba download test manual dari server Indonesia..."
  run "curl -o /dev/null --connect-timeout 10 -m 30 -w 'Speed: %{speed_download} bytes/s\nTime: %{time_total}s\n' http://mirror.biznetnetworks.com/archlinux/iso/2024.01.01/archlinux-2024.01.01-x86_64.iso 2>&1 | tail -5"
fi

# =============================================================================
hdr "LAYER 6 — BUFFERBLOAT TEST"
# =============================================================================

log "Bufferbloat detection: ping sambil simulasi load..."
log "Ping baseline dulu (no load)..."
BASE_PING=$(ping -c 10 -q $GATEWAY 2>&1 | grep rtt | awk -F'/' '{print $5}')
log "Baseline avg: ${BASE_PING}ms ke gateway"

log "Cek ARP table (device di jaringan lokal)..."
run "ip neigh show"

# Cek queue discipline
log "Cek network queue discipline (tc)..."
run "tc qdisc show dev $IFACE"

# =============================================================================
hdr "LAYER 7 — SYSTEM RESOURCE CHECK"
# =============================================================================

log "CPU & Load Average..."
run "uptime"
run "cat /proc/cpuinfo | grep 'model name' | head -1"

log "Memory usage..."
run "free -h"

log "Network interface statistics..."
run "ip -s link show $IFACE"

log "Cek apakah ada error/drop di interface..."
RX_ERR=$(cat /sys/class/net/$IFACE/statistics/rx_errors 2>/dev/null)
TX_ERR=$(cat /sys/class/net/$IFACE/statistics/tx_errors 2>/dev/null)
RX_DROP=$(cat /sys/class/net/$IFACE/statistics/rx_dropped 2>/dev/null)
TX_DROP=$(cat /sys/class/net/$IFACE/statistics/tx_dropped 2>/dev/null)
echo "  RX Errors : ${RX_ERR:-0}" | tee -a "$OUTPUT_FILE"
echo "  TX Errors : ${TX_ERR:-0}" | tee -a "$OUTPUT_FILE"
echo "  RX Dropped: ${RX_DROP:-0}" | tee -a "$OUTPUT_FILE"
echo "  TX Dropped: ${TX_DROP:-0}" | tee -a "$OUTPUT_FILE"

if [[ "${RX_ERR:-0}" -gt 0 || "${RX_DROP:-0}" -gt 0 ]]; then
  warn "Ada RX error/drop! Ini bisa indikasi masalah hardware atau driver."
fi

# =============================================================================
hdr "LAYER 8 — INFORMASI ISP & ROUTING"
# =============================================================================

log "Cek hop kedua (kemungkinan modem ISP)..."
SECOND_HOP=$(traceroute -m 3 -n 8.8.8.8 2>/dev/null | awk 'NR==3{print $2}')
if [[ -n "$SECOND_HOP" && "$SECOND_HOP" != "*" ]]; then
  log "Second hop: $SECOND_HOP"
  run "ping -c 10 $SECOND_HOP"
fi

log "Whois ISP info..."
if check_and_install whois whois; then
  run "whois $GATEWAY | grep -iE 'netname|org|country|descr' | head -10"
fi

# =============================================================================
hdr "RINGKASAN AKHIR"
# =============================================================================

echo "" | tee -a "$OUTPUT_FILE"
echo -e "${BOLD}Hasil diagnosis disimpan di: ${GREEN}$OUTPUT_FILE${RESET}" | tee -a "$OUTPUT_FILE"
echo "Waktu selesai: $(date)" | tee -a "$OUTPUT_FILE"
echo "" | tee -a "$OUTPUT_FILE"
echo -e "${YELLOW}Kirim file '$OUTPUT_FILE' untuk analisis lebih lanjut.${RESET}" | tee -a "$OUTPUT_FILE"
