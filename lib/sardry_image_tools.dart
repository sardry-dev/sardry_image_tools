// 画像添付のメタデータ除去・HEIC 判定・前処理を行うライブラリの公開 API。

export 'src/attachment_preprocessor.dart'
    show PreparedAttachment, RawAttachment, prepareAttachments;
export 'src/heic_converter.dart'
    show HeicToJpegConverter, OsHeicToJpegConverter;
export 'src/image_resize.dart'
    show
        ResizeResult,
        UploadImageResult,
        kDefaultMaxImageDimension,
        kDefaultMaxResizePixels,
        kDefaultResizeJpegQuality,
        prepareImageForUpload,
        prepareImageForUploadSync,
        resizeImageIfExceeds,
        resizeImageIfExceedsSync;
export 'src/image_tools.dart'
    show
        SanitizeResult,
        isHeicBytes,
        replaceExtensionWithJpg,
        replaceExtensionWithWebp,
        sanitizeImageMetadata,
        sanitizeImageMetadataWithResult,
        stripImageMetadataKeepingOrientation,
        stripImageMetadataKeepingOrientationWithResult;
export 'src/warning_logger.dart' show ImageToolsWarningLogger;
