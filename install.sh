#!/usr/bin/env bash
# ==============================================================================
# install.sh - Resolver ISP dengan filter TrustPositif (KOMDIGI)
#
#   Mode rpz (default):
#     - PowerDNS Recursor + zona RPZ: whitelist -> Google SafeSearch -> TrustPositif
#   Mode dnsdist (--mode dnsdist):
#     - dnsdist di port 53 mencocokkan daftar dari file CDB (dibaca dari disk,
#       tidak dimuat ke RAM), lalu meneruskan sisanya ke PowerDNS Recursor
#       di 127.0.0.1:5300 tanpa RPZ. Jauh lebih hemat RAM.
#   - Repo resmi PowerDNS (Recursor seri stabil, default 5.4; dnsdist 2.0)
#   - Updater otomatis tiap 12 jam via /etc/cron.d
#   - Dashboard web bawaan PowerDNS (opsional)
#
# Aman dijalankan ulang. Opsi yang dipakai disimpan di
# /etc/rpz-trustpositif/install.conf dan dipakai lagi pada run berikutnya.
#
# Dukungan: Debian 12/13, Ubuntu 22.04/24.04 (amd64/arm64).
# ==============================================================================
set -Eeuo pipefail
umask 022
export DEBIAN_FRONTEND=noninteractive
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

REPO_RAW="${REPO_RAW:-https://raw.githubusercontent.com/gnetid/powerdns-rpz-trustpositif/main}"
STATE_DIR="/etc/rpz-trustpositif"
INSTALL_CONF="${STATE_DIR}/install.conf"
UPDATER="/usr/local/sbin/rpz-trustpositif-update"
RPZ_DIR="/etc/powerdns/rpz"
REC_CONF="/etc/powerdns/recursor.conf"
CDB_DIR="/var/lib/rpz-trustpositif"
DNSDIST_CONF="/etc/dnsdist/dnsdist.conf"
DNSDIST_TARGETS="/etc/dnsdist/rpz-trustpositif-targets.lua"
CONSOLE_KEY_FILE="${STATE_DIR}/dnsdist-console.key"
BACKEND_PORT=5300

# --- default opsi -------------------------------------------------------------
MODE="rpz"
PDNS_SERIES="54"
DNSDIST_SERIES="20"
ALLOW_FROM="127.0.0.0/8,::1/128,10.0.0.0/8,172.16.0.0/12,192.168.0.0/16,100.64.0.0/10"
LISTEN="0.0.0.0,::"
THREADS=""
DASHBOARD=1
DASHBOARD_PORT=8082
DASHBOARD_ALLOW="127.0.0.0/8,::1/128,10.0.0.0/8,172.16.0.0/12,192.168.0.0/16"
CRON_MINUTE=""
FORCE=0

# Muat opsi dari instalasi sebelumnya (dapat ditimpa argumen baris perintah).
if [[ -f "${INSTALL_CONF}" ]]; then
    # shellcheck source=/dev/null
    . "${INSTALL_CONF}"
fi

if [[ -t 1 ]]; then
    C_OK=$'\033[1;32m'; C_WARN=$'\033[1;33m'; C_ERR=$'\033[1;31m'; C_INFO=$'\033[1;36m'; C_RST=$'\033[0m'
else
    C_OK=''; C_WARN=''; C_ERR=''; C_INFO=''; C_RST=''
fi
info() { printf '%s[INFO]%s %s\n' "${C_INFO}" "${C_RST}" "$*"; }
ok()   { printf '%s[ OK ]%s %s\n' "${C_OK}" "${C_RST}" "$*"; }
warn() { printf '%s[WARN]%s %s\n' "${C_WARN}" "${C_RST}" "$*" >&2; }
die()  { printf '%s[FAIL]%s %s\n' "${C_ERR}" "${C_RST}" "$*" >&2; exit 1; }
trap 'die "Perintah gagal di baris ${LINENO}: ${BASH_COMMAND}"' ERR

