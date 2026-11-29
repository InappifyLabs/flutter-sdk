import 'package:json_annotation/json_annotation.dart';
import 'offering_packages.dart';
import 'paywall_element.dart';
import 'paywall_asset.dart';
import 'paywall_item_tree_state.dart';
import 'paywall_localization.dart';

part 'paywall.g.dart';

@JsonSerializable()
class Paywall {
  Paywall({
    this.id,
    this.currentLocale,
    this.state,
    this.templateType,
    this.elements,
    this.assets,
    this.itemsTreesState,
    this.localizations,
    this.createdAt,
    this.updatedAt,
    this.offeringPackages,
    Map<String, dynamic>? document,
  }) : document = document == null
           ? null
           : _freezeJson(document) as Map<String, dynamic>;

  /// Complete canonical paywall document, independent of the legacy element grammar.
  @JsonKey(includeFromJson: false, includeToJson: false)
  final Map<String, dynamic>? document;

  /// Canonical documents are rendered by the native paywall view on Android.
  @JsonKey(includeFromJson: false, includeToJson: false)
  bool get isCanonical => document != null;
  @JsonKey(includeFromJson: false, includeToJson: false)
  int? get schemaVersion => _positiveInteger(document?['schema_version']);
  @JsonKey(includeFromJson: false, includeToJson: false)
  int? get minimumRendererVersion =>
      _positiveInteger(document?['minimum_renderer_version']);
  @JsonKey(includeFromJson: false, includeToJson: false)
  int? get revision => _positiveInteger(document?['revision']);

  final int? id;
  @JsonKey(name: 'current_locale')
  final String? currentLocale;
  final int? state;
  @JsonKey(name: 'template_type')
  final int? templateType;
  final List<PaywallElement>? elements;
  final List<PaywallAsset>? assets;
  @JsonKey(name: 'items_trees_state')
  final List<PaywallItemTreeState>? itemsTreesState;
  final List<PaywallLocalization>? localizations;
  final String? createdAt;
  final String? updatedAt;
  @JsonKey(name: 'offering_packages')
  final List<OfferingPackages>? offeringPackages;

  factory Paywall.fromJson(Map<String, dynamic> json) {
    final version = _positiveInteger(json['schema_version']);
    if ((version != null && version >= 3) || json['steps'] is List) {
      return Paywall(id: _positiveInteger(json['id']), document: json);
    }
    return _$PaywallFromJson(json);
  }

  Map<String, dynamic> toJson() => document == null
      ? _$PaywallToJson(this)
      : _copyJson(document!) as Map<String, dynamic>;
}

int? _positiveInteger(Object? value) {
  if (value is int) return value > 0 ? value : null;
  if (value is! num ||
      !value.isFinite ||
      value <= 0 ||
      value != value.roundToDouble()) {
    return null;
  }
  return value.toInt();
}

Object? _freezeJson(Object? value) {
  if (value is Map) {
    return Map<String, dynamic>.unmodifiable(
      value.map((key, item) {
        if (key is! String) {
          throw const FormatException('Paywall document keys must be strings.');
        }
        return MapEntry(key, _freezeJson(item));
      }),
    );
  }
  if (value is List) return List<dynamic>.unmodifiable(value.map(_freezeJson));
  if (value == null ||
      value is String ||
      value is bool ||
      value is num && value.isFinite) {
    return value;
  }
  throw const FormatException('Paywall document must contain JSON values.');
}

Object? _copyJson(Object? value) {
  if (value is Map<String, dynamic>) {
    return value.map((key, item) => MapEntry(key, _copyJson(item)));
  }
  if (value is List) return value.map(_copyJson).toList();
  return value;
}
