# ZanCheck

Laptop Inspector untuk cek kondisi laptop bekas (Windows & MacBook).

Deploy target: **zancheck.zandev.id**

## Fitur
- Splash logo
- Dead Pixel Test
- Keyboard Test
- Upload Agent JSON → skor + verdict + rekomendasi ganti part (dengan spek searchable di olshop)
- Tanggal khas Zan (Masehi + Jawa/Weton + Hijriah)
- Jadwal sholat berikutnya Surabaya
- OG Share untuk WA

## Agent
- Windows: `agent-windows.ps1`
- Mac: `agent-mac.sh`

## Deploy
Static site. Bisa deploy ke Vercel / Cloudflare Pages / Nginx VPS dan point subdomain `zancheck.zandev.id` ke situ.

## Cara Pakai
1. Buka web
2. Jalankan agent di laptop target → dapat JSON
3. Upload JSON → dapat skor + rekomendasi part