usage() {
    cat <<EOF
Penggunaan: install.sh [opsi]

  --mode rpz|dnsdist         rpz     = PowerDNS Recursor + RPZ (default)
                             dnsdist = dnsdist + file CDB di depan Recursor (hemat RAM)
  --allow CIDR,...           Jaringan yang boleh memakai DNS (default: privat + CGNAT)
                             Tambahkan prefix IP publik pelanggan di sini.
  --listen ADDR,...          Alamat listen (default: 0.0.0.0,::)
  --threads N                Jumlah worker thread (default: jumlah CPU, 2..16)
  --dashboard-port PORT      Port dashboard web (default: 8082)
  --dashboard-allow CIDR,... Jaringan yang boleh membuka dashboard (default: privat)
  --no-dashboard             Nonaktifkan dashboard web
  --pdns-series NN           Seri PowerDNS Recursor dari repo resmi (default: 54 = 5.4.x)
  --dnsdist-series NN        Seri dnsdist dari repo resmi (default: 20 = 2.0.x)
  --force                    Lewati pemeriksaan RAM minimum
  -h, --help                 Tampilkan bantuan ini

Contoh:
  bash install.sh --allow 10.0.0.0/8,172.16.0.0/12,192.168.0.0/16,203.0.113.0/24
  bash install.sh --mode dnsdist
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --mode) MODE="$2"; shift 2 ;;
        --allow) ALLOW_FROM="$2"; shift 2 ;;
        --listen) LISTEN="$2"; shift 2 ;;
        --threads) THREADS="$2"; shift 2 ;;
        --dashboard-port) DASHBOARD_PORT="$2"; shift 2 ;;
        --dashboard-allow) DASHBOARD_ALLOW="$2"; shift 2 ;;
        --no-dashboard) DASHBOARD=0; shift ;;
        --pdns-series) PDNS_SERIES="$2"; shift 2 ;;
        --dnsdist-series) DNSDIST_SERIES="$2"; shift 2 ;;
        --force) FORCE=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; die "Opsi tidak dikenal: $1" ;;
    esac
done

[[ "${MODE}" == "rpz" || "${MODE}" == "dnsdist" ]] || die "Mode tidak dikenal: ${MODE} (pilih rpz atau dnsdist)."

# --- pemeriksaan sistem ----------------------------------------------------------
[[ "${EUID}" -eq 0 ]] || die "Jalankan sebagai root (sudo bash install.sh)."
[[ -f /etc/os-release ]] || die "/etc/os-release tidak ditemukan."
# shellcheck source=/dev/null
. /etc/os-release
case "${ID}:${VERSION_CODENAME:-}" in
    debian:bookworm|debian:trixie) REPO_OS="debian" ;;
    ubuntu:jammy|ubuntu:noble)     REPO_OS="ubuntu" ;;
    *) die "OS tidak didukung: ${PRETTY_NAME:-${ID}}. Didukung: Debian 12/13, Ubuntu 22.04/24.04." ;;
esac
CODENAME="${VERSION_CODENAME}"
ok "OS: ${PRETTY_NAME}"

ok "Mode: ${MODE}"
MEM_GB=$(( $(awk '/^MemTotal:/ {print $2}' /proc/meminfo) / 1024 / 1024 ))
if [[ "${MODE}" == "dnsdist" ]]; then
    if [[ "${MEM_GB}" -lt 2 && "${FORCE}" -ne 1 ]]; then
        die "RAM ${MEM_GB} GB terlalu kecil. Mode dnsdist butuh minimal 2 GB. Pakai --force untuk mengabaikan."
    elif [[ "${MEM_GB}" -lt 4 ]]; then
        warn "RAM ${MEM_GB} GB. Disarankan >= 4 GB."
    else
        ok "RAM ${MEM_GB} GB"
    fi
elif [[ "${MEM_GB}" -lt 7 && "${FORCE}" -ne 1 ]]; then
    die "RAM ${MEM_GB} GB terlalu kecil. Daftar TrustPositif penuh butuh ~7 GB (puncak ~14 GB saat reload). Pakai --force untuk mengabaikan."
elif [[ "${MEM_GB}" -lt 15 ]]; then
    warn "RAM ${MEM_GB} GB. Disarankan >= 16 GB (puncak pemakaian saat reload ~14 GB)."
else
    ok "RAM ${MEM_GB} GB"
fi

if [[ -z "${THREADS}" ]]; then
    THREADS="$(nproc)"
    (( THREADS < 2 )) && THREADS=2
    (( THREADS > 16 )) && THREADS=16
fi
[[ -n "${CRON_MINUTE}" ]] || CRON_MINUTE=$(( RANDOM % 60 ))

# --- sumber file repo (lokal bila di-clone, unduh bila via curl | bash) ---------
SRC_DIR=""
if [[ -n "${BASH_SOURCE[0]:-}" && -f "$(dirname -- "${BASH_SOURCE[0]}")/bin/rpz-trustpositif-update" ]]; then
    SRC_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
