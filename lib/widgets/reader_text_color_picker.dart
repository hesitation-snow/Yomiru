import 'package:flutter/material.dart';

import '../services/app_motion.dart';

Color? parseHexColor(String input) {
  var hex = input.trim();
  if (hex.startsWith('#')) {
    hex = hex.substring(1);
  }
  if (hex.length == 3) {
    final r = hex[0];
    final g = hex[1];
    final b = hex[2];
    hex = '$r$r$g$g$b$b';
  } else if (hex.length == 4) {
    final a = hex[0];
    final r = hex[1];
    final g = hex[2];
    final b = hex[3];
    hex = '$a$a$r$r$g$g$b$b';
  }

  if (hex.length == 6) {
    final val = int.tryParse(hex, radix: 16);
    if (val != null) {
      return Color(0xFF000000 | val);
    }
  } else if (hex.length == 8) {
    final val = int.tryParse(hex, radix: 16);
    if (val != null) {
      return Color(val);
    }
  }
  return null;
}

String formatHexColor(Color color, {bool leadingHash = true}) {
  final r = ((color.r * 255.0).round().clamp(0, 255))
      .toRadixString(16)
      .padLeft(2, '0')
      .toUpperCase();
  final g = ((color.g * 255.0).round().clamp(0, 255))
      .toRadixString(16)
      .padLeft(2, '0')
      .toUpperCase();
  final b = ((color.b * 255.0).round().clamp(0, 255))
      .toRadixString(16)
      .padLeft(2, '0')
      .toUpperCase();
  return '${leadingHash ? '#' : ''}$r$g$b';
}

const List<Color> kQuickReadingTextColors = [
  Color(0xFF000000),
  Color(0xFF1F1F1F),
  Color(0xFF333333),
  Color(0xFF4A4A4A),
  Color(0xFF3D362A),
  Color(0xFF1E3A2F),
  Color(0xFF1E2D4A),
  Color(0xFFFFFFFF),
  Color(0xFFF7F1E3),
  Color(0xFFE5E7EB),
  Color(0xFFC9CDD6),
  Color(0xFF9AA0A6),
  Color(0xFFA3B899),
  Color(0xFFB0C4DE),
];

class ReaderTextColorResult {
  final bool resetToDefault;
  final Color? color;

  const ReaderTextColorResult.color(Color this.color) : resetToDefault = false;
  const ReaderTextColorResult.reset()
      : resetToDefault = true,
        color = null;
}

Future<ReaderTextColorResult?> showReaderTextColorDialog({
  required BuildContext context,
  required Color initialColor,
  required Color defaultColor,
  required Color backgroundColor,
  bool isCustom = false,
}) {
  return showDialog<ReaderTextColorResult>(
    animationStyle: AppMotion.style(context),
    context: context,
    builder: (ctx) => ReaderTextColorDialog(
      initialColor: initialColor,
      defaultColor: defaultColor,
      backgroundColor: backgroundColor,
      isCustom: isCustom,
    ),
  );
}

class ReaderTextColorDialog extends StatefulWidget {
  final Color initialColor;
  final Color defaultColor;
  final Color backgroundColor;
  final bool isCustom;

  const ReaderTextColorDialog({
    super.key,
    required this.initialColor,
    required this.defaultColor,
    required this.backgroundColor,
    this.isCustom = false,
  });

  @override
  State<ReaderTextColorDialog> createState() => _ReaderTextColorDialogState();
}

class _ReaderTextColorDialogState extends State<ReaderTextColorDialog> {
  late Color _currentColor;
  late HSVColor _hsv;
  late TextEditingController _hexController;
  bool _isTextValid = true;
  bool _isResetToDefault = false;

  @override
  void initState() {
    super.initState();
    _currentColor = widget.initialColor;
    _hsv = HSVColor.fromColor(_currentColor);
    _hexController = TextEditingController(text: formatHexColor(_currentColor));
  }

  @override
  void dispose() {
    _hexController.dispose();
    super.dispose();
  }

  void _onColorFromPalette(Color newColor) {
    setState(() {
      _currentColor = newColor;
      _hsv = HSVColor.fromColor(newColor);
      _isResetToDefault = false;
      _isTextValid = true;
      _hexController.text = formatHexColor(newColor);
      _hexController.selection = TextSelection.collapsed(
        offset: _hexController.text.length,
      );
    });
  }

  void _onHsvChanged(HSVColor newHsv) {
    setState(() {
      _hsv = newHsv;
      _currentColor = newHsv.toColor();
      _isResetToDefault = false;
      _isTextValid = true;
      _hexController.text = formatHexColor(_currentColor);
      _hexController.selection = TextSelection.collapsed(
        offset: _hexController.text.length,
      );
    });
  }

