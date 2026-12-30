// 画像添付のメタデータ除去・HEIC 判定・前処理・画像切り抜きを行うライブラリの公開 API。

export 'src/attachment_preprocessor.dart'
    show PreparedAttachment, RawAttachment, prepareAttachments;
export 'src/crop/crop_rect.dart'
    show CropAspectRatio, CropHandle, CropRect, PixelCropRect;
export 'src/crop/image_crop_controller.dart' show ImageCropController;
export 'src/crop/image_crop_engine.dart'
    show
        CroppedImage,
        ImageCropErrorCode,
        ImageCropException,
        ImageCropFormat,
        ImageCropPreview,
        cropImageBytes,
        isCroppableImage,
        kDefaultJpegQuality,
        kDefaultMaxImagePixels,
        kDefaultMaxPreviewDimension,
        prepareImageForCrop;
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