fi
fetch() {
    local rel="$1" dest="$2"
    if [[ -n "${SRC_DIR}" ]]; then
        cp -- "${SRC_DIR}/${rel}" "${dest}"
    else
        curl -fsSL --retry 3 -o "${dest}" "${REPO_RAW}/${rel}" || die "Gagal mengunduh ${REPO_RAW}/${rel}"
    fi
}

# --- port 53 -----------------------------------------------------------------------
port53_others() {
    ss -H -tulpn 'sport = :53' 2>/dev/null | grep -vE '"(pdns_recursor|dnsdist)"' || true
}
handle_port53() {
    local users
    users="$(port53_others)"
    [[ -z "${users}" ]] && { ok "Port 53 tersedia."; return 0; }

    if grep -q '"systemd-resolve"' <<<"${users}"; then
        info "Menonaktifkan stub listener systemd-resolved (127.0.0.53)..."
        mkdir -p /etc/systemd/resolved.conf.d
        printf '[Resolve]\nDNSStubListener=no\n' > /etc/systemd/resolved.conf.d/rpz-trustpositif-nostub.conf
        if [[ "$(readlink -f /etc/resolv.conf 2>/dev/null)" == /run/systemd/resolve/stub-resolv.conf ]]; then
            ln -sf /run/systemd/resolve/resolv.conf /etc/resolv.conf
        fi
        systemctl restart systemd-resolved
        sleep 1
        users="$(port53_others)"
    fi

    if [[ -n "${users}" ]]; then
        printf '%s\n' "${users}" >&2
        die "Port 53 dipakai proses lain (lihat di atas). Hentikan dulu (mis. bind9/named, unbound, dnsmasq) atau pindahkan PowerDNS Authoritative ke port lain - lihat README bagian Troubleshooting."
    fi
    ok "Port 53 tersedia."
}

# --- paket ---------------------------------------------------------------------------
install_packages() {
    info "Memasang paket pendukung..."
    apt-get update -qq
    apt-get install -y -qq curl ca-certificates gawk cron logrotate bind9-utils bind9-dnsutils iproute2 openssl >/dev/null
    [[ "${MODE}" == "dnsdist" ]] && apt-get install -y -qq tinycdb >/dev/null

    info "Menambahkan repo resmi PowerDNS Recursor ${PDNS_SERIES:0:1}.${PDNS_SERIES:1} (${CODENAME})..."
    local suite="${CODENAME}-rec-${PDNS_SERIES}"
    curl -fsS -o /dev/null "https://repo.powerdns.com/${REPO_OS}/dists/${suite}/Release" \
        || die "Repo PowerDNS ${suite} tidak tersedia."
    install -d -m 0755 /etc/apt/keyrings
    curl -fsSL https://repo.powerdns.com/FD380FBB-pub.asc -o /etc/apt/keyrings/powerdns-rec.asc
    cat > /etc/apt/sources.list.d/pdns-rec.sources <<EOF
Types: deb
URIs: http://repo.powerdns.com/${REPO_OS}
Suites: ${suite}
Components: main
Signed-By: /etc/apt/keyrings/powerdns-rec.asc
EOF
    cat > /etc/apt/preferences.d/pdns-rec <<EOF
Package: pdns-recursor*
Pin: origin repo.powerdns.com
Pin-Priority: 600
EOF
    apt-get update -qq
    local ver
    # Catatan: hindari "awk ... exit" di pipeline (pipefail + SIGPIPE).
    local madison
    madison="$(apt-cache madison pdns-recursor)"
    ver="$(gawk -v s="${suite}" '$0 ~ s && v == "" {v = $3} END {print v}' <<<"${madison}")"
    [[ -n "${ver}" ]] || die "Paket pdns-recursor tidak ditemukan di ${suite}."
    apt-get install -y -qq --allow-downgrades "pdns-recursor=${ver}" >/dev/null
    ok "$(pdns_recursor --version 2>&1 | sed -n 1p)"

    [[ "${MODE}" == "dnsdist" ]] && install_dnsdist_package
    return 0
}

