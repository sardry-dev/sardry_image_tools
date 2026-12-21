# sardry_image_tools

sardry の画像添付前処理をまとめた Flutter プラグインです。
画像メタデータ（EXIF / XMP / IPTC / コメント等）のロスレス除去、HEIC 判定、
OS の画像デコーダを使った HEIC → JPEG 変換、静止画の自動リサイズ、
添付ファイルの前処理を提供します。

## Android ネイティブ実装

Android 向けの Flutter プラグインとして、HEIC → JPEG 変換のネイティブ実装を
このライブラリ側に含みます。

- `android/src/main/kotlin/com/tomadoi/app/sardry_image_tools/SardryImageToolsPlugin.kt`
  - プラグイン登録時に `ImageChannel` を生成し、エンジン破棄時に `dispose()` します。
- `android/src/main/kotlin/com/tomadoi/app/sardry_image_tools/ImageChannel.kt`
  - Android 標準の `ImageDecoder` で HEIC を正立済み・EXIF なしの JPEG に変換します。
- MethodChannel 名: `com.tomadoi.app.sardry/image`
- メソッド名: `convertHeicToJpeg`
  - 引数: `bytes`（HEIC のバイト列）、`quality`（JPEG 品質、既定 90）
  - 戻り値: JPEG のバイト列、変換できない場合は `null`

iOS のネイティブ実装は未提供です。iOS では `OsHeicToJpegConverter` が
`MissingPluginException` 等を捕捉して警告ログを出し、`null` にフォールバックするため、
呼び出し側は未変換 HEIC として安全に扱えます。Android / iOS 以外のプラットフォームでは
チャネルを呼ばず即座に `null` を返します。

## 公開 API

`package:sardry_image_tools/sardry_image_tools.dart` から以下を export します。

- `isHeicBytes(Uint8List bytes, {String? fileName})`
  - マジックバイト（ISO BMFF の `ftyp` ブランド）で HEIC / HEIF を判定します。
    判定できない場合のみファイル名の拡張子にフォールバックします。
- `replaceExtensionWithJpg(String fileName)`
  - ファイル名の拡張子を `.jpg` に置き換えます。
- `SanitizeResult` / `stripImageMetadataKeepingOrientationWithResult(Uint8List bytes)`
  - JPEG / PNG / WebP のメタデータを同期的に除去し、結果を `SanitizeResult`
    （`bytes` と `failed`）で返します。回転情報（EXIF Orientation の 2..8）だけは
    最小限の EXIF として残します。非対応データは `failed: false` で元のバイト列を返し、
    対応画像の解析に失敗した場合は `failed: true` で元のバイト列を返します。
- `stripImageMetadataKeepingOrientation(Uint8List bytes)`
  - `stripImageMetadataKeepingOrientationWithResult(bytes).bytes` を返す互換 API です。
    対応外・破損データは元のバイト列をそのまま返します。
- `sanitizeImageMetadataWithResult(Uint8List bytes)`
  - `stripImageMetadataKeepingOrientationWithResult` を別 isolate で実行する非同期版です。
    非対応画像は isolate を使わず即座に返します。
- `sanitizeImageMetadata(Uint8List bytes)`
  - `sanitizeImageMetadataWithResult(bytes)` の `.bytes` を返す互換 API です。
- `RawAttachment` / `PreparedAttachment` / `prepareAttachments`
  - 添付ファイルの前処理です。非 HEIC はメタデータ除去、HEIC は変換を試みて
    成功時に `.jpg` リネームとメタデータ除去を行います。未変換 HEIC がある場合は
    `confirmUnconvertedHeic` を 1 回呼び、承認なら未変換 HEIC も含めて返し、拒否なら除外します。
    対応画像のメタデータ除去に失敗したファイルがある場合は警告を出し、
    `confirmMetadataStripFailed` を 1 回呼びます。承認なら未サニタイズのまま元の順序で
    含め、拒否なら除外します。
- `kDefaultMaxImageDimension` / `kDefaultResizeJpegQuality` / `kDefaultMaxResizePixels`
  - 自動リサイズの既定値です。長辺の最大サイズ（2048px）、JPEG / WebP の
    再エンコード品質（85、指定値は 1..100 に clamp）、フルデコード前に
    スキップする最大ピクセル数（100,000,000）を定義します。
- `ResizeResult` / `resizeImageIfExceedsSync(Uint8List bytes, {int maxDimension = kDefaultMaxImageDimension, int quality = kDefaultResizeJpegQuality, int maxPixels = kDefaultMaxResizePixels})`
  - 静止画の JPEG / PNG / WebP の長辺が `maxDimension` を超える場合、アスペクト比を
    維持して縮小し、入力形式を維持して再エンコードします。EXIF Orientation は
    ピクセルへ反映して正立化し、再エンコード時には元の EXIF / GPS / XMP / IPTC /
    コメントに加え、PNG の tEXt / iTXt などのテキストメタデータと WebP の
    EXIF / XMP チャンクも残しません（ICC プロファイルは保持します）。
    `ResizeResult` は `bytes`・`resized`・`width`・`height` を返し、`width` /
    `height` は正立後の表示寸法です（Orientation 5..8 では幅と高さが入れ替わり、
    リサイズしない場合も同様です）。
    `maxDimension <= 0` または `maxPixels <= 0` は `ArgumentError` を投げます。
    `quality` は 1..100 に clamp されます。`maxDimension` 以下、APNG /
    アニメーション WebP、GIF、未変換 HEIC、非画像・破損データ、リサイズが
    必要な場合の `maxPixels` 超過時はデコードせず元のバイト列を `resized: false`
    で返します（同期版は黙ってフォールバックします）。
- `resizeImageIfExceeds(Uint8List bytes, {int maxDimension = kDefaultMaxImageDimension, int quality = kDefaultResizeJpegQuality, int maxPixels = kDefaultMaxResizePixels, ImageToolsWarningLogger? onWarning})`
  - `resizeImageIfExceedsSync` を別 isolate で実行する非同期版です。対象外・
    リサイズ不要な画像は isolate を起動せず即座に返します。破損データ・サイズ
    取得不能・リサイズが必要な場合の `maxPixels` 超過・リサイズ失敗・前処理の
    想定外例外時は元のバイト列を `resized: false` で返し、`onWarning` で警告を
    通知します。リサイズ不要な小画像は `maxPixels` が低くても警告しません。
- `HeicToJpegConverter` / `ImageToolsWarningLogger` / `OsHeicToJpegConverter`
  - `OsHeicToJpegConverter` は MethodChannel
    (`com.tomadoi.app.sardry/image` / `convertHeicToJpeg`) で OS の HEIC 変換を呼び出します。
    Android / iOS 以外では即座に `null` を返します。チャネル名・メソッド名・
    プラットフォーム判定・警告ロガーを注入できます。

## テスト

```bash
flutter pub get
dart format --output=none --set-exit-if-changed lib test
flutter analyze
flutter test
```

テスト用の画像フィクスチャは `test/fixtures/` にあります。

## ライセンス

MIT License。詳細は [LICENSE](LICENSE) を参照してください。
