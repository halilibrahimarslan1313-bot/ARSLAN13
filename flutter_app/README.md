# CİM Enerji Flutter uygulaması

Flutter/Dart mobil uygulaması. Kullanıcı cihazından DXF seçer; harita dosya yüklenene kadar görünmez. ESP32 ile HTTP/JSON üzerinden yerel Wi-Fi haberleşmesi yapar.

## Gereksinimler ve çalıştırma

- Flutter 3.41+ ve Dart 3.11+
- Android Studio/Android SDK veya iOS için macOS/Xcode

Android ve iOS platform projeleri bu klasöre dahildir. Bağımlılıkları kurup uygulamayı çalıştırmak için bu dizinde `flutter pub get` ve `flutter run` komutlarını kullan.

Bağımlılıklar: `file_picker` dış dosyaları seçmek ve JSON yedeği kaydetmek için; `shared_preferences` oturum ve panel durumlarını cihazda saklamak için kullanılır.

GitHub Actions iş akışı, her `push` ve manuel `workflow_dispatch` çalıştırmasında testleri çalıştırır, release APK derler ve `cim-enerji-release-apk-*` artifact'i olarak yükler. Actions sekmesindeki tamamlanmış çalışmanın **Artifacts** bölümünden indirilebilir.

## Wi-Fi/ESP32 API sözleşmesi

Telefonu `ESP32_Ustoz_AP` ağına bağla. Uygulama varsayılan `http://192.168.4.1` adresine gider:

- `GET /api/v1/status`: `connected`, `deviceId`, `batteryPercent`, `leftMotorConnected`, `rightMotorConnected`, `brushMotorConnected`, `frontLaserClear`, `rearLaserClear` alanlı JSON.
- `POST /api/v1/commands`: `{"command":"forward","speed":"medium","leaseMs":5000}`. Komutlar: `stop`, `resume`, `forward`, `reverse`, `left_forward`, `left_reverse`, `right_forward`, `right_reverse`. Hızlar: `max`, `medium`, `low`. Firmware, lease süresi bittiğinde motorları durdurmalıdır.
- `GET /api/v1/sync?after=<cursor>`: `{"cursor":"...","records":[{"row":1,"panel":4,"status":"fault","temperatureC":71.4,"thermalPngBase64":"..."}]}`. Sıra/panel numaraları 1 tabanlıdır.

Android’de DXF dosyasına Dosyalar’dan dokunup CİM Enerji ile açabilir veya uygulamadaki Dosya Seç düğmesini kullanabilirsiniz. DXF, ASCII ve UTF-16 kodlamalarıyla okunur; DWG/DWF tanınır ancak çizim çevrimdışı olarak DXF’e dönüştürülmeden haritaya çevrilmez. Android açık HTTP AP trafiği için `android/app/src/main/AndroidManifest.xml` içinde `<uses-permission android:name="android.permission.INTERNET"/>` ve `<application android:usesCleartextTraffic="true">` gerekir. Wi-Fi SSID taraması/katılımı Android ayarlarından yapılır; uygulama API isteği başarılı olunca bağlantıyı gösterir.

DXF okuyucu ASCII ve UTF-16 dosyalarını; kapalı dikdörtgen `LWPOLYLINE`, `POLYLINE`, `SOLID`, `3DFACE`, panel konumları için `INSERT` ve `MASALAR`/`PANELLER` katmanlarındaki LINE tabanlı masa/panel ızgaralarını destekler. Android Dosyalar’dan açılan DXF arka planda kopyalanır, çözümleme ayrı isolate’ta yapılır ve yükleme sırasında ilerleme göstergesi görünür. İçe aktarma özeti masa, sıra ve toplam panel sayılarını ve her sıranın panel adedini listeler. Parser için 100.000 panelli çizim regresyon testi bulunur; okunamayan çizimlerde uygulama nedeni ekranda bildirir.

## Test

```sh
flutter test
flutter analyze
```