install_dnsdist_package() {
    info "Menambahkan repo resmi dnsdist ${DNSDIST_SERIES:0:1}.${DNSDIST_SERIES:1} (${CODENAME})..."
    local suite="${CODENAME}-dnsdist-${DNSDIST_SERIES}"
    curl -fsS -o /dev/null "https://repo.powerdns.com/${REPO_OS}/dists/${suite}/Release" \
        || die "Repo dnsdist ${suite} tidak tersedia."
    cat > /etc/apt/sources.list.d/dnsdist.sources <<EOF
Types: deb
URIs: http://repo.powerdns.com/${REPO_OS}
Suites: ${suite}
Components: main
Signed-By: /etc/apt/keyrings/powerdns-rec.asc
EOF
    cat > /etc/apt/preferences.d/dnsdist <<EOF
Package: dnsdist*
Pin: origin repo.powerdns.com
Pin-Priority: 600
EOF
    apt-get update -qq
    local madison ver
    madison="$(apt-cache madison dnsdist)"
    ver="$(gawk -v s="${suite}" '$0 ~ s && v == "" {v = $3} END {print v}' <<<"${madison}")"
    [[ -n "${ver}" ]] || die "Paket dnsdist tidak ditemukan di ${suite}."
    # Jangan biarkan dnsdist start dengan konfigurasi bawaan sebelum dikonfigurasi.
    printf '#!/bin/sh\nexit 101\n' > /usr/sbin/policy-rc.d; chmod 0755 /usr/sbin/policy-rc.d
    apt-get install -y -qq --allow-downgrades "dnsdist=${ver}" >/dev/null || { rm -f /usr/sbin/policy-rc.d; die "Gagal memasang dnsdist."; }
    rm -f /usr/sbin/policy-rc.d
    dnsdist --version 2>&1 | grep -q 'cdb' || die "Paket dnsdist ini tidak mendukung CDB."
    ok "$(dnsdist --version 2>&1 | sed -n 1p)"
}

# --- updater -------------------------------------------------------------------------
install_updater() {
    info "Memasang updater RPZ..."
    install -d -m 0755 "${STATE_DIR}" "${RPZ_DIR}"
    local tmp
    tmp="$(mktemp)"
    fetch bin/rpz-trustpositif-update "${tmp}"
    install -m 0755 "${tmp}" "${UPDATER}"
    fetch etc/rpz-trustpositif.conf "${tmp}"
    if [[ -f "${STATE_DIR}/rpz-trustpositif.conf" ]]; then
        if ! cmp -s "${tmp}" "${STATE_DIR}/rpz-trustpositif.conf"; then
            install -m 0644 "${tmp}" "${STATE_DIR}/rpz-trustpositif.conf.new"
            warn "Konfigurasi updater sudah ada, versi baru disimpan sebagai rpz-trustpositif.conf.new"
        fi
    else
        install -m 0644 "${tmp}" "${STATE_DIR}/rpz-trustpositif.conf"
    fi
    rm -f "${tmp}"

    local f
    for f in whitelist.local blacklist.local; do
        [[ -f "${STATE_DIR}/${f}" ]] && continue
        cat > "${STATE_DIR}/${f}" <<EOF
# ${f} - satu domain per baris, berlaku juga untuk semua subdomainnya.
# Tidak tertimpa saat update. Terapkan perubahan: ${UPDATER}
EOF
    done
    ok "Updater: ${UPDATER}"
}

generate_zones() {
    if [[ "${MODE}" == "dnsdist" ]]; then
        info "Mengunduh & membangun file CDB pertama kali (beberapa menit)..."
    else
        info "Mengunduh & membangun zona RPZ pertama kali (beberapa menit)..."
    fi
    local rc=0
    MODE="${MODE}" "${UPDATER}" --no-reload || rc=$?
    [[ "${rc}" -eq 1 ]] && die "Updater gagal. Lihat /var/log/rpz-trustpositif.log"
    [[ "${rc}" -eq 2 ]] && warn "Sebagian sumber gagal; daftar dipasang seadanya. Akan dilengkapi pada update berikutnya."
    if [[ "${MODE}" == "dnsdist" ]]; then
        [[ -s "${CDB_DIR}/trustpositif.cdb" ]] || die "File ${CDB_DIR}/trustpositif.cdb tidak terbentuk."
        [[ -s "${DNSDIST_TARGETS}" ]] || die "File ${DNSDIST_TARGETS} tidak terbentuk."
        ok "File CDB siap di ${CDB_DIR}"
    else
        [[ -s "${RPZ_DIR}/trustpositif.rpz" ]] || die "Zona ${RPZ_DIR}/trustpositif.rpz tidak terbentuk."
        ok "Zona RPZ siap di ${RPZ_DIR}"
    fi
}

# --- konfigurasi recursor ------------------------------------------------------------
yaml_list() {
    local IFS=',' item
    for item in $1; do
        item="${item//[[:space:]]/}"
        [[ -n "${item}" ]] && printf '    - "%s"\n' "${item}"
    done
}

