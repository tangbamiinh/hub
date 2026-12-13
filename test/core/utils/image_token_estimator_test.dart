import 'package:Kelivo/core/providers/settings_provider.dart' show ProviderKind;
import 'package:Kelivo/core/utils/image_token_estimator.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('estimateImageTokens', () {
    test('unknown or non-positive dimensions are 1000', () {
      for (final kind in ProviderKind.values) {
        expect(estimateImageTokens(kind), 1000);
        expect(estimateImageTokens(kind, width: 1024), 1000);
        expect(estimateImageTokens(kind, height: 1024), 1000);
        expect(estimateImageTokens(kind, width: 0, height: 1024), 1000);
        expect(estimateImageTokens(kind, width: 1024, height: -1), 1000);
      }
    });

    test('OpenAI high-detail tiles', () {
      expect(
        estimateImageTokens(ProviderKind.openai, width: 1024, height: 1024),
        765,
      );
      expect(
        estimateImageTokens(ProviderKind.openai, width: 2048, height: 4096),
        1105,
      );
      expect(
        estimateImageTokens(ProviderKind.openai, width: 512, height: 512),
        255,
      );
    });

    test('Claude area / 750 with 1568 long-edge and 1600 cap', () {
      expect(
        estimateImageTokens(ProviderKind.claude, width: 1000, height: 1000),
        1333,
      );
      expect(
        estimateImageTokens(ProviderKind.claude, width: 2000, height: 2000),
        1600,
      );
    });

    test('Gemini 258-token tiles', () {
      expect(
        estimateImageTokens(ProviderKind.google, width: 300, height: 300),
        258,
      );
      expect(
        estimateImageTokens(ProviderKind.google, width: 384, height: 384),
        258,
      );
      expect(
        estimateImageTokens(ProviderKind.google, width: 960, height: 540),
        1548,
      );
    });
  });
}
