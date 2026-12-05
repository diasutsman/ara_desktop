---
name: manual-testing-handover
description: Mandatory structured manual testing handover format required at the end of every ara_desktop engineering task, even when all automated tests and E2E videos pass.
---

# Manual Testing Handover Standard (`ara_desktop`)

Always include a concrete, step-by-step manual testing guide at the end of every task response so the developer or QA can immediately validate native OS behavior (WebView2 GPU texture, camera/mic, Win32 kiosk hooks, Word/PPT switching, SEB protocol handoff).

---

## Required Template

```markdown
### Panduan Manual Testing (Langkah Demi Langkah)

> Meskipun seluruh test otomatis (Analyze + Unit + Integration + Visual E2E Video) sudah **PASS 100%**, lakukan verifikasi manual singkat berikut sebelum build release/commit:

1. **Jalankan Aplikasi (Desktop Windows / macOS)**
   - Command: `fvm flutter run -d windows` (atau jalankan hasil build release `build\windows\x64\runner\Release\ara_desktop.exe`).
   - **Ekspektasi**: Loading screen `ARA Assessment` tampil identik (tidak ada perubahan warna/layout/posisi tombol), lalu portal `https://ara-assessment.com/assess` terbuka mulus tanpa layar putih/blank.

2. **Verifikasi UI Parity & Performa Responsivitas**
   - Arahkan mouse dan klik menu `Utilities`, `Refresh`, dan `Force Kamera` di top bar `30px` (`#2B2B2B`).
   - Cek Task Manager (CPU & RAM): saat idle di portal atau menggoyangkan kursor cepat, penggunaan CPU rendah dan scroll/interaksi halaman halus (60 FPS).
   - **Ekspektasi**: Tampilan 100% sama persis seperti sebelumnya, zero flicker, zero lag saat hover/scroll.

3. **Verifikasi Mode Ujian, Office Switching & Watchdog**
   - Masuk ke halaman ujian (atau tekan `Ctrl+Shift+F12` -> pilih `Kunci: Mode Ujian`).
   - Pastikan badge `MODE UJIAN AKTIF` muncul di kanan atas **tanpa** WebView berkedip atau reload.
   - Klik `Utilities` -> `Microsoft Word` / `Microsoft PowerPoint`, ketik di dokumen selama 5–10 detik, lalu kembali ke ARA Assessment.
   - **Ekspektasi**: Word/PPT tetap diizinkan mulus tanpa lonjakan CPU watchdog; aplikasi terlarang tetap langsung diblokir dengan banner merah.

4. **Verifikasi Integrasi SEB (`seb://` / `sebs://` / `.seb`)**
   - Klik tautan `.seb` atau `sebs://` di portal (jika tersedia), atau uji buka `ARA_Assessment.seb`.
   - **Ekspektasi**: Jika Safe Exam Browser terinstal di PC, SEB langsung terbuka; jika belum terinstal, muncul notifikasi SnackBar informatif tanpa mengubah tampilan atau memutus sesi ARA Assessment.

5. **Verifikasi Log & Tidak Ada Duplicate Violation**
   - Cek `%LOCALAPPDATA%\ARA Assessment\logs\ara_YYYY-MM-DD.log` — tidak ada spam `console.log` berlebih pada build release, dan pelanggaran ujian hanya tercatat 1x per kejadian (bukan dobel).
```

Adjust specific steps to match the exact scope of each task while always keeping concrete commands, expected outcomes, and zero-UI-regression checks.