configure_recursor() {
    info "Menulis ${REC_CONF}..."
    local records hint
    if [[ "${MODE}" == "rpz" ]]; then
        records="$(wc -l < "${RPZ_DIR}/trustpositif.rpz")"
        hint=$(( records * 12 / 10 ))
    fi

    local backup=""
    if [[ -f "${REC_CONF}" ]]; then
        backup="${REC_CONF}.bak.$(date +%Y%m%d-%H%M%S)"
        cp -a "${REC_CONF}" "${backup}"
    fi
    local tmp
    tmp="$(mktemp)"
    {
        cat <<EOF
# Dibuat oleh powerdns-rpz-trustpositif/install.sh - $(date '+%Y-%m-%d %H:%M:%S')
# Ubah opsi dengan menjalankan ulang install.sh (opsi tersimpan di ${INSTALL_CONF}).
dnssec:
  trustanchorfile: /usr/share/dns/root.key
recursor:
  hint_file: /usr/share/dns/root.hints
  include_dir: /etc/powerdns/recursor.d
  threads: ${THREADS}
  version_string: "not available"
EOF
        if [[ "${MODE}" == "dnsdist" ]]; then
            cat <<EOF
# Mode dnsdist: Recursor hanya melayani dnsdist lewat localhost, tanpa RPZ.
incoming:
  listen:
    - 127.0.0.1
  port: ${BACKEND_PORT}
  allow_from:
    - 127.0.0.0/8
EOF
        else
        cat <<EOF
  # Urutan penting: zona pertama yang cocok menang.
  rpzs:
    - name: ${RPZ_DIR}/whitelist.rpz
      policyName: whitelist
EOF
        if [[ -f "${RPZ_DIR}/safesearch.rpz" ]]; then
            cat <<EOF
    - name: ${RPZ_DIR}/safesearch.rpz
      policyName: safesearch
EOF
        fi
        cat <<EOF
    - name: ${RPZ_DIR}/trustpositif.rpz
      policyName: trustpositif
      zoneSizeHint: ${hint}
incoming:
  listen:
$(yaml_list "${LISTEN}")
  allow_from:
$(yaml_list "${ALLOW_FROM}")
EOF
        fi
        if [[ "${DASHBOARD}" -eq 1 ]]; then
            cat <<EOF
webservice:
  webserver: true
  address: 0.0.0.0
  port: ${DASHBOARD_PORT}
  allow_from:
$(yaml_list "${DASHBOARD_ALLOW}")
EOF
        fi
    } > "${tmp}"

    install -m 0644 -o root -g root "${tmp}" "${REC_CONF}"
    rm -f "${tmp}"
    local check
    if ! check="$(pdns_recursor --config=check 2>&1)"; then
        printf '%s\n' "${check}" >&2
        if [[ -n "${backup}" ]]; then
            cp -a "${backup}" "${REC_CONF}"
            die "Konfigurasi recursor tidak valid; konfigurasi lama dipulihkan."
        fi
        die "Konfigurasi recursor tidak valid."
    fi
    ok "Konfigurasi valid."

    install -d -m 0755 /etc/systemd/system/pdns-recursor.service.d
    cat > /etc/systemd/system/pdns-recursor.service.d/rpz-trustpositif.conf <<EOF
# Memuat >20 juta record RPZ butuh ~1 menit; default 90 detik terlalu mepet.
[Service]
TimeoutStartSec=15min
LimitNOFILE=131072
EOF
    systemctl daemon-reload
}

start_recursor() {
    if [[ "${MODE}" == "dnsdist" ]]; then
        info "Menjalankan ulang pdns-recursor (backend 127.0.0.1:${BACKEND_PORT})..."
    else
        info "Menjalankan ulang pdns-recursor (memuat zona RPZ, ~1 menit; DNS tidak menjawab selama proses ini)..."
    fi
    systemctl enable pdns-recursor >/dev/null 2>&1
    systemctl restart pdns-recursor || {
        journalctl -u pdns-recursor -n 30 --no-pager >&2
        die "pdns-recursor gagal start."
    }
    ok "pdns-recursor aktif."
}

# --- dnsdist (mode dnsdist) -----------------------------------------------------------
# lua_listen -> baris setLocal/addLocal: beberapa socket per alamat (reusePort)
# supaya beban UDP terbagi ke semua core.
lua_listen() {
    local IFS=',' item addr first=1 i n="${THREADS}"
    (( n > 8 )) && n=8
    for item in ${LISTEN}; do
        item="${item//[[:space:]]/}"
        [[ -z "${item}" ]] && continue
        if [[ "${item}" == *:* ]]; then addr="[${item}]:53"; else addr="${item}:53"; fi
        for (( i = 0; i < n; i++ )); do
            if [[ "${first}" -eq 1 ]]; then
                printf 'setLocal("%s", {reusePort = true})\n' "${addr}"; first=0
            else
                printf 'addLocal("%s", {reusePort = true})\n' "${addr}"
            fi
        done
    done
}

