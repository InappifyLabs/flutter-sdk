import 'package:flutter_test/flutter_test.dart';
import 'package:inappify_sdk/models/offering_model.dart';
import 'package:inappify_sdk/models/paywall.dart';

Map<String, dynamic> canonicalDocument() => {
  'id': 7,
  'revision': 12,
  'schema_version': 3,
  'minimum_renderer_version': 3,
  'initial_step_id': 'plans',
  'appearance': {'dark_mode_enabled': true},
  'localization': {
    'default_locale': 'fa',
    'locales': ['fa', 'en'],
  },
  'commerce': {
    'offering_id': 2,
    'package_identifiers': {'annual': 'yearly'},
  },
  'assets': [
    {
      'id': 'font',
      'kind': 'font',
      'family': 'family-1',
      'familyName': 'نام فونت',
      'weightRange': [100, 900],
      'style': 'normal',
    },
  ],
  'steps': [
    {
      'id': 'plans',
      'layers': [
        {
          'id': 'screen',
          'type': 'screen',
          'parent_id': null,
          'settings': {
            'fillColor': '#ffffff',
            'darkColors': {'fillColor': '#000000'},
          },
        },
        {
          'id': 'annual',
          'type': 'package',
          'parent_id': 'screen',
          'settings': {
            '_stateSettings': {
              'Default': {'fillColor': '#ffffff'},
              'Selected': {
                'fillOpacity': 0,
                'darkColors': {'fillColor': '#112233'},
              },
            },
          },
          'localizations': {
            'fa': {'settings.title': 'سالانه'},
            'en': {'settings.title': 'Annual'},
          },
        },
      ],
    },
  ],
  'future_field': {
    'preserved': [null, false, 0, 0.25],
  },
};

void main() {
  test(
    'canonical offering decoding retains packages and every presentation field',
    () {
      final document = canonicalDocument();
      final offering = OfferingModel.fromJson({
        'identifier': 'premium',
        'packages': [
          {
            'identifier': 'yearly',
            'product': {'identifier': 'annual-product'},
          },
        ],
        'paywall': document,
      });
      expect(offering.identifier, 'premium');
      expect(offering.packages!.single.identifier, 'yearly');
      expect(offering.packages!.single.offeringIdentifier, 'premium');
      expect(offering.paywall!.isCanonical, isTrue);
      expect(offering.paywall!.id, 7);
      expect(offering.paywall!.revision, 12);
      expect(offering.paywall!.schemaVersion, 3);
      expect(offering.paywall!.minimumRendererVersion, 3);
      expect(offering.paywall!.toJson(), document);
      expect(offering.paywall!.elements, isNull);
    },
  );

  test(
    'document snapshots are deep immutable and do not retain caller-owned collections',
    () {
      final input = canonicalDocument();
      final paywall = Paywall.fromJson(input);
      (input['appearance'] as Map)['dark_mode_enabled'] = false;
      expect(paywall.document!['appearance']['dark_mode_enabled'], isTrue);
      expect(() => paywall.document!['id'] = 8, throwsUnsupportedError);
      expect(
        () => paywall.document!['appearance']['dark_mode_enabled'] = false,
        throwsUnsupportedError,
      );
      expect(
        () => (paywall.document!['steps'] as List).clear(),
        throwsUnsupportedError,
      );
      final encoded = paywall.toJson();
      encoded['appearance']['dark_mode_enabled'] = false;
      expect(paywall.document!['appearance']['dark_mode_enabled'], isTrue);
    },
  );

  test(
    'unknown canonical versions remain available for the native fallback policy',
    () {
      final input = canonicalDocument()..['schema_version'] = 9;
      expect(Paywall.fromJson(input).schemaVersion, 9);
      expect(Paywall.fromJson(input).toJson(), input);
      for (final value in [null, 0, -1, 1.5, '12']) {
        final invalid = canonicalDocument()..['revision'] = value;
        expect(Paywall.fromJson(invalid).revision, isNull);
      }
    },
  );

  test(
    'legacy element documents retain their existing decoder and encoder',
    () {
      final paywall = Paywall.fromJson({
        'id': 3,
        'schema_version': 1,
        'current_locale': 'fa',
        'elements': [],
        'assets': [],
        'items_trees_state': [],
        'localizations': [],
      });
      expect(paywall.isCanonical, isFalse);
      expect(paywall.document, isNull);
      expect(paywall.currentLocale, 'fa');
      expect(paywall.toJson()['elements'], isEmpty);
      expect(paywall.toJson().containsKey('schema_version'), isFalse);
    },
  );
}
