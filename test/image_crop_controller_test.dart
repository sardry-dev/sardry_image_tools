import 'package:flutter_test/flutter_test.dart';
import 'package:sardry_image_tools/sardry_image_tools.dart';

void main() {
  group('ImageCropController', () {
    test('defaults to a full selection', () {
      final ImageCropController controller = ImageCropController(
        imageWidth: 40,
        imageHeight: 20,
      );
      addTearDown(controller.dispose);
      expect(controller.imageWidth, 40);
      expect(controller.imageHeight, 20);
      expect(controller.rect, CropRect.full);
      expect(controller.aspectRatio, CropAspectRatio.free);
      expect(controller.minSize, 0.02);
      expect(controller.pixelRect, const PixelCropRect(0, 0, 40, 20));
      expect(controller.outputWidth, 40);
      expect(controller.outputHeight, 20);
      expect(controller.isFullSelection, isTrue);
    });
    test('rejects non-positive image dimensions at runtime', () {
      for (final (int width, int height) in <(int, int)>[
        (0, 10),
        (-1, 10),
        (10, 0),
        (10, -1),
      ]) {
        expect(
          () => ImageCropController(imageWidth: width, imageHeight: height),
          throwsArgumentError,
          reason: '$width x $height',
        );
      }
    });
    test('converts output pixel aspect ratios to normalized space', () {
      final ImageCropController square = ImageCropController(
        imageWidth: 40,
        imageHeight: 20,
      );
      addTearDown(square.dispose);
      square.setAspectRatio(CropAspectRatio.square);
      // Square output pixels on a 2:1 image mean normalized ratio 0.5.
      expect(square.rect.left, closeTo(0.25, 1e-12));
      expect(square.rect.top, closeTo(0.0, 1e-12));
      expect(square.rect.width, closeTo(0.5, 1e-12));
      expect(square.rect.height, closeTo(1.0, 1e-12));
      expect(square.outputWidth, 20);
      expect(square.outputHeight, 20);
    });
    test('suppresses notifications when nothing changes', () {
      final ImageCropController controller = ImageCropController(
        imageWidth: 40,
        imageHeight: 20,
        initialRect: const CropRect(
          left: 0.25,
          top: 0.25,
          width: 0.5,
          height: 0.5,
        ),
      );
      addTearDown(controller.dispose);
      var notifications = 0;
      controller.addListener(() => notifications++);
      controller.moveBy(0, 0);
      controller.resize(CropHandle.right, 0, 0);
      controller.setAspectRatio(CropAspectRatio.free);
      expect(notifications, 0);
      controller.moveBy(0.1, -0.1);
      expect(controller.rect.left, closeTo(0.35, 1e-12));
      expect(controller.rect.top, closeTo(0.15, 1e-12));
      expect(controller.outputWidth, 20);
      expect(controller.outputHeight, 10);
      expect(notifications, 1);
      controller.moveBy(0, 0);
      expect(notifications, 1);
      controller.moveBy(10, 10);
      expect(controller.rect.left, closeTo(0.5, 1e-12));
      expect(controller.rect.top, closeTo(0.5, 1e-12));
      expect(notifications, 2);
      controller.setAspectRatio(CropAspectRatio.square);
      expect(notifications, 3);
      controller.setAspectRatio(CropAspectRatio.square);
      expect(notifications, 3);
    });
    test('reset returns to full or fits the active ratio', () {
      final ImageCropController controller = ImageCropController(
        imageWidth: 40,
        imageHeight: 20,
        initialRect: const CropRect(
          left: 0.25,
          top: 0.25,
          width: 0.5,
          height: 0.5,
        ),
      );
      addTearDown(controller.dispose);
      var notifications = 0;
      controller.addListener(() => notifications++);
      controller.reset();
      expect(controller.rect, CropRect.full);
      expect(controller.isFullSelection, isTrue);
      expect(notifications, 1);
      controller.reset();
      expect(notifications, 1);
      controller.setAspectRatio(CropAspectRatio.ratio16x9);
      controller.moveBy(0.1, 0.1);
      notifications = 0;
      controller.reset();
      expect(controller.rect.left, closeTo((1 - 8 / 9) / 2, 1e-12));
      expect(controller.rect.width, closeTo(8 / 9, 1e-12));
      expect(controller.rect.height, closeTo(1.0, 1e-12));
      expect(controller.outputWidth, 36);
      expect(controller.outputHeight, 20);
      expect(notifications, 1);
    });
    test('resize uses the active aspect ratio and minSize', () {
      final ImageCropController controller = ImageCropController(
        imageWidth: 40,
        imageHeight: 20,
        initialRect: const CropRect(
          left: 0.2,
          top: 0.2,
          width: 0.4,
          height: 0.4,
        ),
        aspectRatio: CropAspectRatio.square,
        minSize: 0.1,
      );
      addTearDown(controller.dispose);
      expect(controller.rect.left, closeTo(0.3, 1e-12));
      expect(controller.rect.top, closeTo(0.2, 1e-12));
      expect(controller.rect.width, closeTo(0.2, 1e-12));
      expect(controller.rect.height, closeTo(0.4, 1e-12));
      expect(controller.outputWidth, 8);
      expect(controller.outputHeight, 8);
      var notifications = 0;
      controller.addListener(() => notifications++);
      controller.resize(CropHandle.right, 0.1, 0);
      expect(controller.rect.width, closeTo(0.3, 1e-12));
      expect(controller.rect.height, closeTo(0.6, 1e-12));
      expect(controller.outputWidth, 12);
      expect(controller.outputHeight, 12);
      expect(notifications, 1);
      controller.resize(CropHandle.right, -5, 0);
      expect(controller.rect.width, closeTo(0.1, 1e-12));
      expect(controller.rect.height, closeTo(0.2, 1e-12));
      expect(controller.outputWidth, 4);
      expect(controller.outputHeight, 4);
      expect(notifications, 2);
      controller.resize(CropHandle.right, 0, 0);
      expect(notifications, 2);
    });
    test('sanitizes minSize and keeps rect when switching to free', () {
      for (final (double input, double expected) in <(double, double)>[
        (-1, 0),
        (5, 1),
        (double.nan, 0.02),
      ]) {
        final ImageCropController c = ImageCropController(
          imageWidth: 10,
          imageHeight: 10,
          minSize: input,
        );
        addTearDown(c.dispose);
        expect(c.minSize, expected);
      }
      final ImageCropController controller = ImageCropController(
        imageWidth: 40,
        imageHeight: 20,
        aspectRatio: CropAspectRatio.square,
      );
      addTearDown(controller.dispose);
      final CropRect beforeFree = controller.rect;
      controller.setAspectRatio(CropAspectRatio.free);
      expect(controller.aspectRatio, CropAspectRatio.free);
      expect(controller.rect, beforeFree);
    });
  });
}