lua_acl() {
    local IFS=',' item out=""
    for item in ${ALLOW_FROM}; do
        item="${item//[[:space:]]/}"
        [[ -n "${item}" ]] && out+="${out:+, }\"${item}\""
    done
    printf '{%s}' "${out}"
}

configure_dnsdist() {
    info "Menulis ${DNSDIST_CONF}..."
    install -d -m 0755 /etc/dnsdist
    if [[ ! -s "${CONSOLE_KEY_FILE}" ]]; then
        ( umask 077; openssl rand -base64 32 > "${CONSOLE_KEY_FILE}" )
    fi
    local key ss_rules=""
    key="$(tr -d '[:space:]' < "${CONSOLE_KEY_FILE}")"
    if [[ -s "${CDB_DIR}/safesearch.cdb" ]]; then
        ss_rules="$(cat <<'EOF'
-- 2. Google SafeSearch: hanya google.<tld> dan www.google.<tld> (cocok persis)
local ss = newCDBKVStore(CDB_DIR .. "/safesearch.cdb", REFRESH)
addAction(AllRule(), KeyValueStoreLookupAction(ss, KeyValueLookupKeyQName(false), "tp_ss"))
spoofRules("tp_ss", TP_SAFESEARCH_IPS, TP_SAFESEARCH_CNAME)
EOF
)"
    fi

    local backup="" tmp
    if [[ -f "${DNSDIST_CONF}" ]]; then
        backup="${DNSDIST_CONF}.bak.$(date +%Y%m%d-%H%M%S)"
        cp -a "${DNSDIST_CONF}" "${backup}"
    fi
    tmp="$(mktemp)"
    cat > "${tmp}" <<EOF
-- Dibuat oleh powerdns-rpz-trustpositif/install.sh - $(date '+%Y-%m-%d %H:%M:%S')
-- Ubah opsi dengan menjalankan ulang install.sh (opsi tersimpan di ${INSTALL_CONF}).
--
-- Alur: klien -> dnsdist :53 -> (whitelist | SafeSearch | TrustPositif dari CDB)
--       -> sisanya diteruskan ke pdns-recursor 127.0.0.1:${BACKEND_PORT}
-- File CDB diperbarui oleh ${UPDATER}; dnsdist membuka ulang
-- otomatis saat file berubah (dicek tiap REFRESH detik), tanpa restart.

$(lua_listen)
setACL($(lua_acl))

newServer({address = "127.0.0.1:${BACKEND_PORT}", name = "recursor", sockets = ${THREADS}})
getPool(""):setCache(newPacketCache(500000, {maxTTL = 86400, staleTTL = 60, temporaryFailureTTL = 60}))

controlSocket("127.0.0.1:5199")
setKey("${key}")

CDB_DIR = "${CDB_DIR}"
REFRESH = 30
dofile("${DNSDIST_TARGETS}")

-- Jawaban blokir: A/AAAA langsung berisi IP target, tipe lain dijawab CNAME
-- (setara perilaku RPZ). Catatan: tag selalu terpasang, kosong bila tidak
-- ketemu, jadi harus dicocokkan dengan nilai "1".
function spoofRules(tag, ips, cname)
    local hit = TagRule(tag, "1")
    if #ips > 0 then
        addAction(AndRule({hit, OrRule({QTypeRule(DNSQType.A), QTypeRule(DNSQType.AAAA)})}),
            SpoofAction(ips, {ttl = TP_TTL}))
    end
    addAction(hit, SpoofCNAMEAction(cname, {ttl = TP_TTL}))
end

-- Urutan penting: aturan pertama yang cocok menang.
-- 1. Whitelist: domain + semua subdomain lolos tanpa filter
local wl = newCDBKVStore(CDB_DIR .. "/whitelist.cdb", REFRESH)
addAction(KeyValueStoreLookupRule(wl, KeyValueLookupKeySuffix(2, false)), AllowAction())

${ss_rules}

