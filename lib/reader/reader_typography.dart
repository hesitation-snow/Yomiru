import 'dart:math' as math;
import 'package:flutter/widgets.dart';

enum ReaderColumnMode {
  auto,

  single,

  doubleColumn;

  String get label => switch (this) {
        ReaderColumnMode.auto => '自动',
        ReaderColumnMode.single => '单栏',
        ReaderColumnMode.doubleColumn => '双栏',
      };
}

enum ReaderTypographyPreset {
  compact('紧凑'),
  standard('标准'),
  loose('宽松'),
  custom('自定义');

  final String label;
  const ReaderTypographyPreset(this.label);
}

enum ReaderFontWeight {
  regular('常规', FontWeight.w400),
  medium('适中', FontWeight.w500),
  semibold('加粗', FontWeight.w600),
  heavy('特粗', FontWeight.w700);

  const ReaderFontWeight(this.label, this.fontWeight);
  final String label;
  final FontWeight fontWeight;

  static ReaderFontWeight parse(Object? value, {bool legacyBold = false}) =>
      values.firstWhere((w) => w.name == value,
          orElse: () => legacyBold ? semibold : regular);
}

@immutable
class ReaderTypography {
  final double lineHeight;

  final double paragraphSpacing;

  final double letterSpacing;

  final double wordSpacing;

  final double firstLineIndentChars;

  final bool justify;

  final ReaderFontWeight weight;
  bool get bold => weight.index >= ReaderFontWeight.semibold.index;

  final bool autoMargin;

  final double marginHorizontal;

  final bool customMargins;

  final double marginTop;

  final double marginBottom;

  final double marginLeft;

  final double marginRight;

  final ReaderColumnMode columnMode;

  const ReaderTypography({
    this.lineHeight = 1.70,
    this.paragraphSpacing = 12.0,
    this.letterSpacing = 0.3,
    this.wordSpacing = 0.0,
    this.firstLineIndentChars = 0.0,
    this.justify = false,
    bool bold = false,
    ReaderFontWeight? weight,
    this.autoMargin = true,
    this.marginHorizontal = 20.0,
    this.customMargins = false,
    this.marginTop = 56.0,
    this.marginBottom = 70.0,
    this.marginLeft = 20.0,
    this.marginRight = 20.0,
    this.columnMode = ReaderColumnMode.auto,
  }) : weight = weight ??
            (bold ? ReaderFontWeight.semibold : ReaderFontWeight.regular);

  factory ReaderTypography.standard() => const ReaderTypography();

  factory ReaderTypography.compact() => const ReaderTypography(
        lineHeight: 1.45,
        paragraphSpacing: 6.0,
        letterSpacing: 0.0,
        wordSpacing: 0.0,
        firstLineIndentChars: 0.0,
        justify: true,
        autoMargin: true,
        marginHorizontal: 14.0,
        customMargins: false,
        marginTop: 46.0,
        marginBottom: 56.0,
        marginLeft: 14.0,
        marginRight: 14.0,
        columnMode: ReaderColumnMode.auto,
      );

  factory ReaderTypography.loose() => const ReaderTypography(
        lineHeight: 2.00,
        paragraphSpacing: 20.0,
        letterSpacing: 0.8,
        wordSpacing: 1.5,
        firstLineIndentChars: 0.0,
        justify: false,
        autoMargin: true,
        marginHorizontal: 28.0,
        customMargins: false,
        marginTop: 66.0,
        marginBottom: 84.0,
        marginLeft: 28.0,
        marginRight: 28.0,
        columnMode: ReaderColumnMode.auto,
      );

  ReaderTypographyPreset get currentPreset {
    if (_isClose(lineHeight, 1.70) &&
        _isClose(paragraphSpacing, 12.0) &&
        _isClose(letterSpacing, 0.3) &&
        _isClose(wordSpacing, 0.0) &&
        _isClose(firstLineIndentChars, 0.0) &&
        justify == false &&
        _isClose(marginHorizontal, 20.0) &&
        !customMargins) {
      return ReaderTypographyPreset.standard;
    }
    if (_isClose(lineHeight, 1.45) &&
        _isClose(paragraphSpacing, 6.0) &&
        _isClose(letterSpacing, 0.0) &&
        _isClose(wordSpacing, 0.0) &&
        _isClose(firstLineIndentChars, 0.0) &&
        justify == true &&
        _isClose(marginHorizontal, 14.0) &&
        !customMargins) {
      return ReaderTypographyPreset.compact;
    }
    if (_isClose(lineHeight, 2.00) &&
        _isClose(paragraphSpacing, 20.0) &&
        _isClose(letterSpacing, 0.8) &&
        _isClose(wordSpacing, 1.5) &&
        _isClose(firstLineIndentChars, 0.0) &&
        justify == false &&
        _isClose(marginHorizontal, 28.0) &&
        !customMargins) {
      return ReaderTypographyPreset.loose;
    }
    return ReaderTypographyPreset.custom;
  }

