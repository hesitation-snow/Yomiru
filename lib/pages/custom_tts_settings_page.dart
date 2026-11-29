import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/app_motion.dart';
import '../services/custom_ssml_tts.dart';
import '../services/reader_audio_handler.dart';
import '../widgets/m3_controls.dart';
import '../widgets/tts_settings_sections.dart';

abstract interface class CustomTtsPreviewPlayer {
  Future<void> play(Uint8List mp3Bytes);
  Future<void> stop();
  Future<void> dispose();
}

typedef CustomTtsPreviewPlayerFactory = CustomTtsPreviewPlayer Function();

enum _EndpointMode { azureRegion, fullUrl }

class CustomTtsSettingsPage extends StatefulWidget {
  const CustomTtsSettingsPage({
    super.key,
    required this.tts,
    required this.preferences,
    required this.createPlayer,
    this.initialConfig,
    this.previewText = '这是一段语音试听。',
    this.metadataStorageKey = 'custom_ssml_tts_metadata',
  });

  final CustomSsmlTts tts;
  final SharedPreferences preferences;
  final CustomTtsPreviewPlayerFactory createPlayer;
  final CustomSsmlTtsConfig? initialConfig;
  final String previewText;
  final String metadataStorageKey;

  @override
  State<CustomTtsSettingsPage> createState() => _CustomTtsSettingsPageState();
}

class _CustomTtsSettingsPageState extends State<CustomTtsSettingsPage> {
  late final TextEditingController _endpoint;
  late final TextEditingController _region;
  late final TextEditingController _voice;
  late final TextEditingController _name;
  late final TextEditingController _locale;
  late final TextEditingController _zhVoice;
  late final TextEditingController _jaVoice;
  late final TextEditingController _koVoice;
  late final TextEditingController _credential;
  final _scroll = ScrollController();
  late final CustomSsmlTtsConfig? _originalConfig;
  CustomSsmlTtsConfig? _baselineConfig;
  late _EndpointMode _baselineEndpointMode;
  late CustomTtsAuthMode _authMode;
  late _EndpointMode _endpointMode;
  final Map<String, String> _fieldErrors = {};
  CustomTtsPreviewPlayer? _player;
  Completer<void>? _abort;
  Future<void> _previewCleanup = Future<void>.value();
  int _previewGeneration = 0;
  int _voicesGeneration = 0;
  bool _previewBusy = false;
  bool _saving = false;
  bool _discardDialogOpen = false;
  bool _voicesLoading = false;
  bool _suppressVoiceCatalogInvalidation = false;
  bool _hideCredential = true;
  List<AzureSpeechVoice> _azureVoices = const [];
  String? _saveMessage;
  String? _previewMessage;
  String? _voicesMessage;
  bool _saveError = false;
  bool _previewError = false;
  bool _voicesError = false;
  bool _showLanguageOverrides = false;

  @override
  void initState() {
    super.initState();
    final metadata = widget.preferences.getString(widget.metadataStorageKey);
    CustomSsmlTtsConfig? config = widget.initialConfig;
    if (config == null && metadata != null) {
      try {
        config =
            CustomSsmlTtsConfig.fromMetadata(decodeCustomTtsMetadata(metadata));
      } catch (_) {
        _saveError = true;
        _saveMessage = '旧语音配置格式无效，请重新填写并保存。';
      }
    }
    _originalConfig = config;
    _baselineConfig = config;
    _endpointMode =
        config == null ? _EndpointMode.azureRegion : _EndpointMode.fullUrl;
    _baselineEndpointMode = _endpointMode;
    _endpoint = TextEditingController(text: config?.endpoint ?? '');
    _region = TextEditingController(text: _inferAzureRegion(config?.endpoint));
    _voice = TextEditingController(text: config?.voiceId ?? '');
    _name = TextEditingController(text: config?.displayName ?? '');
    _locale = TextEditingController(text: config?.locale ?? '');
    _zhVoice =
        TextEditingController(text: config?.voiceByLanguage['chinese'] ?? '');
    _jaVoice =
        TextEditingController(text: config?.voiceByLanguage['japanese'] ?? '');
    _koVoice =
        TextEditingController(text: config?.voiceByLanguage['korean'] ?? '');
    _credential = TextEditingController();
    _authMode = config?.authMode ?? CustomTtsAuthMode.azureKey;
    for (final controller in [
      _endpoint,
      _region,
      _locale,
      _credential,
    ]) {
      controller.addListener(_invalidateVoiceCatalog);
    }
  }

