# MonitorPro

Kontrol resolusi/HiDPI, brightness, dan night mode (warm + dim) untuk macOS —
satu binary kecil yang sekaligus jadi **app menu bar** dan **CLI**. Dibuat dari
ide-ide inti BetterDummy/BetterDisplay, tapi dipangkas supaya gampang dioprek
sendiri.

> **Penting sebelum pertama kali pakai:** gamma hanya satu tabel global per
> display. Kalau **BetterDisplay / f.lux / Night Shift** sedang mengubah gamma,
> baseline MonitorPro ikut “kotor” (di mesin uji sempat tertangkap peak ≈ 0.59,
> bukan 1.00). Quit app tersebut dulu, lalu jalankan
> `mpro gamma recapture main` sebelum menyalakan night mode.

```
MonitorPro/
├── build.sh                  # build pakai swiftc (tanpa Xcode project)
├── Makefile                  # make / make run / make cli / make clean
├── Info.plist                # bundle id local.monitorpro, LSUIElement (menu bar only)
├── Sources/
│   ├── PrivateAPI.h          # deklarasi minimal CGVirtualDisplay (private API)
│   ├── main.swift            # dispatch: ada argumen → CLI, tanpa argumen → app
│   ├── CLI.swift             # semua perintah terminal
│   ├── Core/
│   │   ├── Displays.swift    # enumerasi display, daftar mode, ganti mode, mirror
│   │   ├── SettingsStore.swift   # simpan setting per-display (JSON di UserDefaults)
│   │   ├── Gamma.swift       # brightness software + warm tint lewat gamma table
│   │   ├── DDC.swift         # DDC/CI (IOAVService private API) + DisplayServices
│   │   ├── HardwareBrightness.swift  # pilih backlight asli vs gamma
│   │   ├── DisplayController.swift   # gabungkan setting → aksi nyata
│   │   └── VirtualDisplays.swift     # CGVirtualDisplay untuk HiDPI custom
│   └── App/
│       ├── AppDelegate.swift # status item, menu, observer, login item
│       └── ControlsWindow.swift      # control panel AppKit (slider)
└── build/MonitorPro.app      # hasil build
```

---

## Build & jalankan

Butuh **Xcode Command Line Tools** (`swiftc`). Tidak perlu Xcode penuh.

```bash
cd MonitorPro
./build.sh              # atau: make
open build/MonitorPro.app   # app menu bar (tanpa argumen)
```

Ikon aplikasi dibuat otomatis oleh `Tools/make_icon.swift` (emoji 🖥️ + ✨ di
gradien indigo→violet) dan di-cache di `build/AppIcon.icns`.

Untuk memasang ke `/Applications`:

```bash
make install            # build + salin ke /Applications/MonitorPro.app
```

`make install` menutup instance yang sedang jalan dulu (lewat AppleEvent, atau
`pkill` bila perlu), lalu menyalin build terbaru. Buka lagi app-nya setelah itu.

### Menggantikan BetterDisplay

MonitorPro bisa menjadi satu-satunya app display control:

1. `make install` → `/Applications/MonitorPro.app`.
2. Pindahkan `BetterDisplay.app` ke Trash (jangan langsung hapus) supaya bisa
   dipulihkan.
3. Pastikan tidak ada helper/login item BetterDisplay yang tersisa.
4. Kalau baseline gamma pernah tercemar BetterDisplay/f.lux, saat tabel sudah
   netral jalankan:

```bash
mpro gamma recapture main
```

Baseline gamma MonitorPro disimpan terpisah, jadi menghapus BetterDisplay tidak
menghilangkan setting MonitorPro.

CLI memakai binary yang sama:

```bash
BIN="build/MonitorPro.app/Contents/MacOS/MonitorPro"
"$BIN" list
```

Tips: bikin alias biar enak.

```bash
echo 'alias mpro="/Users/kamu/.../MonitorPro/build/MonitorPro.app/Contents/MacOS/MonitorPro"' >> ~/.zshrc
```

Kalau mau muncul otomatis saat login, buka menu app → **Launch at login**.
Untuk hasil paling stabil, pindahkan `MonitorPro.app` ke `/Applications`
dulu, lalu nyalakan opsi itu.