-- 3. TrustPositif: domain + semua subdomain diarahkan ke Laman Labuh
local tp = newCDBKVStore(CDB_DIR .. "/trustpositif.cdb", REFRESH)
addAction(AllRule(), KeyValueStoreLookupAction(tp, KeyValueLookupKeySuffix(2, false), "tp_block"))
spoofRules("tp_block", TP_BLOCK_IPS, TP_BLOCK_CNAME)
EOF
    install -m 0640 -o root -g _dnsdist "${tmp}" "${DNSDIST_CONF}"
    rm -f "${tmp}"
    local check
    if ! check="$(dnsdist --check-config -C "${DNSDIST_CONF}" 2>&1)"; then
        printf '%s\n' "${check}" >&2
        if [[ -n "${backup}" ]]; then
            cp -a "${backup}" "${DNSDIST_CONF}"
            die "Konfigurasi dnsdist tidak valid; konfigurasi lama dipulihkan."
        fi
        die "Konfigurasi dnsdist tidak valid."
    fi
    ok "Konfigurasi dnsdist valid."

    install -d -m 0755 /etc/systemd/system/dnsdist.service.d
    cat > /etc/systemd/system/dnsdist.service.d/rpz-trustpositif.conf <<EOF
[Service]
LimitNOFILE=131072
EOF
    systemctl daemon-reload
}

start_dnsdist() {
    info "Menjalankan dnsdist di port 53..."
    systemctl enable dnsdist >/dev/null 2>&1
    systemctl restart dnsdist || {
        journalctl -u dnsdist -n 30 --no-pager >&2
        die "dnsdist gagal start."
    }
    ok "dnsdist aktif."
}

# Kembali ke mode rpz dari mode dnsdist: matikan dnsdist agar port 53 bebas.
stop_dnsdist_if_any() {
    if systemctl is-active --quiet dnsdist 2>/dev/null || systemctl is-enabled --quiet dnsdist 2>/dev/null; then
        warn "Mode rpz: menghentikan & menonaktifkan dnsdist."
        systemctl disable --now dnsdist >/dev/null 2>&1 || true
    fi
}

# --- cron & logrotate -------------------------------------------------------------------
install_schedule() {
    cat > /etc/cron.d/rpz-trustpositif <<EOF
# Update RPZ TrustPositif tiap 12 jam (menit acak per server agar tidak serentak).
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
${CRON_MINUTE} 0,12 * * * root ${UPDATER} >/dev/null 2>&1
EOF
    chmod 0644 /etc/cron.d/rpz-trustpositif
    systemctl enable --now cron >/dev/null 2>&1 || true

    cat > /etc/logrotate.d/rpz-trustpositif <<EOF
/var/log/rpz-trustpositif.log {
    weekly
    rotate 8
    compress
    delaycompress
    missingok
    notifempty
}
EOF

    # Hapus jadwal updater lama (installer TrustPositif-To-RPZ-Binary) dari crontab root.
    local legacy='/usr/local/bin/rpz( |$)|trustpositif_rpz_updater_' current
    current="$(crontab -l 2>/dev/null || true)"
    if grep -qE "${legacy}" <<<"${current}"; then
        warn "Menghapus entri cron lama dari crontab root:"
        grep -E "${legacy}" <<<"${current}" >&2
        { grep -vE "${legacy}" <<<"${current}" || true; } | crontab -
    fi
    ok "Jadwal update: setiap hari pukul 00:$(printf '%02d' "${CRON_MINUTE}") dan 12:$(printf '%02d' "${CRON_MINUTE}")."
}

save_options() {
    install -d -m 0755 "${STATE_DIR}"
    cat > "${INSTALL_CONF}" <<EOF
# Opsi install.sh terakhir (dipakai ulang saat install.sh dijalankan lagi).
MODE="${MODE}"
PDNS_SERIES="${PDNS_SERIES}"
DNSDIST_SERIES="${DNSDIST_SERIES}"
ALLOW_FROM="${ALLOW_FROM}"
LISTEN="${LISTEN}"
THREADS="${THREADS}"
DASHBOARD=${DASHBOARD}
DASHBOARD_PORT=${DASHBOARD_PORT}
DASHBOARD_ALLOW="${DASHBOARD_ALLOW}"
CRON_MINUTE=${CRON_MINUTE}
EOF
}