  static String _inferAzureRegion(String? endpoint) {
    if (endpoint == null) return 'eastasia';
    final uri = Uri.tryParse(endpoint.trim());
    final host = uri?.host.toLowerCase() ?? '';
    const suffix = '.tts.speech.microsoft.com';
    if (host.endsWith(suffix) && host.length > suffix.length) {
      return host.substring(0, host.length - suffix.length);
    }
    return 'eastasia';
  }

  bool get _isDirty {
    if (_credential.text.trim().isNotEmpty) return true;
    final baseline = _baselineConfig;
    if (baseline == null) {
      return _endpoint.text.trim().isNotEmpty ||
          _region.text.trim() != 'eastasia' ||
          _voice.text.trim().isNotEmpty ||
          _name.text.trim().isNotEmpty ||
          _locale.text.trim().isNotEmpty ||
          _zhVoice.text.trim().isNotEmpty ||
          _jaVoice.text.trim().isNotEmpty ||
          _koVoice.text.trim().isNotEmpty ||
          _authMode != CustomTtsAuthMode.azureKey ||
          _endpointMode != _baselineEndpointMode;
    }
    final current = _config();
    return current.endpoint != baseline.endpoint ||
        current.voiceId != baseline.voiceId ||
        current.displayName != baseline.displayName ||
        current.locale != baseline.locale ||
        current.authMode != baseline.authMode ||
        (current.voiceByLanguage['chinese'] ?? '') !=
            (baseline.voiceByLanguage['chinese'] ?? '') ||
        (current.voiceByLanguage['japanese'] ?? '') !=
            (baseline.voiceByLanguage['japanese'] ?? '') ||
        (current.voiceByLanguage['korean'] ?? '') !=
            (baseline.voiceByLanguage['korean'] ?? '');
  }

