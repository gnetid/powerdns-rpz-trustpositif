# PowerDNS RPZ TrustPositif

DNS resolver untuk ISP di Indonesia berbasis **PowerDNS Recursor** dengan filter **TrustPositif KOMDIGI** lewat RPZ (Response Policy Zone), plus whitelist dan Google SafeSearch. Satu perintah install, update otomatis tiap 12 jam.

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

## Kebutuhan

- Debian 12/13 atau Ubuntu 22.04/24.04 (VM, LXC, atau bare metal)
- RAM **minimal 16 GB** (disarankan 24 GB), 4+ core, disk 10 GB kosong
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
| `--allow CIDR,...` | privat + CGNAT | Jaringan yang boleh memakai DNS. **Tambahkan prefix IP publik pelanggan.** |
| `--listen ADDR,...` | `0.0.0.0,::` | Alamat listen |
| `--threads N` | jumlah CPU (2–16) | Worker thread |
| `--dashboard-port PORT` | `8082` | Port dashboard web |
| `--dashboard-allow CIDR,...` | privat | Jaringan yang boleh membuka dashboard |
| `--no-dashboard` | | Matikan dashboard |
| `--pdns-series NN` | `54` | Seri PowerDNS Recursor (`54` = 5.4.x) |
| `--force` | | Abaikan pemeriksaan RAM |

Contoh, menambahkan prefix publik pelanggan:

```bash
bash install.sh --allow 10.0.0.0/8,172.16.0.0/12,192.168.0.0/16,100.64.0.0/10,203.0.113.0/22
```

Opsi tersimpan di `/etc/rpz-trustpositif/install.conf`. Menjalankan ulang `install.sh` tanpa opsi memakai nilai terakhir.

> ⚠️ Menjalankan ulang installer me-restart PowerDNS: DNS tidak menjawab ±1 menit. Lakukan di jam sepi, atau bergantian bila punya dua node.

## Pengujian

Dari komputer klien, hasil yang diharapkan:

```bash
dig @IP-SERVER pornhub.com +short
```
→ `lamanlabuh.resolver.net.id.` diikuti IP halaman blokir.

```bash
dig @IP-SERVER detik.com +short
```
→ IP asli.

```bash
dig @IP-SERVER google.com +short
```
→ `forcesafesearch.google.com.` (SafeSearch aktif).

Windows: `nslookup pornhub.com IP-SERVER`.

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

**Whitelist / blacklist lokal**: satu domain per baris (berlaku untuk semua subdomainnya), lalu jalankan `rpz-trustpositif-update`. File ini tidak tertimpa oleh update maupun installer.

### Pengaman updater

- **Semua sumber harus berhasil diunduh.** Jika ada yang gagal (mis. server KOMDIGI down), zona lama dipertahankan. Zona tidak pernah diganti dengan daftar kosong atau sebagian.
- Zona hanya diganti bila jumlah domain ≥ `MIN_BLOCK_ENTRIES` (default 100.000).
- Setiap zona divalidasi dengan `named-checkzone` sebelum dipasang, lalu dipasang secara atomik.
- PowerDNS di-reload tanpa restart (`rec_control reload-lua-config`), sehingga DNS tetap melayani selama update.
- Exit code: `0` semua zona diperbarui, `2` sebagian zona dipertahankan, `1` error.
- Updater **tidak** menjalankan `apt upgrade` atau mengubah sistem di luar zona RPZ.

## Rekomendasi arsitektur ISP

- **Minimal dua node** (DNS primer & sekunder). Pasang installer ini di kedua node. Jika satu mati, pelanggan tetap bisa browsing.
- **Jangan** isi DNS sekunder pelanggan dengan 8.8.8.8 / 1.1.1.1, karena filter jadi bisa terlewati.
- Untuk skala besar, letakkan **dnsdist** di depan (load balancing, rate limit per pelanggan, failover) dengan VIP via keepalived.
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
systemctl daemon-reload
```

## Kredit & lisensi

- Logika normalisasi domain dan format RPZ diturunkan dari [TrustPositif-To-RPZ-Binary](https://github.com/alsyundawy/TrustPositif-To-RPZ-Binary) karya Harry Dertin Sutisna Alsyundawy (MIT).
- Daftar blokir: [TrustPositif KOMDIGI](https://trustpositif.komdigi.go.id/) dan [alsyundawy/TrustPositif](https://github.com/alsyundawy/TrustPositif).
- Lisensi: [MIT](LICENSE).

Proyek ini tidak berafiliasi dengan KOMDIGI. Pengguna bertanggung jawab memastikan penggunaannya sesuai peraturan yang berlaku.