Soal ukuran: binary ±300 KB dan app menganggur sekitar 13–20 MB RAM (mayoritas
AppKit, bukan kode kita). Tidak ada polling timer; kerja hanya dilakukan saat
ada perubahan/notifikasi.

---

## CLI

```
mpro list [status]                 # daftar display (status = plus setting tersimpan)
mpro modes main                    # daftar mode yang bisa dipilih
mpro set main 2560x1440            # ganti ke HiDPI 2560×1440
mpro set main 3840x2160 --low      # native 4K tanpa scaling
mpro brightness main 60            # 60%
mpro brightness all 45 --software  # paksa lewat gamma
mpro night main on --kelvin 3200 --intensity 60 --dim 80
mpro night main on --layers warmth        # warmth saja (tanpa dim)
mpro night main on --layers dim           # dim saja (tanpa warm)
mpro night main on --layers none          # siapkan nilai tapi tanpa filter
mpro night main on --no-warmth            # cara singkat mematikan layer warmth
mpro night main off
mpro reset main                    # default: brightness hardware saat ini, night off
mpro mirror 1 off                  # lepas mirror
mpro ddc read main                 # baca VCP 0x10 mentah
mpro ddc set main 25               # tulis DDC langsung (tes hardware)
mpro gamma recapture main          # ambil ulang gamma "asli"
mpro gamma read main               # cek peak tabel gamma (1.00 = bersih)
mpro vdisplay create 2880x1620 --scale 2          # virtual HiDPI, hidup selama perintah
mpro vdisplay create 2880x1620 --scale 2 --mirror main --persist
mpro vdisplay list
mpro vdisplay clear                # hapus definisi virtual yang tersimpan
```

**Selector display:** `main`, `all`, angka ID (lihat `list`), atau potongan nama
(mis. `mpro set mi 2560x1440`).

**Mode HiDPI vs low:** default `set` memilih HiDPI. `--low` memilih mode
non-HiDPI. `--refresh 60` memilih refresh terdekat.

---

## App menu bar

Klik ikon layar di menu bar:

- **Control Panel…** — slider brightness (1% granular, tick tiap 5%), warmth,
  strength, dim, reset.
- **Resolution** — daftar mode HiDPI dan low-res per display.
- **Brightness** — tombol **−5% / +5%** dan pilihan **kelipatan 5%** (5…100%),
  plus control panel untuk 1%.
- **Night mode** — toggle cepat.
- **Night filter layers** — atur layer **warmth** dan **dim** secara terpisah:
  on/off, suhu (2000–6500K), strength, dan besar dim.
- **Virtual HiDPI displays** — preset 2560×1440 / 3840×2160, atau custom.
- **Mirror main display to this** — jadikan virtual display sebagai master,
  display fisik mirror ke situ.
- **Launch at login**, **Refresh**, **Quit**.

Setting disimpan per display (nama + vendor + model + serial), jadi tetap
dikenali setelah kabel dicabut-pasang.

---

## Cara kerjanya (dan bagian yang bisa dioprek)

### 1. Resolusi / HiDPI — `Core/Displays.swift`

- `CGDisplayCopyAllDisplayModes` + opsi
  `kCGDisplayShowDuplicateLowResolutionModes` supaya mode HiDPI yang biasanya
  disembunyikan ikut terlihat.
- Mode dianggap HiDPI kalau `pixelWidth > width` (render 2× lalu di-downscale).
- Ganti mode lewat `CGBeginDisplayConfiguration` →
  `CGConfigureDisplayWithDisplayMode` → `CGCompleteDisplayConfiguration`.
- Ganti mode mereset tabel gamma. Kalau mode diganti dari CLI, CLI tidak
  memasang gamma sendiri; ia meminta app menu bar menerapkan ulang, sehingga
  night mode tetap aktif setelah perintah selesai.
- Daftar mode dibaca **lazy** dan di-cache, jadi refresh rutin (wake, buka
  menu) tidak membaca ulang semua mode.

Mau menambah/mengubah daftar di menu? Edit `menuModes(_:)` (filter tinggi,
lebar minimum, refresh minimum).

### 2. Brightness — `Core/HardwareBrightness.swift`

Urutan yang dipakai:

