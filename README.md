# PowerDNS RPZ TrustPositif

DNS resolver untuk ISP di Indonesia berbasis **PowerDNS Recursor** dengan filter **TrustPositif KOMDIGI**, plus whitelist dan Google SafeSearch. Satu perintah install, update otomatis tiap 12 jam.

Ada dua mode:

- **`rpz`** (default): filter lewat RPZ (Response Policy Zone) di PowerDNS Recursor.
- **`dnsdist`**: filter di dnsdist, daftar dibaca dari file CDB di disk. RAM ±90 MB, bukan ±13 GB. Lihat [Mode dnsdist](#mode-dnsdist-hemat-ram).

Mode `rpz`:

```
Pelanggan ──► PowerDNS Recursor :53
                 │  RPZ (dicek berurutan, yang pertama cocok menang)
                 ├─ 1. whitelist     → rpz-passthru (tidak diblokir)
                 ├─ 2. safesearch    → forcesafesearch.google.com
                 └─ 3. trustpositif  → lamanlabuh.resolver.net.id (halaman blokir)
```

## Kenapa PowerDNS, bukan BIND?

Uji banding pada mesin yang sama (12 core, 24 GB RAM) dengan daftar TrustPositif penuh (±21 juta record RPZ):

| | BIND 9.18 | PowerDNS Recursor 5.4 |
|---|---|---|
| Waktu memuat zona saat start | ±3,5 menit | **±1 menit** |
| RAM setelah start | ±12 GB | **±6,5 GB** |
| Puncak RAM saat update (reload) | ±21,5 GB | **±13,5 GB** |
| RAM setelah reload | ±20 GB | **±13 GB** |

Updater di repo ini juga membuang subdomain yang induknya sudah ada di daftar (sudah tertutup `*.induk`): 10,5 juta → 7,8 juta domain (±15,5 juta record), tanpa mengurangi cakupan blokir. Hasilnya PowerDNS hanya memakai **±4,6 GB RAM** setelah start.

## Mode dnsdist (hemat RAM)

```
Pelanggan ──► dnsdist :53
                 │  dicek berurutan dari file CDB, yang pertama cocok menang
                 ├─ 1. whitelist     → diteruskan tanpa filter
                 ├─ 2. safesearch    → IP forcesafesearch.google.com
                 ├─ 3. trustpositif  → IP lamanlabuh.resolver.net.id
                 └─ sisanya ──► PowerDNS Recursor 127.0.0.1:5300 (tanpa RPZ)
```

RPZ dimuat utuh ke RAM sebagai zona DNS, dan saat reload zona baru dibangun dulu di samping zona lama. File CDB dibaca langsung dari disk (mmap): yang masuk RAM hanya bagian yang sering ditanya, dan kernel bisa melepasnya kapan saja. Saat update, file baru cukup ditukar; dnsdist membuka ulang sendiri dalam ≤30 detik tanpa restart.

Hasil ukur dengan daftar yang sama (±7,9 juta domain setelah dedup):

| | Mode rpz (PowerDNS Recursor 5.4) | Mode dnsdist (dnsdist 2.0 + CDB) |
|---|---|---|
| RAM proses DNS setelah berjalan | ±13,3 GB (setelah beberapa kali reload) | **±90 MB** (dnsdist 57 MB + recursor 30 MB) |
| Puncak RAM saat update | ±13,5 GB | **±2 GB** (seluruh sistem, terutama `sort` di updater) |
| Waktu start sampai menjawab | ±1 menit | **±1,5 detik** |
| Query gagal selama update | 0 (reload tanpa restart) | **0** (5.195 query diuji) |
| Ukuran daftar di disk | 943 MB (`.rpz`) | 328 MB (`.cdb`) |

Perbedaan jawaban blokir: mode rpz menjawab CNAME `lamanlabuh.resolver.net.id.` lalu IP-nya; mode dnsdist langsung menjawab IP Laman Labuh untuk A/AAAA (IP di-resolve ulang tiap update), dan CNAME untuk tipe lain (MX, TXT, dll.). SafeSearch di mode dnsdist hanya berlaku untuk `google.<tld>` dan `www.google.<tld>`, jadi `mail.`, `drive.`, dan `maps.google.*` tidak ikut dialihkan.

```bash
curl -fsSL https://raw.githubusercontent.com/gnetid/powerdns-rpz-trustpositif/main/install.sh | bash -s -- --mode dnsdist
```

Pindah mode cukup dengan menjalankan ulang installer memakai `--mode rpz` atau `--mode dnsdist`.

## Kebutuhan

- Debian 12/13 atau Ubuntu 22.04/24.04 (VM, LXC, atau bare metal)
- Mode rpz: RAM **minimal 16 GB** (disarankan 24 GB), 4+ core, disk 10 GB kosong
- Mode dnsdist: RAM **minimal 2 GB** (disarankan 4 GB), 2+ core, disk 5 GB kosong
- Akses keluar ke internet (port 53 UDP/TCP untuk resolusi, HTTPS untuk unduh daftar)
- Port 53 tidak dipakai layanan lain (BIND, Unbound, dnsmasq, PowerDNS Authoritative)

## Instalasi

Sebagai root:

```bash
curl -fsSL https://raw.githubusercontent.com/gnetid/powerdns-rpz-trustpositif/main/install.sh | bash
```

Atau dari hasil clone:

```bash
git clone https://github.com/gnetid/powerdns-rpz-trustpositif.git
cd powerdns-rpz-trustpositif
bash install.sh
```

Installer akan:

1. Memasang PowerDNS Recursor dari repo resmi PowerDNS (seri stabil 5.4).
2. Mengunduh daftar TrustPositif, whitelist, dan domain Google, lalu membangun zona RPZ.
3. Menulis `/etc/powerdns/recursor.conf` (config lama dibackup).
4. Menaikkan timeout start systemd (memuat 20 juta record butuh ±1 menit).
5. Memasang jadwal update tiap 12 jam di `/etc/cron.d/rpz-trustpositif`.
6. Mengaktifkan dashboard web di port 8082 dan menguji blokir + resolusi.

Proses pertama kali memakan waktu ±5–10 menit, tergantung koneksi.

### Opsi

| Opsi | Default | Keterangan |
|---|---|---|
| `--mode rpz\|dnsdist` | `rpz` | Mode filter, lihat di atas |
| `--allow CIDR,...` | privat + CGNAT | Jaringan yang boleh memakai DNS. **Tambahkan prefix IP publik pelanggan.** |
| `--listen ADDR,...` | `0.0.0.0,::` | Alamat listen |
| `--threads N` | jumlah CPU (2–16) | Worker thread |
| `--dashboard-port PORT` | `8082` | Port dashboard web |
| `--dashboard-allow CIDR,...` | privat | Jaringan yang boleh membuka dashboard |
| `--no-dashboard` | | Matikan dashboard |
| `--pdns-series NN` | `54` | Seri PowerDNS Recursor (`54` = 5.4.x) |
| `--dnsdist-series NN` | `20` | Seri dnsdist untuk mode dnsdist (`20` = 2.0.x) |
| `--force` | | Abaikan pemeriksaan RAM |

Contoh, menambahkan prefix publik pelanggan:

```bash
bash install.sh --allow 10.0.0.0/8,172.16.0.0/12,192.168.0.0/16,100.64.0.0/10,203.0.113.0/22
```

Opsi tersimpan di `/etc/rpz-trustpositif/install.conf`. Menjalankan ulang `install.sh` tanpa opsi memakai nilai terakhir.

> ⚠️ Mode rpz: menjalankan ulang installer me-restart PowerDNS, DNS tidak menjawab ±1 menit. Lakukan di jam sepi, atau bergantian bila punya dua node. Di mode dnsdist jeda restart hanya ±2 detik.

## Pengujian

Dari komputer klien, hasil yang diharapkan:

```bash
dig @IP-SERVER pornhub.com +short
```
→ `lamanlabuh.resolver.net.id.` diikuti IP halaman blokir (mode dnsdist: langsung IP halaman blokir).

```bash
dig @IP-SERVER detik.com +short
```
→ IP asli.

```bash
dig @IP-SERVER google.com +short
```
→ `forcesafesearch.google.com.` (SafeSearch aktif; mode dnsdist: `216.239.38.120`).

Windows: `nslookup pornhub.com IP-SERVER`.

> Hasil tidak berubah sama sekali? Cek apakah router membelokkan semua DNS: `dig @1.2.3.4 detik.com`. Jika itu dijawab, query Anda tidak pernah sampai ke server ini. Uji dari jaringan lain, atau langsung di server (`dig @127.0.0.1 ...`).

### Di browser

1. Set DNS perangkat ke IP server.
2. **Matikan Secure DNS / DNS-over-HTTPS** di browser (Chrome/Edge: *Settings → Privacy and security → Security → Use secure DNS*; Firefox: *Privacy & Security → DNS over HTTPS*). Jika aktif, browser melewati DNS server ini.
3. Buka situs yang diblokir:
   - Situs HTTP → tampil halaman **"Website Blocked"** KOMDIGI.
   - Situs HTTPS/HSTS (mis. pornhub.com) → **`ERR_SSL_PROTOCOL_ERROR`**. Ini **normal**: DNS sudah mengarahkan ke server blokir, tetapi server itu tidak punya sertifikat untuk domain tersebut. Semua blokir berbasis DNS di Indonesia berperilaku sama.

## Operasional

| Keperluan | Perintah / lokasi |
|---|---|
| Update manual | `rpz-trustpositif-update` |
| Log update | `/var/log/rpz-trustpositif.log` |
| Konfigurasi updater (sumber, target, ambang) | `/etc/rpz-trustpositif/rpz-trustpositif.conf` |
| Whitelist lokal | `/etc/rpz-trustpositif/whitelist.local` |
| Blokir tambahan lokal | `/etc/rpz-trustpositif/blacklist.local` |
| Zona RPZ | `/etc/powerdns/rpz/*.rpz` |
| Jadwal | `/etc/cron.d/rpz-trustpositif` (00:MM dan 12:MM) |
| Dashboard | `http://IP-SERVER:8082/` |
| Metrik Prometheus | `http://IP-SERVER:8082/metrics` |
| Statistik CLI | `rec_control get-all`, `rec_control top-remotes`, `rec_control top-queries` |
| Hapus cache satu domain | `rec_control wipe-cache contoh.com$` |
| Mode dnsdist: file CDB | `/var/lib/rpz-trustpositif/*.cdb` |
| Mode dnsdist: konsol & statistik | `dnsdist -c`, lalu `showServers()`, `topQueries(20)`, `dumpStats()` |
| Mode dnsdist: hapus cache satu domain | `dnsdist -c -e 'getPool(""):getCache():expungeByName(newDNSName("contoh.com"), DNSQType.ANY, true)'` |

**Whitelist / blacklist lokal**: satu domain per baris (berlaku untuk semua subdomainnya), lalu jalankan `rpz-trustpositif-update`. File ini tidak tertimpa oleh update maupun installer.

### Pengaman updater

- **Semua sumber harus berhasil diunduh.** Jika ada yang gagal (mis. server KOMDIGI down), zona lama dipertahankan. Zona tidak pernah diganti dengan daftar kosong atau sebagian.
- Zona hanya diganti bila jumlah domain ≥ `MIN_BLOCK_ENTRIES` (default 100.000).
- Setiap zona divalidasi dengan `named-checkzone` (mode dnsdist: jumlah record & uji baca CDB) sebelum dipasang, lalu dipasang secara atomik.
- Entri whitelist berupa akhiran registri (`co.id`, `net.id`, `ac.id`, dst., lihat `WHITELIST_IGNORE`) diabaikan. Whitelist berlaku untuk semua subdomain, jadi `co.id` di whitelist sumber akan meloloskan semua domain `.co.id`, termasuk ±7.500 domain `.co.id` di daftar TrustPositif.
- PowerDNS di-reload tanpa restart (`rec_control reload-lua-config`), sehingga DNS tetap melayani selama update.
- Exit code: `0` semua zona diperbarui, `2` sebagian zona dipertahankan, `1` error.
- Updater **tidak** menjalankan `apt upgrade` atau mengubah sistem di luar zona RPZ.

## Rekomendasi arsitektur ISP

- **Minimal dua node** (DNS primer & sekunder). Pasang installer ini di kedua node. Jika satu mati, pelanggan tetap bisa browsing.
- **Jangan** isi DNS sekunder pelanggan dengan 8.8.8.8 / 1.1.1.1, karena filter jadi bisa terlewati.
- Untuk skala besar, pakai mode dnsdist atau letakkan **dnsdist** terpisah di depan (load balancing, rate limit per pelanggan, failover) dengan VIP via keepalived.
- Batasi `--allow` hanya ke prefix pelanggan, jangan jadi open resolver.
- Opsional: redirect port 53 di router ke resolver ini agar pelanggan tidak memakai DNS lain.

## Troubleshooting

**Port 53 dipakai proses lain.** Lihat `ss -tulpn 'sport = :53'`. Hentikan layanan yang bentrok, misalnya:

```bash
systemctl disable --now named
```

Bila ada **PowerDNS Authoritative** (mis. dari template Poweradmin) yang ingin tetap dipakai, pindahkan ke port lain:

```bash
printf 'local-address=127.0.0.1\nlocal-port=5300\n' > /etc/powerdns/pdns.d/zz-local-port.conf && systemctl restart pdns
```

**pdns-recursor gagal start / restart terus.** Cek `journalctl -u pdns-recursor -n 50`. Pastikan drop-in `/etc/systemd/system/pdns-recursor.service.d/rpz-trustpositif.conf` ada (timeout 15 menit) dan RAM cukup.

**Situs yang seharusnya normal ikut terblokir.** Tambahkan ke `whitelist.local`, jalankan `rpz-trustpositif-update`, lalu `rec_control wipe-cache domain.com$`.

**Pelanggan dengan IP publik ditolak (REFUSED).** Jalankan ulang installer dengan `--allow` berisi prefix mereka.

## Uninstall

```bash
rm -f /etc/cron.d/rpz-trustpositif /etc/logrotate.d/rpz-trustpositif /usr/local/sbin/rpz-trustpositif-update
rm -rf /etc/systemd/system/pdns-recursor.service.d/rpz-trustpositif.conf /etc/powerdns/rpz /etc/rpz-trustpositif
apt-get purge -y pdns-recursor
rm -f /etc/apt/sources.list.d/pdns-rec.sources /etc/apt/preferences.d/pdns-rec /etc/apt/keyrings/powerdns-rec.asc
# mode dnsdist:
apt-get purge -y dnsdist tinycdb
rm -rf /var/lib/rpz-trustpositif /etc/dnsdist /etc/systemd/system/dnsdist.service.d
rm -f /etc/apt/sources.list.d/dnsdist.sources /etc/apt/preferences.d/dnsdist
systemctl daemon-reload
```

## Kredit & lisensi

- Logika normalisasi domain dan format RPZ diturunkan dari [TrustPositif-To-RPZ-Binary](https://github.com/alsyundawy/TrustPositif-To-RPZ-Binary) karya Harry Dertin Sutisna Alsyundawy (MIT).
- Daftar blokir: [TrustPositif KOMDIGI](https://trustpositif.komdigi.go.id/) dan [alsyundawy/TrustPositif](https://github.com/alsyundawy/TrustPositif).
- Lisensi: [MIT](LICENSE).

Proyek ini tidak berafiliasi dengan KOMDIGI. Pengguna bertanggung jawab memastikan penggunaannya sesuai peraturan yang berlaku.