  void _onHexTextChanged(String text) {
    final parsed = parseHexColor(text);
    if (parsed != null) {
      setState(() {
        _currentColor = parsed;
        _hsv = HSVColor.fromColor(parsed);
        _isResetToDefault = false;
        _isTextValid = true;
      });
    } else {
      setState(() {
        _isTextValid = false;
      });
    }
  }

  void _resetToDefault() {
    setState(() {
      _currentColor = widget.defaultColor;
      _hsv = HSVColor.fromColor(widget.defaultColor);
      _isResetToDefault = true;
      _isTextValid = true;
      _hexController.text = formatHexColor(widget.defaultColor);
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      backgroundColor: scheme.surfaceContainer,
      surfaceTintColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(Icons.palette_outlined, size: 20, color: scheme.primary),
                  const SizedBox(width: 8),
                  const Text(
                    '文字颜色',
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                  ),
                  const Spacer(),
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    onPressed: _resetToDefault,
                    icon: const Icon(Icons.restart_alt_rounded, size: 16),
                    label: const Text('恢复默认', style: TextStyle(fontSize: 12)),
                  ),
                ],
              ),
              const SizedBox(height: 10),

              _buildPreviewCard(),
              const SizedBox(height: 12),

              _buildSaturationValueBoard(),
              const SizedBox(height: 10),

              _buildHueSlider(),
              const SizedBox(height: 12),

              _buildHexInputField(scheme),
              const SizedBox(height: 12),