self_test() {
    info "Uji fungsi..."
    local blocked target ans fail=0
    if [[ "${MODE}" == "dnsdist" ]]; then
        blocked="$(head -1 "${CDB_DIR}/sample.txt" 2>/dev/null || true)"
        ans="$(dig @127.0.0.1 "test-$$.${blocked}" A +time=5 +tries=2 +noall +answer | gawk '$4 == "A" || $4 == "CNAME" {print $5}')"
        if [[ -n "${ans}" ]] && { grep -qF "\"$(head -1 <<<"${ans}")\"" "${DNSDIST_TARGETS}" \
                || grep -qxF "$(head -1 <<<"${ans}")" <(gawk -F'"' '/CNAME/ {print $2}' "${DNSDIST_TARGETS}"); }; then
            ok "Blokir: test-$$.${blocked} -> $(head -1 <<<"${ans}")"
        else
            warn "Blokir: test-$$.${blocked} tidak diarahkan ke Laman Labuh (jawaban: ${ans:-kosong})"; fail=1
        fi
    else
    blocked="$(gawk '$1 !~ /^[*;@$]/ && $4 == "CNAME" {print $1; exit}' "${RPZ_DIR}/trustpositif.rpz")"
    target="$(gawk '$4 == "CNAME" {print $5; exit}' "${RPZ_DIR}/trustpositif.rpz")"
    ans="$(dig @127.0.0.1 "${blocked}" A +time=5 +tries=2 +noall +answer | gawk '$4 == "CNAME" && v == "" {v = $5} END {print v}')"
    if [[ "${ans}" == "${target}" ]]; then
        ok "Blokir: ${blocked} -> ${ans}"
    else
        warn "Blokir: ${blocked} tidak diarahkan ke ${target} (jawaban: ${ans:-kosong})"; fail=1
    fi
    fi
    ans="$(dig @127.0.0.1 debian.org A +short +time=5 +tries=2 | tail -1)"
    if [[ -n "${ans}" ]]; then
        ok "Resolve normal: debian.org -> ${ans}"
    else
        warn "Resolve debian.org gagal. Periksa koneksi keluar port 53 (UDP/TCP)."; fail=1
    fi
    return "${fail}"
}

main() {
    if [[ "${MODE}" == "dnsdist" ]]; then
        handle_port53
        install_packages
        install_updater
        save_options
        # Recursor dipindah ke 127.0.0.1:${BACKEND_PORT} dulu (start cepat, tanpa RPZ),
        # supaya updater bisa me-resolve IP Laman Labuh lewat Recursor ini.
        configure_recursor
        start_recursor
        generate_zones
        configure_dnsdist
        start_dnsdist
    else
        stop_dnsdist_if_any
        handle_port53
        install_packages
        install_updater
        generate_zones
        configure_recursor
        save_options
        start_recursor
    fi
    install_schedule
    local test_ok=1
    self_test || test_ok=0

    local ip ips
    ip="$(ip -4 route get 1.1.1.1 2>/dev/null | gawk '{for (i = 1; i < NF; i++) if ($i == "src" && v == "") v = $(i + 1)} END {print v}')"
    ips="$(ip -4 -o addr show scope global 2>/dev/null | gawk '{sub(/\/.*/, "", $4); printf "%s%s", (n++ ? ", " : ""), $4}')"
    echo
    ok "Instalasi selesai."
    if [[ "${MODE}" == "dnsdist" ]]; then
        cat <<EOF

  Mode           : dnsdist (port 53) -> pdns-recursor 127.0.0.1:${BACKEND_PORT}
  DNS resolver   : port 53 di ${ips:-<ip-server>}
  ACL klien      : ${ALLOW_FROM}
  File CDB       : ${CDB_DIR}/{whitelist,safesearch,trustpositif}.cdb
  Konsol dnsdist : dnsdist -c   (mis. showServers(), topQueries(20), dumpStats())
EOF
    else
        cat <<EOF

  Mode           : rpz
  DNS resolver   : port 53 di ${ips:-<ip-server>}
  ACL klien      : ${ALLOW_FROM}
  Zona RPZ       : ${RPZ_DIR}/{whitelist,safesearch,trustpositif}.rpz
EOF
    fi
    cat <<EOF
  Update manual  : ${UPDATER}
  Daftar lokal   : ${STATE_DIR}/whitelist.local, ${STATE_DIR}/blacklist.local
  Log update     : /var/log/rpz-trustpositif.log
EOF
    if [[ "${DASHBOARD}" -eq 1 ]]; then
        printf '  Dashboard      : http://%s:%s/  (ACL: %s)\n' "${ip:-<ip-server>}" "${DASHBOARD_PORT}" "${DASHBOARD_ALLOW}"
    fi
    printf '\n  Uji dari klien : dig @%s detik.com +short\n\n' "${ip:-<ip-server>}"
    [[ "${test_ok}" -eq 1 ]] || warn "Ada uji yang gagal, periksa pesan di atas."
}

main "$@"