  static bool _isClose(double a, double b) => (a - b).abs() < 0.02;

  ReaderTypography copyWith({
    double? lineHeight,
    double? paragraphSpacing,
    double? letterSpacing,
    double? wordSpacing,
    double? firstLineIndentChars,
    bool? justify,
    bool? bold,
    ReaderFontWeight? weight,
    bool? autoMargin,
    double? marginHorizontal,
    bool? customMargins,
    double? marginTop,
    double? marginBottom,
    double? marginLeft,
    double? marginRight,
    ReaderColumnMode? columnMode,
  }) {
    return ReaderTypography(
      lineHeight: lineHeight ?? this.lineHeight,
      paragraphSpacing: paragraphSpacing ?? this.paragraphSpacing,
      letterSpacing: letterSpacing ?? this.letterSpacing,
      wordSpacing: wordSpacing ?? this.wordSpacing,
      firstLineIndentChars: firstLineIndentChars ?? this.firstLineIndentChars,
      justify: justify ?? this.justify,
      weight: weight ??
          (bold == null
              ? this.weight
              : (bold ? ReaderFontWeight.semibold : ReaderFontWeight.regular)),
      autoMargin: autoMargin ?? this.autoMargin,
      marginHorizontal: marginHorizontal ?? this.marginHorizontal,
      customMargins: customMargins ?? this.customMargins,
      marginTop: marginTop ?? this.marginTop,
      marginBottom: marginBottom ?? this.marginBottom,
      marginLeft: marginLeft ?? this.marginLeft,
      marginRight: marginRight ?? this.marginRight,
      columnMode: columnMode ?? this.columnMode,
    );
  }

  EdgeInsets computePadding({
    required double screenWidth,
    required double screenHeight,
    bool isDoubleColumn = false,
  }) {
    if (customMargins) {
      final safeTop = math.max(marginTop, 44.0);
      final safeBottom = math.max(marginBottom, 50.0);
      final safeLeft = math.max(marginLeft, 8.0);
      final safeRight = math.max(marginRight, 8.0);
      return EdgeInsets.fromLTRB(safeLeft, safeTop, safeRight, safeBottom);
    }

    const baseTop = 56.0;
    const baseBottom = 70.0;

    double effectiveHoriz = marginHorizontal;
    if (autoMargin) {
      if (!isDoubleColumn && screenWidth >= 640.0) {
        const maxContentWidth = 680.0;
        final extraSide = math.max(0.0, (screenWidth - maxContentWidth) / 2.0);
        effectiveHoriz = marginHorizontal + extraSide;
      }
    }

    return EdgeInsets.fromLTRB(
      effectiveHoriz,
      baseTop,
      effectiveHoriz,
      baseBottom,
    );
  }

  Map<String, dynamic> toJson() => {
        'line_height': lineHeight,
        'paragraph_spacing': paragraphSpacing,
        'letter_spacing': letterSpacing,
        'word_spacing': wordSpacing,
        'first_line_indent': firstLineIndentChars,
        'justify': justify,
        'bold': bold,
        'font_weight': weight.name,
        'auto_margin': autoMargin,
        'margin_horizontal': marginHorizontal,
        'custom_margins': customMargins,
        'margin_top': marginTop,
        'margin_bottom': marginBottom,
        'margin_left': marginLeft,
        'margin_right': marginRight,
        'column_mode': columnMode.name,
      };

  factory ReaderTypography.fromJson(Map<String, dynamic> json) {
    return ReaderTypography(
      lineHeight: (json['line_height'] as num?)?.toDouble() ?? 1.70,
      paragraphSpacing: (json['paragraph_spacing'] as num?)?.toDouble() ?? 12.0,
      letterSpacing: (json['letter_spacing'] as num?)?.toDouble() ?? 0.3,
      wordSpacing: (json['word_spacing'] as num?)?.toDouble() ?? 0.0,
      firstLineIndentChars:
          (json['first_line_indent'] as num?)?.toDouble() ?? 0.0,
      justify: json['justify'] == true,
      weight: ReaderFontWeight.parse(json['font_weight'],
          legacyBold: json['bold'] == true),
      autoMargin: json['auto_margin'] != false,
      marginHorizontal: (json['margin_horizontal'] as num?)?.toDouble() ?? 20.0,
      customMargins: json['custom_margins'] == true,
      marginTop: (json['margin_top'] as num?)?.toDouble() ?? 56.0,
      marginBottom: (json['margin_bottom'] as num?)?.toDouble() ?? 70.0,
      marginLeft: (json['margin_left'] as num?)?.toDouble() ?? 20.0,
      marginRight: (json['margin_right'] as num?)?.toDouble() ?? 20.0,
      columnMode: ReaderColumnMode.values.firstWhere(
        (m) => m.name == json['column_mode'],
        orElse: () => ReaderColumnMode.auto,
      ),
    );
  }
}
