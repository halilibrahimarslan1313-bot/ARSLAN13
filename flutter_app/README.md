# CİM Enerji Flutter uygulaması

Flutter/Dart mobil uygulaması. Kullanıcı cihazından DXF seçer; harita dosya yüklenene kadar görünmez. ESP32 ile HTTP/JSON üzerinden yerel Wi-Fi haberleşmesi yapar.

## Gereksinimler ve çalıştırma

- Flutter 3.41+ ve Dart 3.11+
- Android Studio/Android SDK veya iOS için macOS/Xcode

Bu kaynak klasöründe platform üretim dosyaları yok. İlk kurulumda Flutter ile Android/iOS iskeletini üret, sonra Dart kaynaklarını kopyala:

```sh
flutter create --platforms=android,ios --org=com.cimenerji --project-name=cim_enerji_app cim_enerji_native
cp flutter_app/pubspec.yaml cim_enerji_native/pubspec.yaml
cp flutter_app/lib/main.dart cim_enerji_native/lib/main.dart
cp flutter_app/test/dxf_reader_test.dart cim_enerji_native/test/dxf_reader_test.dart
cd cim_enerji_native
flutter pub get
flutter run
```

Bağımlılıklar: `file_picker` dış dosyaları seçmek ve JSON yedeği kaydetmek için; `shared_preferences` oturum ve panel durumlarını cihazda saklamak için kullanılır.

GitHub Actions iş akışı, her `push` ve manuel `workflow_dispatch` çalıştırmasında aynı platform iskeletini geçici olarak üretir, release APK derler ve `cim-enerji-release-apk-*` artifact'i olarak yükler. Actions sekmesindeki tamamlanmış çalışmanın **Artifacts** bölümünden indirilebilir.

## Wi-Fi/ESP32 API sözleşmesi

Telefonu `ESP32_Ustoz_AP` ağına bağla. Uygulama varsayılan `http://192.168.4.1` adresine gider:

- `GET /api/v1/status`: `connected`, `deviceId`, `batteryPercent`, `leftMotorConnected`, `rightMotorConnected`, `brushMotorConnected`, `frontLaserClear`, `rearLaserClear` alanlı JSON.
- `POST /api/v1/commands`: `{"command":"forward","speed":"medium","leaseMs":5000}`. Komutlar: `stop`, `resume`, `forward`, `reverse`, `left_forward`, `left_reverse`, `right_forward`, `right_reverse`. Hızlar: `max`, `medium`, `low`. Firmware, lease süresi bittiğinde motorları durdurmalıdır.
- `GET /api/v1/sync?after=<cursor>`: `{"cursor":"...","records":[{"row":1,"panel":4,"status":"fault","temperatureC":71.4,"thermalPngBase64":"..."}]}`. Sıra/panel numaraları 1 tabanlıdır.

Android açık HTTP AP trafiği için `android/app/src/main/AndroidManifest.xml` içinde `<uses-permission android:name="android.permission.INTERNET"/>` ve `<application android:usesCleartextTraffic="true">` gerekir. Wi-Fi SSID taraması/katılımı Android ayarlarından yapılır; uygulama API isteği başarılı olunca bağlantıyı gösterir. DWG algılanır; çizimi işlemek için DXF olarak dışa aktarılmalıdır.

Not: `flutter run` için yukarıdaki platform iskeleti adımı gereklidir. Buradaki çalışma ortamında Flutter SDK indirimi başarısız olduğundan Android paketini derleyip çalıştırarak doğrulayamadım.

## Test

```sh
flutter test
flutter analyze
```