  Future<void> _confirmDiscardAndPop() async {
    if (_saving || _discardDialogOpen || !mounted) return;
    _discardDialogOpen = true;
    try {
      final discard = await showDialog<bool>(
        animationStyle: AppMotion.style(context),
        context: context,
        builder: (dialogCtx) => AlertDialog(
          title: const Text('放弃未保存的更改？'),
          content: const Text('离开后，当前未保存的语音配置将会丢失。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogCtx, false),
              child: const Text('继续编辑'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogCtx, true),
              child: const Text('放弃'),
            ),
          ],
        ),
      );
      if (discard == true && mounted) {
        Navigator.of(context).pop();
      }
    } finally {
      _discardDialogOpen = false;
    }
  }

  String get _effectiveEndpoint => _endpointMode == _EndpointMode.azureRegion
      ? 'https://${_region.text.trim()}.tts.speech.microsoft.com/cognitiveservices/v1'
      : _endpoint.text.trim();

  String? get _draftCredential {
    final draft = _credential.text.trim();
    return draft.isEmpty ? null : draft;
  }

  CustomSsmlTtsConfig _config() => CustomSsmlTtsConfig(
        endpoint: _effectiveEndpoint,
        voiceId: _voice.text.trim(),
        displayName: _name.text.trim(),
        locale: _locale.text.trim(),
        authMode: _authMode,
        audioFormat:
            _originalConfig?.audioFormat ?? defaultCustomTtsAudioFormat,
        timeout: _originalConfig?.timeout ?? defaultCustomTtsTimeout,
        localeByLanguage: _originalConfig?.localeByLanguage ?? const {},
        voiceByLanguage: <String, String>{
          ...?_originalConfig?.voiceByLanguage,
          if (_zhVoice.text.trim().isNotEmpty) 'chinese': _zhVoice.text.trim(),
          if (_jaVoice.text.trim().isNotEmpty) 'japanese': _jaVoice.text.trim(),
          if (_koVoice.text.trim().isNotEmpty) 'korean': _koVoice.text.trim(),
        }..removeWhere((key, _) => switch (key) {
              'chinese' => _zhVoice.text.trim().isEmpty,
              'japanese' => _jaVoice.text.trim().isEmpty,
              'korean' => _koVoice.text.trim().isEmpty,
              _ => false,
            }),
      );

  void _invalidateVoiceCatalog() {
    if (_suppressVoiceCatalogInvalidation) return;
    _voicesGeneration++;
    if (!mounted) return;
    setState(() {
      _voicesLoading = false;
      _azureVoices = const [];
      _voicesMessage = null;
    });
  }

  bool _validate({bool saving = false, bool voicesOnly = false}) {
    final errors = <String, String>{};
    if (_endpointMode == _EndpointMode.azureRegion) {
      if (!RegExp(r'^[a-zA-Z][a-zA-Z0-9-]*$').hasMatch(_region.text.trim())) {
        errors['region'] = '请输入 Azure 区域名称，例如 eastasia。';
      }
    } else if (!isValidCustomTtsEndpoint(_effectiveEndpoint)) {
      errors['endpoint'] = '请输入有效 HTTPS endpoint（默认端口 443，不含账号密码）。';
    }
    if (!voicesOnly) {
      if (_voice.text.trim().isEmpty) errors['voice'] = '请填写音色 ID。';
      if (_locale.text.trim().isEmpty) errors['locale'] = '请填写语言，例如 zh-CN。';
      if (saving && _name.text.trim().isEmpty) {
        errors['name'] = '请填写便于识别的显示名称。';
      }
    }
    if (_authMode != CustomTtsAuthMode.none &&
        (_credential.text.contains('\r') || _credential.text.contains('\n'))) {
      errors['credential'] = '密钥 / Token 应为单行文本。';
    }
    setState(() {
      _fieldErrors
        ..clear()
        ..addAll(errors);
    });
    return errors.isEmpty;
  }

  Future<void> _loadAzureVoices() async {
    if (_saving || _voicesLoading) return;
    if (!_validate(voicesOnly: true)) {
      setState(() {
        _voicesError = true;
        _voicesMessage = '请检查连接与认证输入。';
      });
      return;
    }
    final source = Uri.tryParse(_effectiveEndpoint);
    if (_authMode != CustomTtsAuthMode.azureKey ||
        source == null ||
        !source.host.toLowerCase().endsWith('.tts.speech.microsoft.com')) {
      setState(() {
        _voicesError = true;
        _voicesMessage = '音色目录需要 Azure Key 和 Azure 区域 HTTPS endpoint。';
      });
      return;
    }
    final generation = ++_voicesGeneration;
    setState(() {
      _voicesLoading = true;
      _voicesError = false;
      _voicesMessage = '正在获取 Azure 音色目录…';
    });
    try {
      final voices = await widget.tts.listAzureVoices(
        endpoint: _effectiveEndpoint,
        locale: _locale.text.trim(),
        credentialOverride: _draftCredential,
      );
      if (!mounted || generation != _voicesGeneration) return;
      setState(() {
        _azureVoices = voices;
        _voicesMessage =
            voices.isEmpty ? '此语言没有返回可用音色。' : '已获取 ${voices.length} 个音色。';
      });
    } catch (error) {
      if (!mounted || generation != _voicesGeneration) return;
      setState(() {
        _voicesError = true;
        _voicesMessage = error is CustomTtsError
            ? _friendlyError(error)
            : '获取音色失败，请检查网络、区域与密钥后重试。';
      });
    } finally {
      if (mounted && generation == _voicesGeneration) {
        setState(() => _voicesLoading = false);
      }
    }
  }

  Future<void> _save() async {
    if (_saving) return;
    FocusScope.of(context).unfocus();
    if (!_validate(saving: true)) {
      setState(() {
        _saveError = true;
        _saveMessage = '请检查标记的输入项后再保存。';
      });
      unawaited(AppMotion.scrollTo(context, _scroll, 0));
      return;
    }
    final config = _config();
    final credential = _draftCredential;
    setState(() {
      _saving = true;
      _saveError = false;
      _saveMessage = null;
    });
    try {
      if (config.authMode == CustomTtsAuthMode.none) {
        await widget.tts.clearCredential();
      } else if (credential != null) {
        await widget.tts.saveCredential(credential);
      }
      final saved = await widget.preferences.setString(
          widget.metadataStorageKey, encodeCustomTtsMetadata(config));
      if (!saved) throw StateError('Metadata was not saved.');
      if (!mounted) return;
      _suppressVoiceCatalogInvalidation = true;
      try {
        _credential.clear();
      } finally {
        _suppressVoiceCatalogInvalidation = false;
      }
      setState(() {
        _baselineConfig = config;
        _baselineEndpointMode = _endpointMode;
        _saveMessage = '设置已保存；密钥仅保存在安全存储中。';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _saveError = true;
        _saveMessage = '保存失败，请检查设备存储后重试。草稿已保留。';
      });
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  bool _isCurrentPreview(int generation, Completer<void> abort) =>
      mounted && generation == _previewGeneration && !abort.isCompleted;

  Future<void> _preview() async {
    if (_saving) return;
    FocusScope.of(context).unfocus();
    final generation = ++_previewGeneration;
    final cleanup = _releasePreview();
    if (!_validate()) {
      setState(() {
        _previewBusy = false;
        _previewError = true;
        _previewMessage = '请检查连接、音色与认证输入后再试听。';
      });
      await cleanup;
      return;
    }
    final config = _config();
    final credential = _draftCredential;
    final abort = createCustomTtsAbortTrigger();
    _abort = abort;
    setState(() {
      _previewBusy = true;
      _previewError = false;
      _previewMessage = '正在生成试听…';
    });
    try {
      await cleanup;
      if (!_isCurrentPreview(generation, abort)) return;
      final player = widget.createPlayer();
      _player = player;
      final result = await widget.tts.synthesize(
        config: config,
        text: widget.previewText,
        abortTrigger: abort,
        credentialOverride: credential,
      );
      if (!_isCurrentPreview(generation, abort)) return;
      if (!result.isSuccess) {
        setState(() {
          _previewError = true;
          _previewMessage =
              result.error == null ? '试听生成失败。' : _friendlyError(result.error!);
          _previewBusy = false;
        });
        await _releasePreview();
        return;
      }
      setState(() => _previewMessage = '试听音频已生成，正在播放。');
      await player.play(result.audio!);
      if (_isCurrentPreview(generation, abort)) {
        setState(() => _previewBusy = false);
      }
    } catch (_) {
      if (!_isCurrentPreview(generation, abort)) return;
      setState(() {
        _previewError = true;
        _previewMessage = '试听播放失败，请检查音频服务与输出格式。';
        _previewBusy = false;
      });
      await _releasePreview();
    }
  }

  Future<void> _releasePreview() {
    final abort = _abort;
    _abort = null;
    if (abort != null && !abort.isCompleted) abort.complete();
    final player = _player;
    _player = null;
    _previewCleanup = _previewCleanup.then((_) async {
      if (player == null) return;
      try {
        await player.stop();
      } catch (_) {}
      try {
        await player.dispose();
      } catch (_) {}
    });
    return _previewCleanup;
  }

  Future<void> _stopPreview() {
    _previewGeneration++;
    final cleanup = _releasePreview();
    setState(() {
      _previewBusy = false;
      _previewError = false;
      _previewMessage = '试听已取消。';
    });
    return cleanup;
  }

  String _friendlyError(CustomTtsError error) => switch (error.code) {
        CustomTtsErrorCode.missingCredential =>
          '请填写密钥 / Token，或使用已安全保存的密钥；试听无需先保存。',
        CustomTtsErrorCode.invalidEndpoint => '请检查 HTTPS endpoint 与 Azure 区域。',
        CustomTtsErrorCode.timeout => '请求超时，请检查网络后重试。',
        CustomTtsErrorCode.network => '请求失败，请检查网络、区域与服务地址。',
        CustomTtsErrorCode.cancelled => '试听已取消。',
        _ => error.message,
      };

  @override
  void dispose() {
    _previewGeneration++;
    _voicesGeneration++;
    unawaited(_releasePreview());
    _scroll.dispose();
    for (final controller in [
      _endpoint,
      _region,
      _locale,
      _credential,
    ]) {
      controller.removeListener(_invalidateVoiceCatalog);
    }
    for (final controller in [
      _endpoint,
      _region,
      _voice,
      _name,
      _locale,
      _zhVoice,
      _jaVoice,
      _koVoice,
      _credential,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  Widget _field(String label, TextEditingController controller,
      {String? id,
      String? hint,
      String? helper,
      TextInputType? keyboardType,
      bool secret = false,
      double bottomMargin = 12,
      TextInputAction action = TextInputAction.next}) {
    final colors = Theme.of(context).colorScheme;
    final transparentBorder = OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: BorderSide.none,
    );
    return Padding(
      padding: EdgeInsets.only(bottom: bottomMargin),
      child: TextField(
        key: id == null ? null : ValueKey('custom-tts-$id'),
        controller: controller,
        enabled: !_saving,
        keyboardType: keyboardType,
        textInputAction: action,
        obscureText: secret && _hideCredential,
        enableSuggestions: false,
        autocorrect: false,
        onChanged: (_) {
          if (_fieldErrors.containsKey(id)) {
            setState(() => _fieldErrors.remove(id));
          }
        },
        decoration: InputDecoration(
          labelText: label,
          hintText: hint,
          helperText: helper,
          helperMaxLines: 5,
          errorText: _fieldErrors[id],
          errorMaxLines: 5,
          filled: true,
          fillColor: colors.surfaceContainerHigh,
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
          border: transparentBorder,
          enabledBorder: transparentBorder,
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(color: colors.primary, width: 1.5),
          ),
          errorBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(color: colors.error, width: 1.2),
          ),
          focusedErrorBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: BorderSide(color: colors.error, width: 1.5),
          ),
          suffixIcon: secret
              ? IconButton(
                  tooltip: _hideCredential ? '显示密钥' : '隐藏密钥',
                  onPressed: () =>
                      setState(() => _hideCredential = !_hideCredential),
                  icon: Icon(_hideCredential
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined),
                )
              : null,
        ),
      ),
    );
  }

  Widget _section(String title, IconData icon, List<Widget> children) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AppSectionTitle(title),
          Material(
            color: scheme.surfaceContainerLow,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
              side: BorderSide(
                color: scheme.outlineVariant.withValues(alpha: .25),
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: children,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _segmentedSelector<T>({
    required T value,
    required List<(T, String, IconData?)> options,
    required ValueChanged<T>? onChanged,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        final scaledText = MediaQuery.textScalerOf(context).scale(14);
        final useChips = constraints.maxWidth < options.length * 100 ||
            scaledText > 18;
        if (useChips) {
          return Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final option in options)
                M3ChoiceChip(
                  label: option.$2,
                  icon: option.$3,
                  selected: option.$1 == value,
                  onSelected: onChanged == null
                      ? null
                      : (_) => onChanged(option.$1),
                ),
            ],
          );
        }
        final showIcon = constraints.maxWidth >= options.length * 124;
        return Material(
          color: scheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(14),
          clipBehavior: Clip.antiAlias,
          child: Padding(
            padding: const EdgeInsets.all(4),
            child: Row(
              children: [
                for (final option in options)
                  Expanded(
                    child: Semantics(
                      selected: option.$1 == value,
                      button: true,
                      child: Material(
                        color: option.$1 == value
                            ? scheme.secondaryContainer
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(10),
                        clipBehavior: Clip.antiAlias,
                        child: InkWell(
                          onTap: onChanged == null
                              ? null
                              : () => onChanged(option.$1),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 10,
                            ),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                if (showIcon && option.$3 != null) ...[
                                  Icon(
                                    option.$3,
                                    size: 16,
                                    color: option.$1 == value
                                        ? scheme.onSecondaryContainer
                                        : scheme.onSurfaceVariant,
                                  ),
                                  const SizedBox(width: 6),
                                ],
                                Flexible(
                                  child: Text(
                                    option.$2,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style:
                                        theme.textTheme.labelMedium?.copyWith(
                                      fontWeight: option.$1 == value
                                          ? FontWeight.w600
                                          : FontWeight.w500,
                                      color: option.$1 == value
                                          ? scheme.onSecondaryContainer
                                          : scheme.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _languageOverridesSection() {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final configuredCount = [_zhVoice, _jaVoice, _koVoice]
        .where((c) => c.text.trim().isNotEmpty)
        .length;
    final summary = configuredCount == 0
        ? '留空时使用上方默认音色'
        : '已自定义 $configuredCount 种语言';
    return Material(
      color: colors.surfaceContainerHigh.withValues(alpha: .55),
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: _saving
                ? null
                : () => setState(
                    () => _showLanguageOverrides = !_showLanguageOverrides),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(
                children: [
                  const AppSettingIcon(Icons.language_rounded),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '分语言音色（可选）',
                          style: theme.textTheme.bodyLarge
                              ?.copyWith(fontWeight: FontWeight.w500),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          summary,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Icon(
                    _showLanguageOverrides
                        ? Icons.keyboard_arrow_up_rounded
                        : Icons.keyboard_arrow_down_rounded,
                    color: colors.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ),
          if (_showLanguageOverrides)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _field('中文音色 ID', _zhVoice,
                      hint: '例如 zh-CN-XiaoxiaoNeural'),
                  _field('日语音色 ID', _jaVoice,
                      hint: '例如 ja-JP-NanamiNeural'),
                  _field('韩语音色 ID', _koVoice,
                      hint: '例如 ko-KR-SunHiNeural', bottomMargin: 0),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _pickAzureVoice() async {
    final picked = await showTtsOptionSheet<String>(
      context: context,
      title: '选择 Azure 音色',
      icon: Icons.record_voice_over_outlined,
      selected: _voice.text,
      options: [
        for (final voice in _azureVoices)
          TtsPickerOption(
            value: voice.id,
            title: '${voice.name} · ${voice.locale}',
            subtitle: voice.id,
            icon: Icons.graphic_eq_rounded,
          ),
      ],
    );
    if (picked == null || !mounted) return;
    final voice =
        _azureVoices.where((candidate) => candidate.id == picked).firstOrNull;
    if (voice == null) return;
    _suppressVoiceCatalogInvalidation = true;
    try {
      _voice.text = voice.id;
      _name.text = voice.name;
      _locale.text = voice.locale;
    } finally {
      _suppressVoiceCatalogInvalidation = false;
    }
    setState(() {
      _fieldErrors.remove('voice');
      _fieldErrors.remove('name');
      _fieldErrors.remove('locale');
    });
  }

  Widget _status(String? message, bool error, String id) {
    if (message == null) return const SizedBox.shrink();
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Semantics(
        liveRegion: true,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: error
                ? colors.errorContainer.withValues(alpha: .55)
                : colors.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                error
                    ? Icons.error_outline_rounded
                    : Icons.info_outline_rounded,
                size: 18,
                color: error ? colors.error : colors.primary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  message,
                  key: ValueKey(id),
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color:
                            error ? colors.onErrorContainer : colors.onSurface,
                        height: 1.4,
                      ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _progress() => const SizedBox.square(
        dimension: 18,
        child: MotionProgressIndicator(strokeWidth: 2),
      );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return ListenableBuilder(
      listenable: Listenable.merge([
        _endpoint,
        _region,
        _voice,
        _name,
        _locale,
        _zhVoice,
        _jaVoice,
        _koVoice,
        _credential,
      ]),
      builder: (context, _) {
        final matchedVoice = _azureVoices
            .where((voice) => voice.id == _voice.text)
            .firstOrNull;
        final dirty = _isDirty;
        return PopScope(
          canPop: !dirty && !_saving,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) unawaited(_confirmDiscardAndPop());
          },
          child: Scaffold(
            appBar: AppBar(
              title: const Text('自定义语音服务'),
              actions: [
                IconButton(
                  tooltip: '保存设置',
                  onPressed: _saving ? null : _save,
                  icon: const Icon(Icons.save_outlined),
                ),
              ],
            ),
            body: SafeArea(
              top: false,
              bottom: false,
              child: SingleChildScrollView(
                controller: _scroll,
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                padding: EdgeInsets.fromLTRB(
                  16,
                  12,
                  16,
                  24 + MediaQuery.paddingOf(context).bottom,
                ),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _section('连接', Icons.cloud_outlined, [
                    _segmentedSelector<_EndpointMode>(
                      value: _endpointMode,
                      options: const [
                        (
                          _EndpointMode.azureRegion,
                          'Azure 区域',
                          Icons.cloud_outlined,
                        ),
                        (
                          _EndpointMode.fullUrl,
                          '完整 HTTPS',
                          Icons.link_rounded,
                        ),
                      ],
                      onChanged: _saving
                          ? null
                          : (value) {
                              if (value == _endpointMode) return;
                              if (value == _EndpointMode.fullUrl &&
                                  _endpoint.text.isEmpty) {
                                _endpoint.text = _effectiveEndpoint;
                              }
                              setState(() {
                                _endpointMode = value;
                                _fieldErrors.clear();
                              });
                              _invalidateVoiceCatalog();
                            },
                    ),
                    const SizedBox(height: 14),
                    if (_endpointMode == _EndpointMode.azureRegion)
                      _field('Azure 区域', _region,
                          id: 'region',
                          hint: '例如 eastasia、eastus',
                          helper: '填写 Azure Speech 资源所在区域，自动生成标准 HTTPS 地址。',
                          bottomMargin: 0)
                    else
                      _field('完整 HTTPS endpoint', _endpoint,
                          id: 'endpoint',
                          hint: defaultMicrosoftSpeechEndpoint,
                          keyboardType: TextInputType.url,
                          helper: '保留完整路径；支持 Microsoft Speech REST 兼容服务。',
                          bottomMargin: 0),
                  ]),
                  _section('音色', Icons.record_voice_over_outlined, [
                    _field('音色 ID', _voice,
                        id: 'voice', hint: '例如 zh-CN-XiaoxiaoNeural'),
                    _field('显示名称', _name,
                        id: 'name', helper: '用于识别此配置；仅保存时必填。'),
                    _field('语言', _locale,
                        id: 'locale', hint: '例如 zh-CN、ja-JP、en-US'),
                    _languageOverridesSection(),
                    if (_authMode == CustomTtsAuthMode.azureKey) ...[
                      const SizedBox(height: 12),
                      OutlinedButton.icon(
                        key: const ValueKey('custom-tts-load-voices'),
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(0, 44),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 10,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                        onPressed: _voicesLoading || _saving
                            ? null
                            : _loadAzureVoices,
                        icon: _voicesLoading
                            ? _progress()
                            : const Icon(Icons.refresh_rounded),
                        label: Text(
                            _voicesLoading ? '正在获取音色…' : '获取 Azure 音色列表'),
                      ),
                      if (_azureVoices.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        Material(
                          color: colors.surfaceContainerHigh,
                          borderRadius: BorderRadius.circular(14),
                          clipBehavior: Clip.antiAlias,
                          child: ListTile(
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 4,
                            ),
                            leading:
                                const AppSettingIcon(Icons.graphic_eq_rounded),
                            title: const Text('选择 Azure 音色'),
                            subtitle: Text(
                              matchedVoice != null
                                  ? '${matchedVoice.name} · ${matchedVoice.locale}'
                                  : '共 ${_azureVoices.length} 个可用音色，点击选择',
                            ),
                            trailing: const Icon(Icons.chevron_right_rounded),
                            onTap: _saving ? null : _pickAzureVoice,
                          ),
                        ),
                      ],
                      _status(_voicesMessage, _voicesError,
                          'custom-tts-voices-status'),
                    ],
                  ]),
                  _section('认证', Icons.key_outlined, [
                    _segmentedSelector<CustomTtsAuthMode>(
                      value: _authMode,
                      options: const [
                        (
                          CustomTtsAuthMode.azureKey,
                          'Azure Key',
                          Icons.key_outlined,
                        ),
                        (
                          CustomTtsAuthMode.bearer,
                          'Bearer Token',
                          Icons.verified_user_outlined,
                        ),
                        (
                          CustomTtsAuthMode.none,
                          '无认证',
                          Icons.no_encryption_outlined,
                        ),
                      ],
                      onChanged: _saving
                          ? null
                          : (value) {
                              if (value == _authMode) return;
                              setState(() {
                                _authMode = value;
                                _fieldErrors.remove('credential');
                              });
                              _invalidateVoiceCatalog();
                            },
                    ),
                    const SizedBox(height: 14),
                    if (_authMode != CustomTtsAuthMode.none)
                      _field('密钥 / Token（单独安全保存）', _credential,
                          id: 'credential',
                          hint: '留空使用已保存密钥',
                          helper: '草稿可直接用于试听和获取音色，无需先保存；保存成功后清空此处。',
                          secret: true,
                          bottomMargin: 0,
                          action: TextInputAction.done)
                    else
                      Text(
                        '当前不发送认证信息；保存时将清除已有密钥。',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                          height: 1.4,
                        ),
                      ),
                  ]),
                  _section('试听', Icons.headphones_outlined, [
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: colors.surfaceContainerHigh,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            Icons.format_quote_rounded,
                            size: 18,
                            color: colors.primary,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              widget.previewText,
                              style: theme.textTheme.bodyLarge,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color:
                            colors.secondaryContainer.withValues(alpha: .42),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            Icons.info_outline_rounded,
                            size: 18,
                            color: colors.onSecondaryContainer,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              '计费提示：试听及正文朗读会调用所配置的服务，可能按字符或请求计费。正文发送提示：使用此服务朗读时，正文文本会发送至该 endpoint。',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: colors.onSecondaryContainer,
                                height: 1.4,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                    Wrap(spacing: 10, runSpacing: 8, children: [
                      OutlinedButton.icon(
                        key: const ValueKey('custom-tts-preview'),
                        style: OutlinedButton.styleFrom(
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                        onPressed: _saving ? null : _preview,
                        icon: _previewBusy
                            ? _progress()
                            : const Icon(Icons.play_arrow_rounded),
                        label: Text(_previewBusy ? '再次试听' : '试听'),
                      ),
                      if (_previewBusy || _player != null)
                        OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                          onPressed: _stopPreview,
                          icon: const Icon(Icons.stop_rounded),
                          label: const Text('取消试听'),
                        ),
                    ]),
                    _status(_previewMessage, _previewError,
                        'custom-tts-preview-status'),
                  ]),
                  FilledButton.icon(
                    key: const ValueKey('custom-tts-save'),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size.fromHeight(48),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16),
                      ),
                    ),
                    onPressed: _saving ? null : _save,
                    icon:
                        _saving ? _progress() : const Icon(Icons.save_outlined),
                    label: Text(_saving ? '正在保存…' : '保存'),
                  ),
                  _status(_saveMessage, _saveError, 'custom-tts-status'),
                ],
              ),
            ),
          ),
        ),
      ),
        ),
        );
      },
    );
  }
}

abstract interface class CustomTtsAudioHandlerAdapter {
  Future<void> playMp3(Uint8List bytes);
  Future<void> stop();
  Future<void> dispose();
}

class AudioHandlerCustomTtsPreviewPlayer implements CustomTtsPreviewPlayer {
  AudioHandlerCustomTtsPreviewPlayer(this.handler);
  final CustomTtsAudioHandlerAdapter handler;
  @override
  Future<void> play(Uint8List mp3Bytes) => handler.playMp3(mp3Bytes);
  @override
  Future<void> stop() => handler.stop();
  @override
  Future<void> dispose() => handler.dispose();
}

class ReaderAudioHandlerTtsAdapter implements CustomTtsAudioHandlerAdapter {
  ReaderAudioHandlerTtsAdapter(this.handler);
  final ReaderAudioHandler handler;
  static int _nextSourceId = 0;
  final String _sourceId =
      'custom-preview:${DateTime.now().microsecondsSinceEpoch}:${_nextSourceId++}';
  int _revision = 0;

  @override
  Future<void> playMp3(Uint8List bytes) async {
    final revision = ++_revision;
    if (handler.ttsOwnerKey != null || handler.speechSessionOwnerKey != null) {
      await handler.stop();
    }
    if (revision != _revision) return;
    final isWav = bytes.length >= 12 &&
        String.fromCharCodes(bytes.take(4)) == 'RIFF' &&
        String.fromCharCodes(bytes.skip(8).take(4)) == 'WAVE';
    await handler.playBytes(bytes,
        title: '自定义语音试听',
        id: _sourceId,
        contentType: isWav ? 'audio/wav' : 'audio/mpeg');
  }

  @override
  Future<void> stop() async {
    ++_revision;
    if (handler.mediaItem.valueOrNull?.id == _sourceId) await handler.stop();
  }

  @override
  Future<void> dispose() async {
  }
}