              _buildQuickSwatches(),
              const SizedBox(height: 16),

              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  OutlinedButton(
                    onPressed: () => Navigator.of(context).pop(null),
                    style: OutlinedButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                    ),
                    child: const Text('取消'),
                  ),
                  const SizedBox(width: 10),
                  FilledButton(
                    style: FilledButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                    ),
                    onPressed: _isTextValid
                        ? () {
                            if (_isResetToDefault) {
                              Navigator.of(context)
                                  .pop(const ReaderTextColorResult.reset());
                            } else {
                              Navigator.of(context).pop(
                                ReaderTextColorResult.color(_currentColor),
                              );
                            }
                          }
                        : null,
                    child: const Text('确定'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPreviewCard() {
    final hexCode = formatHexColor(_currentColor);
    final isDefault = _isResetToDefault || _currentColor == widget.defaultColor;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: widget.backgroundColor,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: Colors.grey.withValues(alpha: 0.35),
          width: 1,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.06),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 14,
                height: 14,
                decoration: BoxDecoration(
                  color: _currentColor,
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.8),
                    width: 1,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Text(
                '效果预览 ($hexCode${isDefault ? ' · 默认' : ''})',
                style: TextStyle(
                  color: _currentColor.withValues(alpha: 0.75),
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            '落霞与孤鹜齐飞，秋水共长天一色。',
            style: TextStyle(
              color: _currentColor,
              fontSize: 15,
              height: 1.5,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSaturationValueBoard() {
    return SizedBox(
      height: 95,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final w = constraints.maxWidth;
            final h = constraints.maxHeight;

            return GestureDetector(
              onPanDown: (details) {
                _updateSatVal(details.localPosition, w, h);
              },
              onPanUpdate: (details) {
                _updateSatVal(details.localPosition, w, h);
              },
              child: CustomPaint(
                size: Size(w, h),
                painter: _SaturationValuePainter(
                  hue: _hsv.hue,
                  saturation: _hsv.saturation,
                  value: _hsv.value,
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  void _updateSatVal(Offset localPosition, double width, double height) {
    final sat = (localPosition.dx / width).clamp(0.0, 1.0);
    final val = (1.0 - (localPosition.dy / height)).clamp(0.0, 1.0);
    _onHsvChanged(_hsv.withSaturation(sat).withValue(val));
  }

  Widget _buildHueSlider() {
    return SizedBox(
      height: 22,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(11),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final w = constraints.maxWidth;
            final h = constraints.maxHeight;

            return GestureDetector(
              onPanDown: (details) {
                _updateHue(details.localPosition, w);
              },
              onPanUpdate: (details) {
                _updateHue(details.localPosition, w);
              },
              child: CustomPaint(
                size: Size(w, h),
                painter: _HueSliderPainter(hue: _hsv.hue),
              ),
            );
          },
        ),
      ),
    );
  }

  void _updateHue(Offset localPosition, double width) {
    final ratio = (localPosition.dx / width).clamp(0.0, 1.0);
    final hue = ratio * 360.0;
    _onHsvChanged(_hsv.withHue(hue.clamp(0.0, 360.0)));
  }

  Widget _buildHexInputField(ColorScheme scheme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _hexController,
                maxLength: 9,
                decoration: InputDecoration(
                  labelText: '十六进制色号',
                  hintText: '#RRGGBB 或 #RGB (如 #333)',
                  counterText: '',
                  prefixIcon: const Icon(Icons.tag_rounded, size: 20),
                  suffixIcon: Container(
                    margin: const EdgeInsets.all(8),
                    width: 24,
                    height: 24,
                    decoration: BoxDecoration(
                      color: _isTextValid ? _currentColor : Colors.transparent,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color:
                            _isTextValid ? scheme.outlineVariant : scheme.error,
                        width: 1.5,
                      ),
                    ),
                  ),
                  errorText:
                      _isTextValid ? null : '格式无效，支持 #RRGGBB 或 #RGB (如 #333)',
                  isDense: true,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                onChanged: _onHexTextChanged,
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildQuickSwatches() {
    Widget buildSwatch(Color color) {
      final isSelected =
          !_isResetToDefault && _currentColor.toARGB32() == color.toARGB32();
      return GestureDetector(
        onTap: () => _onColorFromPalette(color),
        child: Container(
          width: 32,
          height: 32,
          decoration: BoxDecoration(
            color: color,
            shape: BoxShape.circle,
            border: Border.all(
              color: isSelected
                  ? Theme.of(context).colorScheme.primary
                  : Colors.grey.withValues(alpha: 0.35),
              width: isSelected ? 2.5 : 1,
            ),
            boxShadow: [
              if (isSelected)
                BoxShadow(
                  color: Theme.of(context)
                      .colorScheme
                      .primary
                      .withValues(alpha: 0.35),
                  blurRadius: 4,
                ),
            ],
          ),
          child: isSelected
              ? Icon(
                  Icons.check,
                  size: 16,
                  color: color.computeLuminance() > 0.5
                      ? Colors.black
                      : Colors.white,
                )
              : null,
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          '推荐常用色',
          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 8),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: kQuickReadingTextColors.take(7).map(buildSwatch).toList(),
        ),
        const SizedBox(height: 8),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: kQuickReadingTextColors.skip(7).map(buildSwatch).toList(),
        ),
      ],
    );
  }
}

class _SaturationValuePainter extends CustomPainter {
  final double hue;
  final double saturation;
  final double value;

  _SaturationValuePainter({
    required this.hue,
    required this.saturation,
    required this.value,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final baseColor = HSVColor.fromAHSV(1.0, hue, 1.0, 1.0).toColor();

    final horizontalGradient = LinearGradient(
      begin: Alignment.centerLeft,
      end: Alignment.centerRight,
      colors: [Colors.white, baseColor],
    );
    final horizPaint = Paint()..shader = horizontalGradient.createShader(rect);
    canvas.drawRect(rect, horizPaint);

    const verticalGradient = LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [Colors.transparent, Colors.black],
    );
    final vertPaint = Paint()..shader = verticalGradient.createShader(rect);
    canvas.drawRect(rect, vertPaint);

    final thumbX = saturation * size.width;
    final thumbY = (1.0 - value) * size.height;
    final thumbCenter = Offset(thumbX, thumbY);

    final borderPaint = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5;
    final innerPaint = Paint()
      ..color = Colors.black.withValues(alpha: 0.7)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;

    canvas.drawCircle(thumbCenter, 7.5, borderPaint);
    canvas.drawCircle(thumbCenter, 6.0, innerPaint);
  }

  @override
  bool shouldRepaint(_SaturationValuePainter oldDelegate) {
    return oldDelegate.hue != hue ||
        oldDelegate.saturation != saturation ||
        oldDelegate.value != value;
  }
}

class _HueSliderPainter extends CustomPainter {
  final double hue;

  static const List<Color> _hueColors = [
    Color(0xFFFF0000),
    Color(0xFFFFFF00),
    Color(0xFF00FF00),
    Color(0xFF00FFFF),
    Color(0xFF0000FF),
    Color(0xFFFF00FF),
    Color(0xFFFF0000),
  ];

  _HueSliderPainter({required this.hue});

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    const gradient = LinearGradient(
      begin: Alignment.centerLeft,
      end: Alignment.centerRight,
      colors: _hueColors,
    );

    final bgPaint = Paint()..shader = gradient.createShader(rect);
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, Radius.circular(size.height / 2)),
      bgPaint,
    );

    final thumbX = (hue / 360.0).clamp(0.0, 1.0) * size.width;
    final thumbCenter = Offset(thumbX, size.height / 2);

    final shadowPaint = Paint()
      ..color = Colors.black.withValues(alpha: 0.25)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2);
    canvas.drawCircle(thumbCenter + const Offset(0, 1), 9, shadowPaint);

    final thumbBorder = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.fill;
    canvas.drawCircle(thumbCenter, 9, thumbBorder);

    final currentColor = HSVColor.fromAHSV(1.0, hue, 1.0, 1.0).toColor();
    final thumbInner = Paint()..color = currentColor;
    canvas.drawCircle(thumbCenter, 6, thumbInner);
  }

  @override
  bool shouldRepaint(_HueSliderPainter oldDelegate) {
    return oldDelegate.hue != hue;
  }
}
