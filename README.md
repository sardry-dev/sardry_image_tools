# sardry_image_tools

sardry の画像添付前処理をまとめた Flutter プラグインです。
画像メタデータ（EXIF / XMP / IPTC / コメント等）のロスレス除去（JPEG / PNG /
WebP / TIFF / SVG 対応）、HEIC 判定、OS の画像デコーダを使った HEIC → JPEG 変換、
静止画の自動リサイズ・WebP 変換、添付ファイルの前処理、画像切り抜きのコア
（座標モデル・エンジン・コントローラ）を提供します。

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
  - ファイル名の末尾の拡張子を `.jpg` に置き換えます。拡張子が無ければ付与します。
    パス区切り（`/` / `\`）より後ろのベース名先頭にある連続ドットは拡張子の
    区切りとみなさず、`.hidden` は `.hidden.jpg`、`..hidden` は
    `..hidden.jpg` になります。
- `replaceExtensionWithWebp(String fileName)`
  - ファイル名の末尾の拡張子を `.webp` に置き換えます。拡張子が無ければ付与し、
    パス区切りやドット始まりの隠しファイルも `replaceExtensionWithJpg` と
    同様に扱います（`.hidden` は `.hidden.webp`、`..hidden` は
    `..hidden.webp` になります）。
- `SanitizeResult` / `stripImageMetadataKeepingOrientationWithResult(Uint8List bytes)`
  - JPEG / PNG / WebP / TIFF / SVG のメタデータを同期的に除去し、結果を
    `SanitizeResult`（`bytes` と `failed`）で返します。回転情報（EXIF Orientation
    の 2..8）だけは最小限の EXIF として残します。
    - TIFF は Classic TIFF（Little/Big Endian、マルチページ IFD チェーン、タイル）
      を IFD ホワイトリスト方式で新規バッファに再構成し、EXIF / GPS / XMP / IPTC /
      Photoshop IRB / MakerNote / テキスト系タグを除去します。Orientation と ICC
      プロファイルは保持し、縮小サムネイル IFD は除外します。BigTIFF やカメラ RAW
      （CR2 / DNG / SubIFDs）、JPEG 圧縮（Compression=6/7・JPEGTables）等は失敗扱いです。
    - SVG は package:xml ベースの XML パーサで解析し、DOCTYPE 内部サブセットの
      一般実体宣言（外部実体を除く）を解決した上で、`<metadata>` / `rdf:RDF` /
      `sodipodi:namedview` / Illustrator メタデータ / `<title>` / `<desc>` /
      コメント / `inkscape:*`・`sodipodi:*` 等の属性を名前空間 URI も考慮して除去し、
      描画要素は保持します。
      `href` / `xlink:href`（XLink 名前空間に束縛された任意のプレフィックスを含む）
      および `style` 属性・`<style>` 要素内の `url(data:...)` の Data URI は
      Base64（パーセントエンコード・base64url・非パディングを含む）と
      パーセントエンコード/非 Base64（`data:image/svg+xml,...` 等）の両方に対応し、
      埋め込まれた JPEG / PNG / WebP / TIFF / SVG も再帰的にメタデータ除去します
      （再帰深度・要素ネスト深度の上限あり）。UTF-8 以外の XML 宣言や
      UTF-16 / UTF-32 BOM 付きの SVG は失敗扱いとし、元のバイト列を
      返します。
    - 非対応データは `failed: false` で元のバイト列を返し、対応画像の解析に失敗した
      場合は `failed: true` で元のバイト列を返します。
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
- `UploadImageResult` / `prepareImageForUploadSync(Uint8List bytes, {int? maxDimension = kDefaultMaxImageDimension, bool convertJpegAndPngToWebp = false, int quality = kDefaultResizeJpegQuality, int maxPixels = kDefaultMaxResizePixels})`
  - 静止画の JPEG / PNG / WebP を 1 パスで正立化・メタデータ除去・縮小し、
    必要に応じて JPEG / PNG を WebP に変換します。`UploadImageResult` は
    `bytes`・`resized`・`convertedToWebp`・`width`・`height` を返し、`width` /
    `height` は正立後の表示寸法です。
  - `convertJpegAndPngToWebp` が `true` の場合、JPEG は非可逆 WebP（VP8）、
    PNG は透過を保持する可逆 WebP（VP8L）に変換します。サイズ逆転ガードは
    なく、対象形式なら常に WebP を出力します。1 回のデコードで Orientation
    2..8 の正立化、EXIF / GPS / PNG テキストメタデータの除去（ICC は保持）、
    `Interpolation.average` による縮小、WebP 変換をまとめて行います。
  - 正立化・メタデータ除去・縮小・WebP 変換は処理対象になった場合にのみ
    実行されます。変換不要・リサイズ不要で元のバイト列を返す場合は元の
    メタデータが残ります（ただし `width` / `height` は正立後の表示寸法を
    返します）。
  - 変換要否は軽量なヘッダ判定で決め、不要な場合はフルデコードや isolate
    起動を行わず元のバイト列と正立後の寸法を返します。`maxDimension` が
    `null` の場合は縮小せず、`maxDimension == null` かつ
    `convertJpegAndPngToWebp == false` の場合は何もせず即座に返します
    （この即時返却時は `width` / `height` を取得せず `null` になります）。
    `maxDimension` が 0 以下（`null` を除く）または `maxPixels` が 0 以下なら
    `ArgumentError` を投げます。対象外（GIF・未変換 HEIC・非画像・空データ）・
    APNG・アニメーション WebP・破損データ・`maxPixels` 超過・例外時は元の
    バイト列を `resized: false, convertedToWebp: false` で返します。
- `prepareImageForUpload(Uint8List bytes, {int? maxDimension = kDefaultMaxImageDimension, bool convertJpegAndPngToWebp = false, int quality = kDefaultResizeJpegQuality, int maxPixels = kDefaultMaxResizePixels, ImageToolsWarningLogger? onWarning})`
  - `prepareImageForUploadSync` の非同期版です。ヘッダ判定はメイン isolate で
    行い、実際のデコード・変換が必要な場合のみ `Isolate.run` で実行します。
    破損データ・サイズ取得不能・`maxPixels` 超過・変換失敗・想定外例外時は
    元のバイト列を返し、`onWarning` で警告を通知します。警告文言は指定した
    リサイズ・WebP 変換の有無に応じた内容になります。元のバイト列を返す
    場合のメタデータ保持と即時返却時の `width` / `height` の扱いは同期版と
    同じです。
- `HeicToJpegConverter` / `ImageToolsWarningLogger` / `OsHeicToJpegConverter`
  - `OsHeicToJpegConverter` は MethodChannel
    (`com.tomadoi.app.sardry/image` / `convertHeicToJpeg`) で OS の HEIC 変換を呼び出します。
    Android / iOS 以外では即座に `null` を返します。チャネル名・メソッド名・
    プラットフォーム判定・警告ロガーを注入できます。

## 画像切り抜きコア

JPEG / PNG / WebP の静止画を対象にした切り抜き処理のコアです。UI ウィジェット
（`ImageCropStyle` / `ImageCropView`）は含みません。文字列・ダイアログ・ファイル I/O・
アプリ固有の依存は持ちません。

- 対応形式: JPEG / PNG / WebP の静止画。アニメーション WebP と APNG、破損コンテナは
  `isCroppableImage` が `false` を返し、呼び出し側でそのまま扱えるようにしています。
- EXIF Orientation を考慮し、`imageWidth` / `imageHeight` と切り抜き座標は
  正立後の画像空間（ピクセル座標は `toPixelRect` で取得）で扱います。
  JPEG はデコーダが向きを反映済みのため二重回転せず、PNG の eXIf チャンクと
  WebP の EXIF チャンクはコンテナから読み取って正立化します。
- `prepareImageForCrop` は正立済みで長辺が `maxDimension` 以下の画像をデコード・
  再エンコードせず、isolate も起動せずに元バイト列のまま返します。回転が必要
  （Orientation 2..8）または `maxDimension` を超える場合のみ isolate で
  デコード・正立化・縮小・再エンコードします。
- 入出力形式は常に入力形式（JPEG / PNG / WebP）を維持します。デコード・切り抜き・
  エンコードは `Isolate.run` で実行されます。
- デコード前のヘッダで既定 100 MP の画素上限を確認します（乗算オーバーフローを
  避けた判定）。`maxPixels <= 0` を指定すると `prepareImageForCrop` /
  `cropImageBytes` とも画素上限を無効化します。
- 再エンコード時は EXIF / GPS / カメラ情報や PNG の tEXt / iTXt などの
  テキストメタデータ、WebP の EXIF / XMP を明示的にクリアし、出力へ持ち越しません。

### 公開 API

`package:sardry_image_tools/sardry_image_tools.dart` から以下を export します。

- `CropHandle` / `CropAspectRatio` / `CropRect` / `PixelCropRect`
  - `CropRect` は正規化された `left` / `top` / `width` / `height`（0..1）を保持します。
  - `toPixelRect(imageWidth, imageHeight)`、`moveBy`、`resize`、
    `withAspectRatio`、`clampToUnit`、`copyWith` を提供します。
- `isCroppableImage(Uint8List bytes)`
  - マジックバイトとコンテナのチャンクヘッダだけを調べます。デコードは行いません。
    静止画の JPEG / PNG / WebP なら `true` を返し、APNG・アニメーション WebP・
    チャンクヘッダが破損または切り詰められたコンテナは `false` を返します。
- `prepareImageForCrop(Uint8List bytes, {int maxDimension, int quality, int maxPixels})`
  - 空データ・非対応形式・アニメーション画像・破損データ・画素上限超過を
    `ImageCropException`（`ImageCropErrorCode`）で報告します。`maxPixels` の
    既定は 100,000,000 で、0 以下を指定すると画素上限を無効化します。
  - 正立後の `imageWidth` / `imageHeight`、入力の `mimeType`、長辺
    `maxDimension` 以下（既定 2048）に縮小したプレビュー（`previewBytes`）を
    返します。`previewBytes` は入力形式と同じ形式です。
  - 正立済みかつ `maxDimension` 以下なら元バイト列をそのまま返します。その場合、
    元のメタデータは残ります。
- `cropImageBytes(Uint8List bytes, {required CropRect rect, int quality, int maxPixels, bool returnOriginalIfFull = true})`
  - 入出力形式は常に入力形式（JPEG / PNG / WebP）を維持します。
  - 選択範囲がピクセル丸め後に正立後の画像全体と一致し、`returnOriginalIfFull`
    が `true`（既定）の場合は、デコードせず元のバイト列をそのまま返し
    `CroppedImage.isOriginal` を `true` にします。この場合、元のコンテナ・
    メタデータがそのまま残るため、呼び出し側で `sanitizeImageMetadata` などの
    メタデータ除去と組み合わせるか、`returnOriginalIfFull: false` で
    再エンコードを強制してください（`isOriginal: false`）。
  - 再エンコード時は EXIF / GPS / PNG テキスト / WebP EXIF 等のメタデータを
    除去します。PNG は透過を保持し、WebP は非可逆（`quality` 既定 85）で
    透過を保持します。
  - `quality` は 0..100 に丸められ、`maxPixels` の既定は 100,000,000 です。
    `maxPixels` に 0 以下を指定すると画素上限を無効化します。失敗は
    `ImageCropException` で報告されます。
- `ImageCropPreview` / `CroppedImage` / `ImageCropException` / `ImageCropErrorCode` / `ImageCropFormat`
  - 上記 API の結果型・例外・形式（`jpeg` / `png` / `webp`）・エラー種別です。
- `ImageCropController`
  - 正立後の画像サイズ、選択範囲 `rect`、縦横比 `aspectRatio`、最小サイズ
    `minSize` を保持する `ChangeNotifier` です。`setAspectRatio`、`reset`、
    `moveBy`、`resize` を提供します。
  - `aspectRatio` は **出力ピクセル空間の縦横比** として解釈されます。
    `CropAspectRatio.square` は元画像が正方形でなくても出力を正方形にします。
    コントローラが画像の縦横比を使って正規化選択空間へ変換します。一方
    `CropRect.resize` や `CropRect.withAspectRatio` は画像サイズを知らないため、
    `CropAspectRatio` を正規化選択座標（`CropRect.width / CropRect.height`）の
    比率として解釈します。
- 定数: `kDefaultMaxImagePixels`（100,000,000）、
  `kDefaultMaxPreviewDimension`（2048）、`kDefaultJpegQuality`（85）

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