1. **Apple DisplayServices** (`DisplayServicesGetBrightness/SetBrightness`)
   untuk display bawaan / Apple.
2. **DDC/CI** untuk monitor eksternal (`IOAVService*`, VCP `0x10`).
3. **Gamma table** kalau dua-duanya tidak tersedia.

DDC di `Core/DDC.swift` memakai private API Apple Silicon
(`IOAVServiceCreateWithService`, `IOAVServiceReadI2C`,
`IOAVServiceWriteI2C`), dicari lewat `dlopen`/`dlsym`, lalu dipetakan ke
`DCPAVServiceProxy` berdasarkan `ProductAttributes` (vendor, product, nama).
Protokol paketnya sama dengan MonitorControl:

```
tulis: [0x84, 0x03, vcp, hi, lo, checksum]   chip 0x37, data address 0x51
baca : [0x82, 0x01, vcp, checksum]           reply checksum seed 0x50
```

Kalau monitor tidak merespons DDC, otomatis jatuh ke gamma. Di menu akan
tertulis `Hardware (DDC)` atau `Software (gamma table)`.

### 3. Night mode — `Core/Gamma.swift`

- Gamma table asli (256 entri) diambil sekali lewat
  `CGGetDisplayTransferByTable`, disimpan sebagai **baseline** per display.
- Warm tint dihitung dari suhu warna (aproksimasi black-body Tanner Helland),
  dinormalisasi ke 6500K, lalu dicampur sesuai `intensity`.
- Night mode punya **dua layer independen**:
  - **Warmth** — `nightWarmthEnabled`, `nightKelvin`, `nightIntensity`.
  - **Dim** — `nightDimEnabled`, `nightDim` (0.3–1.0).
- Dim akhir = baseline × `nightDim` (kalau layer dim aktif) × brightness
  (kalau brightness-nya software).
- Semua ditulis dengan `CGSetDisplayTransferByTable`.

Layer bisa diatur dari menu **Night filter layers**, dari checkbox di control
panel, atau lewat CLI `--layers warmth|dim|both|none`
(`--no-warmth` / `--no-dim` untuk mematikan satu layer).

Karena gamma itu display-level dan **reset saat ganti mode / bangun tidur**,
app memasang observer (`didChangeScreenParameters`, wake) dan menerapkan ulang.

> **Kenapa perlu app menu bar?** Di macOS, tabel gamma terikat ke proses yang
> memasangnya dan **hilang begitu proses itu keluar**. Karena itu perintah CLI
> yang meninggalkan efek gamma (`night on`, `brightness --software`, atau
> `set` saat night aktif) otomatis menjalankan `MonitorPro.app` supaya efeknya
> bertahan. App yang sudah jalan juga menerima notifikasi saat CLI mengubah
> setting, lalu menerapkannya ulang.
>
> Pakai `--no-launch` kalau tidak ingin app dinyalakan; efek gamma akan hilang
> begitu CLI selesai (setting tetap tersimpan). Cek tabel gamma dengan
> `mpro gamma read main` — peak 1.00 berarti netral, <1.00 berarti ada
> dimming/warmth.

> Kalau gamma terlihat “bertumpuk” dengan app lain (f.lux, Night Shift,
> BetterDisplay), jalankan `mpro gamma recapture main` **setelah** app lain
> dimatikan / fitur warming-nya dimatikan.

### 4. Virtual display — `Core/VirtualDisplays.swift`

Memakai `CGVirtualDisplay` (private API, deklarasi di `Sources/PrivateAPI.h`):

- Ukuran logical + `hiDPI = 1` → macOS render 2× lalu downscale.
- Mode ladder dibuat otomatis (1280…lebar yang diminta), jadi satu virtual
  display bisa langsung dipakai di beberapa ukuran “looks like”.
- Batas aman: `width × scale ≤ 8192` dan `height × scale ≤ 8192`.
- Virtual display hanya hidup selama proses. `--persist` menyimpannya agar
  dibuat ulang oleh app menu bar saat launch; `vdisplay clear` menghapusnya.
- Mirror: display fisik di-mirror **ke** virtual display (virtual = master).
  Saat quit, mirror dilepas dulu supaya resolusi fisik pulih.

---

## Soal “ideal 220 dpi” di monitor 4K 27″

