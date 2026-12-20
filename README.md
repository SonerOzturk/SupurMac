# SüpürMac / SupurMac

macOS temizlik aracı (SwiftUI). Türkçe paket **SüpürMac**, İngilizce paket **SupurMac**; aynı kod tabanı.
A macOS cleanup utility (SwiftUI). Turkish build **SüpürMac**, English build **SupurMac**; one codebase.

## Bölümler / Sections

- **Temizle / Clean** — uygulama önbellekleri (sandbox kapsayıcıları ve Electron önbellekleri dahil), günlükler, geliştirici önbellekleri (Xcode, npm, Gradle, Cargo…), Çöp Sepeti. Her öğe silinecek dosyaların alt ağacıyla birlikte gösterilir; varsayılan olarak Çöp Sepeti'ne taşınır.
- **Uygulamalar / Apps** — uygulamayı `~/Library` artıklarıyla birlikte kaldırır.
- **Analiz / Analyze** — klasör boyutlarını ölçer, gezinme ve Çöp Sepeti'ne taşıma.
- **Ayarlar / Settings** — dil, önbellek silme yöntemi, temizlikten hariç tutulanlar, hızlı kaldırma, Tam Disk Erişimi.

## Derleme / Build

```bash
./build.sh
```

`build/SüpürMac.app` ve `build/SupurMac.app` üretilir (macOS 14+, Xcode 16+). Ad-hoc imzalıdır.

Tarayıcıyı arayüzsüz denemek için / Scanner report without the UI:

```bash
build/SupurMac.app/Contents/MacOS/SupurMac --scan
```
