import Foundation

/// Arayüz dili. Sıra: Ayarlar'daki seçim → sistem dili (Türkçe değilse İngilizce).
enum Lang {
    static let key = "language"

    static var current: String {
        if let o = UserDefaults.standard.string(forKey: key), o == "tr" || o == "en" { return o }
        return Locale.preferredLanguages.first?.hasPrefix("tr") == true ? "tr" : "en"
    }

    static var locale: Locale { Locale(identifier: current == "tr" ? "tr_TR" : "en_US") }

    static var appName: String { current == "tr" ? "SüpürMac" : "SupurMac" }
}

/// Türkçe metni anahtar olarak alır; İngilizce seçiliyse çevirisini döndürür.
/// Biçim yer tutucuları: %@ metin, %ld tamsayı.
func L(_ tr: String, _ args: CVarArg...) -> String {
    let base = Lang.current == "en" ? (English.table[tr] ?? tr) : tr
    return args.isEmpty ? base : String(format: base, locale: Lang.locale, arguments: args)
}

enum English {
    static let table: [String: String] = [
        // Uygulama
        "SüpürMac": "SupurMac",
        "Temizle": "Clean",
        "Uygulamalar": "Apps",
        "Analiz": "Analyze",
        "Önbellek, günlük ve geliştirici artıkları": "Caches, logs and developer leftovers",
        "Uygulamaları artıklarıyla birlikte kaldırın": "Uninstall apps with their leftovers",
        "Diskte yer kaplayan klasörleri bulun": "Find the folders taking up disk space",
        "Dil": "Language",
        "Sistem dili": "System language",
        "Ayarlar": "Settings",
        "Disk Erişimini Aç": "Open Disk Access",
        "Tam Disk Erişimini Aç": "Open Full Disk Access",
        "Kontrol Et": "Check",
        "Tamam": "OK",
        "Vazgeç": "Cancel",
        "Finder'da Göster": "Reveal in Finder",
        "Yolu Kopyala": "Copy Path",
        "Yenile": "Refresh",
        "Boş": "Empty",
        "Boş klasör": "Empty folder",
        "Okunuyor…": "Reading…",
        "%ld öğe daha göster": "Show %ld more",

        // Güvenlik
        "Güvenli": "Safe",
        "Gözden geçir": "Review",
        "Korunuyor": "Protected",
        "Yeniden oluşturulabilen önbellek veya günlük, varsayılan olarak seçili":
            "Regenerable cache or log, selected by default",
        "Hâlâ ihtiyaç duyduğunuz uygulama verisi veya geliştirme dosyaları olabilir":
            "May hold app data or development files you still need",
        "Bu öğe silinmez": "This item is never deleted",

        // Hatalar
        "Kilitli": "Locked",
        "root'a ait": "Owned by root",
        "Zaten yok": "Already gone",
        "İzin yok": "No permission",
        "Uygulama çalışıyor": "App is running",
        "Uygulama kapanmadı": "The app did not quit",

        // Temizle
        "Mac'inizi temizleyin": "Clean up your Mac",
        "Önbellekleri, günlükleri ve geliştirici artıklarını tarar.\nHiçbir şey siz onaylamadan silinmez.":
            "Scans caches, logs and developer leftovers.\nNothing is deleted until you confirm.",
        "Taramayı Başlat": "Start Scan",
        "Bazı önbellekler Tam Disk Erişimi olmadan okunamaz.": "Some caches can't be read without Full Disk Access.",
        "%@ bulundu": "%@ found",
        "Durdur": "Stop",
        "Temizleniyor": "Cleaning",
        "%@ temizlenebilir": "%@ cleanable",
        "%@ seçili": "%@ selected",
        "Seçim…": "Select…",
        "Önerilen": "Recommended",
        "Tümü": "All",
        "Hiçbiri": "None",
        "Tümünü daralt": "Collapse all",
        "Yeniden tara": "Scan again",
        "Yeniden Tara": "Scan Again",
        "Temizlenecek bir şey bulunamadı": "Nothing to clean",
        "%ld/%ld seçili": "%ld/%ld selected",
        "Çöp Sepeti'ne taşı (geri alınabilir)": "Move to Trash (can be undone)",
        "%@ Çöpe Taşı": "Move %@ to Trash",
        "%@ Kalıcı Sil": "Permanently Delete %@",
        "Bunu Bir Daha Temizleme": "Never Clean This",
        "%@ temizlendi": "%@ cleaned",
        "%ld öğe Çöp Sepeti'ne taşındı. Yer, Çöp Sepeti boşaltılınca açılır.":
            "%ld items moved to the Trash. The space is freed when you empty the Trash.",
        "%ld öğe kalıcı olarak silindi.": "%ld items permanently deleted.",
        "İşlem durduruldu.": "Stopped.",
        "Temizlenemeyenler (%ld)": "Not cleaned (%ld)",
        "Önbellekler aranıyor": "Looking for caches",
        "Taranıyor: %@": "Scanning %@",
        "Temizleniyor: %@": "Cleaning %@",
        "Uygulama çalışıyor, kapatınca temizleyin": "App is running, clean it after quitting",

        // Temizle: gruplar ve öğeler
        "Uygulama önbellekleri": "App caches",
        "Günlükler ve çökme raporları": "Logs and crash reports",
        "Geliştirici": "Developer",
        "Sistem": "System",
        "Çöp Sepeti": "Trash",
        "Çökme raporu verisi": "Crash report data",
        "npm günlükleri": "npm logs",
        "Xcode DerivedData": "Xcode DerivedData",
        "Xcode bir sonraki derlemede yeniden oluşturur": "Xcode rebuilds it on the next build",
        "iOS Simülatör önbellekleri": "iOS Simulator caches",
        "iOS Simülatör günlükleri": "iOS Simulator logs",
        "Cihaz bağlanınca yeniden oluşturulur": "Recreated when the device connects",
        "Xcode arşivleri": "Xcode archives",
        "Yayınlanmış sürümlerin arşivleri": "Archives of released builds",
        "npm önbelleği": "npm cache",
        "npm hazır derlemeleri": "npm prebuilds",
        "npx önbelleği": "npx cache",
        "pnpm deposu": "pnpm store",
        "Bun önbelleği": "Bun cache",
        "Yarn önbelleği": "Yarn cache",
        "Gradle önbelleği": "Gradle cache",
        "Cargo paket önbelleği": "Cargo package cache",
        "Go modül önbelleği": "Go module cache",
        "Android önbelleği": "Android cache",
        "Araç önbelleği; modeller gibi yeniden indirmesi uzun süren veriler olabilir":
            "Tool cache; may hold data that is slow to download again, such as models",
        "Mail ekleri": "Mail attachments",
        "Mail iletilerindeki ekler kaybolmaz, gerekince yeniden indirilir":
            "Attachments stay in your messages and download again when needed",
        "İndirilmiş hava duvar kâğıdı videoları": "Downloaded aerial wallpaper videos",
        "Kayıtlı uygulama durumları": "Saved app states",
        "Uygulamalar açılışta pencerelerini geri yükleyemez": "Apps can't restore their windows at launch",
        "Kalıcı olarak silinir, geri alınamaz": "Deleted permanently, can't be undone",

        // Uygulamalar
        "Ada göre": "By name",
        "Boyuta göre": "By size",
        "Son kullanıma göre": "By last use",
        "Ara": "Search",
        "Uygulamalar bulunuyor": "Finding apps",
        "%ld uygulama": "%ld apps",
        "açıldı %@": "opened %@",
        "hiç açılmadı": "never opened",
        "Bir uygulama seçin": "Choose an app",
        "Uygulama ve ~/Library'deki artıkları birlikte Çöp Sepeti'ne taşınır.":
            "The app and its leftovers in ~/Library move to the Trash together.",
        "Tüm konumları kontrol etmek için disk erişimi verin.": "Allow disk access to check every location.",
        "Uygulamanın kendisi": "The app itself",
        "Artıklar": "Leftovers",
        "Artık dosya bulunamadı": "No leftover files found",
        "Kullanıcı verisini de sil": "Also remove user data",
        "Kaldır (%@)": "Uninstall (%@)",
        "Yalnızca Verileri Temizle (%@)": "Clear Data Only (%@)",
        "%@ çalışıyor": "%@ is running",
        "%@ önce kapatılacak, sonra Çöp Sepeti'ne taşınacak. Kaydedilmemiş değişiklikler kaybolabilir.":
            "%@ will quit first, then move to the Trash. Unsaved changes may be lost.",
        "Kapat ve Kaldır": "Quit & Uninstall",
        "%@ kapatılıyor": "Quitting %@",
        "%@ kaldırılıyor": "Uninstalling %@",
        "%@ verileri temizleniyor": "Clearing data for %@",
        "%@ kaldırıldı": "%@ uninstalled",
        "%@ verileri temizlendi": "Cleared data for %@",
        "%@ toplam · %ld artık Çöp Sepeti'ne taşındı": "%@ in total · %ld leftovers moved to the Trash",
        "Kaldırılamayanlar": "Couldn't remove",
        "Uygulama verisi": "App Support",
        "Önbellek": "Cache",
        "Tercihler": "Preferences",
        "Kapsayıcı": "Container",
        "Grup kapsayıcı": "Group Container",
        "Kayıtlı durum": "Saved State",
        "Web depolama": "HTTP Storage",
        "Web verisi": "WebKit Data",
        "Çerezler": "Cookies",
        "Günlük": "Logs",
        "Uygulama betikleri": "App Scripts",
        "Arka plan görevi": "Launch Agent",

        // Analiz
        "Uygulama": "App",
        "Gizli klasör": "Hidden folder",
        "Klasör": "Folder",
        "Video": "Video",
        "Görsel": "Image",
        "Ses": "Audio",
        "Arşiv": "Archive",
        "Disk görüntüsü": "Disk image",
        "Belge": "Document",
        "Diğer": "Other",
        "Bu klasör okunamadı. Sistem Ayarları'nda Tam Disk Erişimi'ni kontrol edin.":
            "This folder couldn't be read. Check Full Disk Access in System Settings.",
        "üst düzey sistem veya ana klasör, taşınmaz": "top-level system or home folder, not moved",
        "%@ Çöp Sepeti'ne taşındı": "Moved %@ to the Trash",
        "Çöp Sepeti'ne taşınsın mı?": "Move to Trash?",
        "Çöp Sepeti'ne Taşı": "Move to Trash",
        " ve %ld öğe daha": " and %ld more",
        "Tüm Disk": "Whole Disk",
        "Ana Klasör": "Home Folder",
        "Klasör Seç…": "Choose Folder…",
        "Konum": "Location",
        "Bu klasörü yenile": "Refresh this folder",
        "Kullanılan %@ / %@": "Used %@ of %@",
        "Boş %@": "Free %@",
        "Klasör boş": "Folder is empty",
        "Bir yıldan uzun süredir kullanılmadı": "Not used in over a year",
        "Aç": "Open",
        "Dosyayı Aç": "Open File",
        "Boyutlar ölçülüyor · %ld kaldı": "Measuring sizes · %ld left",
        "%ld öğe · toplam %@": "%ld items · %@ total",
        "Çift tıkla: aç · Sağ tık: Çöp Sepeti'ne taşı": "Double-click: open · Right-click: move to Trash",
        "Analiz Et": "Analyze",
        // Ayarlar
        "Genel": "General",
        "Değişiklik hemen uygulanır": "Applies immediately",
        "Temizlik": "Cleaning",
        "Önbellek silme": "Cache removal",
        "Yalnızca önbellekleri etkiler; uygulama kaldırma her zaman Çöp Sepeti'ni kullanır":
            "Affects caches only; uninstalling apps always uses the Trash",
        "Çöp Sepeti'ne taşı": "Move to Trash",
        "Çöp Sepeti boşaltılana kadar geri alınabilir": "Restorable until the Trash is emptied",
        "Kalıcı olarak sil": "Delete permanently",
        "Doğrudan silinir, Çöp Sepeti'nden geri alınamaz": "Deleted directly, can't be restored from the Trash",
        "Önbellekler kalıcı silinir": "Caches are deleted permanently",
        "Önbellekler Çöp Sepeti'ne taşınır (geri alınabilir)": "Caches move to the Trash (can be undone)",
        "Ayarlar'dan değiştirilebilir": "Change this in Settings",
        "Temizlikten hariç tutulanlar": "Excluded from cleaning",
        "Henüz hariç tutulan öğe yok": "No cleaning exclusions yet",
        "Temizlik listesinde bir öğeye sağ tıklayıp “Bunu Bir Daha Temizleme”yi seçin":
            "Right-click an item in the cleaning list and choose “Never Clean This”",
        "Buradaki öğeler her temizlikte atlanır": "These items are skipped every time you clean",
        "Adı “%@” olan tüm klasörler": "All folders named “%@”",
        "Sonraki temizlikte izin ver": "Allow in Next Cleanup",
        "“%@” Adlı Hiçbir Klasörü Temizleme": "Never Clean Any “%@” Folder",
        "Uygulama kaldırma": "Uninstalling",
        "Hızlı kaldırma": "Quick uninstall",
        "Sonuç penceresini atla, özeti alt satırda göster. Hata olursa ayrıntılar yine açılır.":
            "Skip the results window and show a summary at the bottom. Details still open if something fails.",
        "Sistem izinleri": "System Permissions",
        "Tam Disk Erişimi": "Full Disk Access",
        "Korumalı klasörlerdeki önbellekler ve artıklar taranır": "Protected folders are scanned for caches and leftovers",
        "Daha fazla önbellek ve artık bulmak için açın": "Turn on to find more caches and leftovers",
        "Sistem Ayarları'nı Aç": "Open System Settings",
        "Yeniden kontrol et": "Check again",
        // Artık türleri (genişletilmiş)
        "Çökme raporu": "Crash Report",
        "Eklenti": "Plug-in",
        "Sistem eklentisi": "System Plug-in",
        "Sistem görevi": "Launch Daemon",
        "Yapılandırma": "Configuration",
        "Sistem verisi": "System App Support",
        "Sistem önbelleği": "System Cache",
        "Sistem tercihleri": "System Preferences File",
        "Yardımcı araç": "Privileged Helper",
        "Sistem günlüğü": "System Logs",
        "Kurulum kaydı": "Installer Receipt",
        "Yönetici izni gerekebilir": "Admin permission may be needed",
        "Komut satırı aracıyla paylaşılıyor": "Shared with a command-line tool",
        "Aynı adlı bir komut satırı aracı bu klasörü kullanıyor; korunur": "A command-line tool with the same name uses this folder; kept",
    ]
}