PPI fisik panel **tidak bisa diubah software**. 4K (3840×2160) di 27″ ≈
**163 ppi**. Angka 220 ppi itu kelas 5K 27″ (≈218 ppi).

Yang bisa diatur adalah **skala render**:

| “Looks like” | Render | Efek |
|---|---|---|
| 1920×1080 | 3840×2160 | 2× Retina murni, UI paling besar |
| 2304×1296 | 4608×2592 | teks sedang, ruang kerja lebih lega |
| 2560×1440 | 5120×2880 | paling sering dipakai di 4K 27″ |
| 3008×1692 | 6016×3384 | ruang kerja luas, teks lebih kecil |

Di mesin uji, monitor sudah punya mode HiDPI native sampai
**3360×1890** (render 6720×3780). Untuk “220 dpi look”, pilihan realistis:
**2560×1440 HiDPI** (default nyaman) atau **2304×1296 HiDPI** (teks lebih
tajam secara persepsi). Kalau butuh ukuran yang tidak ada di daftar, buat
virtual display dengan ukuran itu.

### Pilihan favorit di mesin ini

Menu **Resolution** sekarang punya grup **★ Favorit** di paling atas:

| Mode | Render internal | Catatan |
|---|---|---|
| **3360×1890 HiDPI** | 6720×3780 | supersampling ~1.75× dari 4K; paling tajam, beban GPU paling tinggi |
| **3008×1692 HiDPI** | 6016×3384 | hampir sama tajam, lebih ringan |
| 2560×1440 HiDPI | 5120×2880 | seimbang |
| 2304×1296 HiDPI | 4608×2592 | paling ringan, teks paling besar |

Keduanya sudah native di monitor (tidak perlu virtual display). Angka 220 ppi
tetap tidak bisa dicapai secara fisik di panel 163 ppi; yang Anda dapatkan
adalah **efek ketajaman mendekati native** karena macOS merender 2× lalu
men-downscale ke panel.

---

## Konflik yang perlu diketahui

- **BetterDisplay / BetterDummy** yang sedang jalan bisa berebut gamma dan
  DDC. Cara aman:
  1. Quit BetterDisplay (atau matikan brightness/warm/“software dimming”-nya).
  2. `mpro gamma recapture main`
  3. Baru nyalakan night mode / brightness software.
  Status CLI akan memberi peringatan otomatis kalau BetterDisplay terdeteksi.
- **Night Shift** macOS juga mengubah gamma. Pilih salah satu.
- **HDR** bisa mematikan efek gamma; night mode bekerja paling baik di SDR.
- Beberapa monitor butuh **DDC/CI diaktifkan** di OSD-nya.
- Perubahan gamma tidak memengaruhi screenshot, tapi memengaruhi tampilan
  semua app.
- Private API (`CGVirtualDisplay`, `IOAVService`, `DisplayServices`) tidak
  dijamin stabil antar versi macOS. Semua akses dibungkus supaya kalau simbol
  hilang, fitur terkait saja yang mati (fallback ke gamma / nonaktif).

---

## Troubleshooting

| Gejala | Coba |
|---|---|
| Layar terlalu gelap / aneh setelah keluar | `mpro reset all`, lalu `mpro gamma recapture all` |
| Night mode dari CLI hilang sendiri | app menu bar otomatis dinyalakan; cek `mpro gamma read main`; jangan pakai `--no-launch` |
| Brightness tidak berubah | cek `mpro ddc read main`; kalau “no response”, pakai `--software` |
| Mode HiDPI tidak muncul | pastikan pakai `mpro modes`, bukan menu Displays macOS |
| Virtual display tidak bisa dibuat | kurangi ukuran; `width×2` / `height×2` harus ≤ 8192 |
| Setting lama mengganggu | `defaults delete local.monitorpro.settings` lalu jalankan ulang |
| App tidak muncul di menu bar | pastikan `LSUIElement` benar dan app dijalankan tanpa argumen |

---

## Reset total

```bash
BIN="build/MonitorPro.app/Contents/MacOS/MonitorPro"
"$BIN" vdisplay clear
"$BIN" reset all
defaults delete local.monitorpro.settings
pkill -f MonitorPro.app/Contents/MacOS/MonitorPro || true
```
