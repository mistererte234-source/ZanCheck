# ZanCheck v2.0 — Laptop Inspector Suite

Aplikasi web inspeksi laptop bekas (**Windows & MacBook**) bergaya modern sebelum transaksi / COD. Dirancang untuk mengecek kesehatan komponen hardware secara menyeluruh, mendeteksi penyakit tersembunyi, dan menghitung **Skor Kelayakan Beli** beserta estimasi part pengganti.

- **Live Target:** `https://zancheck.zandev.id`
- **Crafted by:** [Zandev](https://zandev.id)

---

## Fitur Utama

1. **Hardware Agent Inspector (`v2.0`)**
   - **Windows (`agent-windows.ps1`)**: Membaca kapasitas asli & cycle count baterai via XML report (`powercfg`), status SMART SSD/NVMe/HDD, tipe & speed RAM, CPU/GPU, WiFi/Bluetooth/USB, error di Device Manager, serta suhu & kipas tanpa false-positive.
   - **macOS (`agent-mac.sh`)**: Mendukung penuh **Apple Silicon (M1/M2/M3/M4)** maupun Intel Mac, membaca Maximum Capacity %, Cycle Count, Condition, SMART disk status, dan konektivitas.
2. **Layar, Dead Pixel & Refresh Rate (Hz)**
   - Deteksi otomatis resolusi fisik, scaling DPR, dan live refresh rate (`60Hz` / `120Hz` / `144Hz`).
   - Mode Fullscreen 9 pola warna & gradasi untuk cek dead pixel, stuck pixel, whitespot, burn-in, dan backlight bleed.
3. **Full Keyboard & Switch Chattering Detector**
   - Layout laptop lengkap dengan penghitung tombol teruji, N-Key Rollover (NKRO), serta pendeteksi **double-click / switch chattering** (`< 35ms`).
4. **Speaker Stereo & Bass Rattle Sweep**
   - Web Audio synthesizer lokal untuk tes channel Kiri (L), Kanan (R), Stereo (L+R), dan sapuan frekuensi rendah `55Hz–320Hz` guna mendeteksi membran speaker sember/pecah.
5. **Webcam & Microphone Live Check**
   - Preview kamera lokal beserta pembacaan resolusi asli kamera & VU meter kepekaan mikrofon secara real-time.
6. **Trackpad, Klik & 2-Finger Scroll**
   - Area kanvas interaktif untuk menguji kelancaran tracking kursor, klik kiri/tengah/kanan, dan multi-touch scroll.
7. **Checklist Fisik COD + Kalkulator Skor & Link Sparepart**
   - Menggabungkan data Agent JSON dan hasil tes fisik menjadi skor `0–100%` (`LAYAK SIKAT`, `NEGO HARGA`, `WASPADA`, `SKIP`), lengkap dengan tombol pencarian part otomatis ke **Tokopedia & Shopee** serta fitur **Salin Laporan WhatsApp**.
8. **Identitas Khas Zan**
   - Bar informasi real-time Kalender Masehi, Jawa + Weton & Neptu, Hijriah, serta countdown Jadwal Sholat Kota Surabaya (Kemenag RI).

---

## Cara Pakai Saat Cek Laptop

1. Buka web **ZanCheck** (`index.html` atau `https://zancheck.zandev.id`) di laptop yang mau dicek.
2. Jalankan semua tes interaktif langsung di browser (Layar, Keyboard, Speaker, Kamera, Trackpad, dan Checklist Fisik).
3. Untuk detail kesehatan baterai & komponen dalam, unduh dan jalankan Agent:
   - **Windows (PowerShell):**
     ```powershell
     powershell -ExecutionPolicy Bypass -File .\agent-windows.ps1
     ```
   - **macOS (Terminal):**
     ```bash
     bash agent-mac.sh
     ```
4. Upload file `zancheck-report.json` yang dihasilkan ke halaman web ZanCheck.
5. Lihat skor akhir, daftar catatan minus buat bahan nego, atau klik **Salin Laporan WA**.

---

## Deployment

100% static site tanpa build step berat — tinggal deploy langsung ke **Cloudflare Pages**, **Vercel**, **GitHub Pages**, atau **Nginx VPS** dan arahkan domain `zancheck.zandev.id`.
