# SüpürMac / SupurMac

macOS temizlik aracı (SwiftUI). Tek uygulama; adı arayüz diline göre **SüpürMac** (Türkçe) ya da **SupurMac** (İngilizce) görünür.
A macOS cleanup utility (SwiftUI). One app, shown as **SüpürMac** in Turkish and **SupurMac** in English.

**[⬇ İmzalı ve onaylı sürümü indir / Download the signed, notarized build](https://github.com/SonerOzturk/SupurMac-Releases/releases/latest)**

## Bölümler / Sections

- **Temizle / Clean** — uygulama önbellekleri (sandbox kapsayıcıları ve Electron önbellekleri dahil), günlükler, geliştirici önbellekleri (Xcode, npm, Gradle, Cargo…), Çöp Sepeti. Her öğe silinecek dosyaların alt ağacıyla birlikte gösterilir; varsayılan olarak Çöp Sepeti'ne taşınır. Ayrıca proje derleme klasörleri (Unity `Library`, `.build`, `node_modules`, `.venv`…), simülatör sürümleri, eski Homebrew sürümleri, silinmiş uygulama artıkları, iki haftadan eski kurulum dosyaları ve sistem günlükleri bulunur; bunlar kendiliğinden seçilmez. Simülatör sistem önbelleği, sistem günlükleri ve simülatör sürümleri Çöp Sepeti'ne taşınamaz, kalıcı silinir.
- **Uygulamalar / Apps** — uygulamayı `~/Library` artıklarıyla birlikte kaldırır.
- **Analiz / Analyze** — klasör boyutlarını ölçer, gezinme ve Çöp Sepeti'ne taşıma.
- **Durum / Status** — işlemci, bellek, disk, ağ, pil ve ısı göstergeleri, en çok işlemci kullananlar ve sağlık puanı.
- **Optimize** — önce denetleyen bakım görevleri (önbellek yenileme, bozuk kayıtlar, DNS, bellek, Spotlight…) ve tek tık aksaklık düzeltmeleri.
- **Ayarlar / Settings** — dil, önbellek silme yöntemi, temizlikten hariç tutulanlar, hızlı kaldırma, Tam Disk Erişimi.

## Derleme / Build

```bash
./build.sh
```

`build/SupurMac.app` üretilir (macOS 14+, Xcode 16+). Ad-hoc imzalıdır. Görünen ad dile göre değişir: Türkçede **SüpürMac**, diğer dillerde **SupurMac** (Finder/Dock için sistem dili, menü ve pencere için Ayarlar'daki dil).

Tarayıcıyı arayüzsüz denemek için / Scanner report without the UI:

```bash
build/SupurMac.app/Contents/MacOS/SupurMac --scan
```

Bir uygulamanın bulunan artıklarını görmek için: `build/SupurMac.app/Contents/MacOS/SupurMac --remnants <ad>`

Bakım görevlerini hiçbir şey çalıştırmadan denetlemek için: `build/SupurMac.app/Contents/MacOS/SupurMac --optimize-check`

## Yönetici yardımcısı (isteğe bağlı)

Ayarlar → Sistem izinleri → **Yönetici yardımcısı → Kur**. macOS yönetici parolasını bir kez sorar ve şunları kurar:

- `/Library/PrivilegedHelperTools/local.supurmac.helper`: root'a ait küçük bir sh betiği; yalnızca `version`, `terminate PID [TERM|KILL]`, `flush-dns`, `purge`, `periodic`, `rebuild-spotlight`, `repair-permissions` komutlarını kabul eder. launchd, WindowServer, kernel_task gibi kritik süreçleri reddeder.
- `/etc/sudoers.d/supurmac`: yalnızca bu betiğin, yalnızca sizin kullanıcınız tarafından parolasız çalıştırılmasına izin veren tek satırlık bir kural (`visudo -c` ile doğrulanır).

Kurulduktan sonra Durum'daki root süreçleri ve Optimize'daki yönetici görevleri parola sormadan çalışır. Kurulu değilken bu işlemler her seferinde parola sorar. **Kaldır** düğmesi iki dosyayı da siler. `SupurMac --helper-script` betiğin içeriğini yazdırır.

