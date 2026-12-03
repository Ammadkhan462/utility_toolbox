import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:utility_toolbox/core/tools/tool_registry.dart';
import 'package:utility_toolbox/core/widgets/premium_button.dart';
import 'package:utility_toolbox/core/widgets/tool_scaffold.dart';
import 'package:utility_toolbox/features/currency_converter/currency_data.dart' show flagEmoji;
import 'package:utility_toolbox/features/percentage_calculator/calc_widgets.dart';
import 'package:utility_toolbox/features/sim_codes/sim_codes_data.dart';
import 'package:utility_toolbox/features/sim_codes/sim_codes_logic.dart';
import 'package:utility_toolbox/l10n/gen/app_localizations.dart';

/// One-tap balance, data, own-number and helpline codes for the user's
/// mobile network. Codes open in the phone's dialer (or SMS app); this
/// screen never places a call or sends anything itself.
class SimCodesScreen extends StatefulWidget {
  const SimCodesScreen({super.key});

  @override
  State<SimCodesScreen> createState() => _SimCodesScreenState();
}

const _kCountry = 'sim_codes_country';
const _kOperators = 'sim_codes_operators';
const _kCustom = 'sim_codes_custom';

// Unicode LEFT-TO-RIGHT ISOLATE / POP DIRECTIONAL ISOLATE: keeps "*111#"
// readable inside Arabic / Urdu sentences.
final _lri = String.fromCharCode(0x2066);
final _pdi = String.fromCharCode(0x2069);

String _ltr(String s) => '$_lri$s$_pdi';

class _SimCodesScreenState extends State<SimCodesScreen> {
  final _search = TextEditingController();
  SharedPreferences? _prefs;
  bool _loaded = false;
  bool _setup = false;
  String? _country;
  List<String> _operators = [];
  int _active = 0;
  List<CustomSimCode> _custom = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    final region = WidgetsBinding.instance.platformDispatcher.locale.countryCode;
    final saved = prefs.getStringList(_kOperators);
    setState(() {
      _prefs = prefs;
      _country = defaultSimCountry(prefs.getString(_kCountry)) ?? defaultSimCountry(region);
      _operators = (saved ?? []).where((id) => simOperatorById(id) != null).toList();
      _custom = decodeCustomCodes(prefs.getString(_kCustom));
      _setup = saved == null;
      _loaded = true;
    });
  }

  Future<void> _finishSetup() async {
    final country = _country;
    setState(() {
      _operators = _operators.where((id) => simOperatorById(id)?.country == country).toList();
      _active = 0;
      _setup = false;
    });
    if (country != null) await _prefs?.setString(_kCountry, country);
    await _prefs?.setStringList(_kOperators, _operators);
  }

  Future<void> _saveCustom() async => _prefs?.setString(_kCustom, encodeCustomCodes(_custom));

  void _snack(String text) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _launch(Uri uri) async {
    final l = AppLocalizations.of(context);
    var ok = false;
    try {
      ok = await launchUrl(uri);
    } catch (_) {
      ok = false;
    }
    if (!ok && mounted) _snack(l.simCodesOpenFailed);
  }

  Future<void> _copy(String code) async {
    final l = AppLocalizations.of(context);
    await Clipboard.setData(ClipboardData(text: code));
    if (mounted) _snack(l.commonCopied);
  }

  Future<void> _addCustom() async {
    final added = await showDialog<CustomSimCode>(
      context: context,
      builder: (_) => const _AddCodeDialog(),
    );
    if (added == null || !mounted) return;
    setState(() => _custom = [..._custom, added]);
    await _saveCustom();
  }

  Future<void> _removeCustom(CustomSimCode code) async {
    final l = AppLocalizations.of(context);
    final index = _custom.indexOf(code);
    if (index < 0) return;
    setState(() => _custom = [..._custom]..removeAt(index));
    await _saveCustom();
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(l.simCodesDeleted),
          action: SnackBarAction(
            label: l.commonUndo,
            onPressed: () {
              if (!mounted) return;
              setState(() {
                final i = index.clamp(0, _custom.length);
                _custom = [..._custom]..insert(i, code);
              });
              _saveCustom();
            },
          ),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final accent = ToolRegistry.byId('sim_codes')?.accent ?? const Color(0xFF2ECC8A);

    Widget body;
    if (!_loaded) {
      body = const SizedBox.shrink();
    } else if (_setup) {
      body = _SetupView(
        accent: accent,
        country: _country,
        selected: _operators,
        onCountry: (c) => setState(() {
          if (c != _country) _operators = [];
          _country = c;
        }),
        onToggle: (id) => setState(() => _operators = toggleOperator(_operators, id)),
      );
    } else {
      body = _mainView(context, l, accent);
    }

    return ToolScaffold(
      title: l.toolSimCodesTitle,
      accentColor: accent,
      actions: [
        if (_loaded && !_setup)
          IconButton(
            tooltip: l.simCodesChangeNetwork,
            icon: const Icon(Icons.tune_rounded),
            onPressed: () => setState(() => _setup = true),
          ),
      ],
      bottomBar: _loaded && _setup
          ? Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 16, 8),
              child: PremiumButton(
                label: l.commonDone,
                icon: Icons.check_rounded,
                accent: accent,
                onPressed: _country == null ? null : _finishSetup,
              ),
            )
          : null,
      body: body,
    );
  }

  Widget _mainView(BuildContext context, AppLocalizations l, Color accent) {
    final theme = Theme.of(context);
    final query = _search.text.trim();
    final ops = [for (final id in _operators) simOperatorById(id)!];
    final active = ops.isEmpty ? null : ops[_active.clamp(0, ops.length - 1)];

    return ListView(
      padding: EdgeInsetsDirectional.fromSTEB(16, 12, 16, MediaQuery.viewInsetsOf(context).bottom + 24),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      children: [
        TextField(
          controller: _search,
          textInputAction: TextInputAction.search,
          decoration: InputDecoration(
            hintText: l.simCodesSearchHint,
            prefixIcon: const Icon(Icons.search_rounded),
            suffixIcon: _search.text.isEmpty
                ? null
                : IconButton(
                    tooltip: l.commonClear,
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => setState(_search.clear),
                  ),
          ),
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 16),
        if (query.isNotEmpty)
          ..._searchResults(context, l, query)
        else ...[
          if (ops.length > 1) ...[
            SegmentedButton<int>(
              showSelectedIcon: false,
              segments: [
                for (var i = 0; i < ops.length; i++)
                  ButtonSegment(
                    value: i,
                    icon: _OperatorAvatar(operator: ops[i], size: 24),
                    label: Text(ops[i].name, overflow: TextOverflow.ellipsis),
                  ),
              ],
              selected: {_active.clamp(0, ops.length - 1)},
              onSelectionChanged: (s) => setState(() => _active = s.first),
            ),
            const SizedBox(height: 16),
          ] else if (active != null) ...[
            _OperatorHeader(operator: active),
            const SizedBox(height: 12),
          ],
          if (active == null)
            _NoNetworkCard(accent: accent, onChoose: () => setState(() => _setup = true))
          else
            for (final kind in SimCodeKind.values)
              if (active.codeFor(kind) case final code?)
                Padding(
                  padding: const EdgeInsetsDirectional.only(bottom: 12),
                  child: _CodeCard(
                    accent: accent,
                    kind: kind,
                    code: code,
                    onLaunch: () => _launch(launchUriFor(code)),
                    onCopy: () => _copy(code.display),
                  ),
                ),
          const SizedBox(height: 12),
          _customSection(context, l, accent),
        ],
        const SizedBox(height: 20),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.info_outline_rounded, size: 18, color: theme.colorScheme.onSurfaceVariant),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '${l.simCodesNote}\n${l.simCodesPrivacy}',
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
            ),
          ],
        ),
      ],
    );
  }

  List<Widget> _searchResults(BuildContext context, AppLocalizations l, String query) {
    final theme = Theme.of(context);
    final hits = searchSimCodes(
      query,
      kindLabel: (k) => _kindTitle(l, k),
      countryName: (iso) => _countryName(l, iso),
    );
    final q = query.toLowerCase();
    final custom = _custom
        .where((c) => c.label.toLowerCase().contains(q) || c.code.contains(q))
        .toList();
    if (hits.isEmpty && custom.isEmpty) {
      return [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 32),
          child: Text(
            l.simCodesNoResults,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyLarge?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        ),
      ];
    }
    return [
      ListCard(
        children: [
          for (final c in custom)
            _CustomTile(
              code: c,
              onLaunch: () => _launch(dialUri(c.code)),
              onCopy: () => _copy(c.code),
              onDelete: () => _removeCustom(c),
            ),
          for (final h in hits)
            _HitTile(
              hit: h,
              title: '${h.operator.name} · ${_kindTitle(l, h.code.kind)}',
              countryFlag: flagEmoji(h.operator.country),
              onLaunch: () => _launch(launchUriFor(h.code)),
              onCopy: () => _copy(h.code.display),
            ),
        ],
      ),
    ];
  }

  Widget _customSection(BuildContext context, AppLocalizations l, Color accent) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsetsDirectional.only(start: 4, bottom: 8),
          child: Text(
            l.simCodesMyCodes,
            style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
          ),
        ),
        if (_custom.isEmpty)
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 4, bottom: 8),
            child: Text(
              l.simCodesMyCodesHint,
              style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          )
        else ...[
          ListCard(
            children: [
              for (final c in _custom)
                _CustomTile(
                  code: c,
                  onLaunch: () => _launch(dialUri(c.code)),
                  onCopy: () => _copy(c.code),
                  onDelete: () => _removeCustom(c),
                ),
            ],
          ),
          const SizedBox(height: 8),
        ],
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: OutlinedButton.icon(
            onPressed: _addCustom,
            icon: const Icon(Icons.add_rounded),
            label: Text(l.simCodesAddCode),
          ),
        ),
      ],
    );
  }
}

String _countryName(AppLocalizations l, String iso) => switch (iso) {
  'PK' => l.simCodesCountryPK,
  'IN' => l.simCodesCountryIN,
  'BD' => l.simCodesCountryBD,
  'ID' => l.simCodesCountryID,
  _ => iso,
};

String _kindTitle(AppLocalizations l, SimCodeKind k) => switch (k) {
  SimCodeKind.balance => l.simCodesBalance,
  SimCodeKind.data => l.simCodesData,
  SimCodeKind.myNumber => l.simCodesMyNumber,
  SimCodeKind.packages => l.simCodesPackages,
  SimCodeKind.care => l.simCodesCare,
  SimCodeKind.advance => l.simCodesAdvance,
  SimCodeKind.dnd => l.simCodesDnd,
};

String _kindDesc(AppLocalizations l, SimCodeKind k) => switch (k) {
  SimCodeKind.balance => l.simCodesBalanceDesc,
  SimCodeKind.data => l.simCodesDataDesc,
  SimCodeKind.myNumber => l.simCodesMyNumberDesc,
  SimCodeKind.packages => l.simCodesPackagesDesc,
  SimCodeKind.care => l.simCodesCareDesc,
  SimCodeKind.advance => l.simCodesAdvanceDesc,
  SimCodeKind.dnd => l.simCodesDndDesc,
};

IconData _kindIcon(SimCodeKind k) => switch (k) {
  SimCodeKind.balance => Icons.account_balance_wallet_rounded,
  SimCodeKind.data => Icons.data_usage_rounded,
  SimCodeKind.myNumber => Icons.badge_rounded,
  SimCodeKind.packages => Icons.inventory_2_rounded,
  SimCodeKind.care => Icons.support_agent_rounded,
  SimCodeKind.advance => Icons.savings_rounded,
  SimCodeKind.dnd => Icons.do_not_disturb_on_rounded,
};

/// The line under an SMS code: what to send, and where.
String _smsLine(AppLocalizations l, SimCode code) => code.code.isEmpty
    ? l.simCodesSmsEmpty(_ltr(code.sms!))
    : l.simCodesSmsTo(_ltr(code.code), _ltr(code.sms!));

// ── Setup ───────────────────────────────────────────────────────────────────

class _SetupView extends StatelessWidget {
  const _SetupView({
    required this.accent,
    required this.country,
    required this.selected,
    required this.onCountry,
    required this.onToggle,
  });

  final Color accent;
  final String? country;
  final List<String> selected;
  final ValueChanged<String> onCountry;
  final ValueChanged<String> onToggle;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final ops = country == null ? const <SimOperator>[] : simOperatorsIn(country!);
    final titleStyle = theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700);

    return ListView(
      padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 16, 24),
      children: [
        Text(
          l.simCodesSetupIntro,
          style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
        const SizedBox(height: 20),
        Text(l.simCodesCountry, style: titleStyle),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final iso in simCountries)
              ChoiceChip(
                avatar: ExcludeSemantics(child: Text(flagEmoji(iso), style: const TextStyle(fontSize: 18))),
                label: Text(_countryName(l, iso)),
                selected: iso == country,
                showCheckmark: false,
                materialTapTargetSize: MaterialTapTargetSize.padded,
                onSelected: (_) => onCountry(iso),
              ),
          ],
        ),
        if (country != null) ...[
          const SizedBox(height: 24),
          Text(l.simCodesNetwork, style: titleStyle),
          const SizedBox(height: 4),
          Text(
            l.simCodesNetworkHint,
            style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
          const SizedBox(height: 10),
          ListCard(
            children: [
              for (final op in ops)
                _OperatorChoice(
                  operator: op,
                  slot: selected.indexOf(op.id),
                  accent: accent,
                  onTap: () => onToggle(op.id),
                ),
            ],
          ),
        ],
        const SizedBox(height: 20),
        Text(
          l.simCodesNote,
          textAlign: TextAlign.center,
          style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
      ],
    );
  }
}

class _OperatorChoice extends StatelessWidget {
  const _OperatorChoice({
    required this.operator,
    required this.slot,
    required this.accent,
    required this.onTap,
  });

  final SimOperator operator;

  /// 0 / 1 = picked as SIM 1 / SIM 2, -1 = not picked.
  final int slot;
  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final picked = slot >= 0;
    return Semantics(
      selected: picked,
      child: ListTile(
        minTileHeight: 56,
        leading: _OperatorAvatar(operator: operator, size: 36),
        title: Text(operator.name, style: const TextStyle(fontWeight: FontWeight.w600)),
        trailing: picked
            ? Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    l.simCodesSimSlot(slot + 1),
                    style: TextStyle(color: accent, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(width: 6),
                  Icon(Icons.check_circle_rounded, color: accent),
                ],
              )
            : const Icon(Icons.radio_button_unchecked_rounded),
        onTap: onTap,
      ),
    );
  }
}

// ── Main view pieces ──────────────────────────────────────────────────────────

class _OperatorAvatar extends StatelessWidget {
  const _OperatorAvatar({required this.operator, required this.size});

  final SimOperator operator;
  final double size;

  @override
  Widget build(BuildContext context) {
    final bg = Color(operator.color);
    final fg = bg.computeLuminance() > 0.5 ? Colors.black87 : Colors.white;
    return ExcludeSemantics(
      child: Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(color: bg, shape: BoxShape.circle),
        child: Text(
          operator.name.characters.first,
          textScaler: TextScaler.noScaling,
          style: TextStyle(color: fg, fontWeight: FontWeight.w800, fontSize: size * 0.45),
        ),
      ),
    );
  }
}

class _OperatorHeader extends StatelessWidget {
  const _OperatorHeader({required this.operator});

  final SimOperator operator;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return MergeSemantics(
      child: Row(
        children: [
          _OperatorAvatar(operator: operator, size: 40),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(operator.name, style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
                Text(
                  '${flagEmoji(operator.country)} ${_countryName(l, operator.country)}',
                  style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _NoNetworkCard extends StatelessWidget {
  const _NoNetworkCard({required this.accent, required this.onChoose});

  final Color accent;
  final VoidCallback onChoose;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return CalcCard(
      accent: accent,
      title: l.simCodesNoNetwork,
      icon: Icons.sim_card_alert_rounded,
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: FilledButton.icon(
          onPressed: onChoose,
          icon: const Icon(Icons.tune_rounded),
          label: Text(l.simCodesChangeNetwork),
        ),
      ),
    );
  }
}

class _CodeCard extends StatelessWidget {
  const _CodeCard({
    required this.accent,
    required this.kind,
    required this.code,
    required this.onLaunch,
    required this.onCopy,
  });

  final Color accent;
  final SimCodeKind kind;
  final SimCode code;
  final VoidCallback onLaunch;
  final VoidCallback onCopy;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final title = _kindTitle(l, kind);
    final muted = theme.colorScheme.onSurfaceVariant;

    return Material(
      color: theme.colorScheme.surface,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: theme.colorScheme.outline.withValues(alpha: 0.5)),
      ),
      child: InkWell(
        onLongPress: onCopy,
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(16, 16, 12, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              MergeSemantics(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        color: accent.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Icon(_kindIcon(kind), color: accent),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(title, style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                          const SizedBox(height: 2),
                          Text(_kindDesc(l, kind), style: theme.textTheme.bodySmall?.copyWith(color: muted)),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                runSpacing: 8,
                children: [
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Semantics(
                        label: title,
                        child: SelectableText(
                          code.display,
                          textDirection: TextDirection.ltr,
                          style: theme.textTheme.headlineSmall?.copyWith(
                            fontWeight: FontWeight.w800,
                            letterSpacing: 1,
                            color: accent,
                          ),
                        ),
                      ),
                      if (code.isSms)
                        Text(_smsLine(l, code), style: theme.textTheme.bodySmall?.copyWith(color: muted))
                      else if (code.menu)
                        Padding(
                          padding: const EdgeInsetsDirectional.only(top: 2),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.menu_open_rounded, size: 16, color: muted),
                              const SizedBox(width: 4),
                              Flexible(
                                child: Text(
                                  l.simCodesOpensMenu,
                                  style: theme.textTheme.bodySmall?.copyWith(color: muted),
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: l.simCodesCopyCode,
                        icon: const Icon(Icons.copy_rounded),
                        onPressed: onCopy,
                      ),
                      const SizedBox(width: 4),
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          minimumSize: const Size(48, 48),
                          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                        ),
                        onPressed: onLaunch,
                        icon: Icon(code.isSms ? Icons.sms_rounded : Icons.call_rounded, size: 20),
                        label: Text(code.isSms ? l.simCodesText : l.simCodesDial),
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HitTile extends StatelessWidget {
  const _HitTile({
    required this.hit,
    required this.title,
    required this.countryFlag,
    required this.onLaunch,
    required this.onCopy,
  });

  final SimCodeHit hit;
  final String title;
  final String countryFlag;
  final VoidCallback onLaunch;
  final VoidCallback onCopy;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final code = hit.code;
    return ListTile(
      minTileHeight: 64,
      leading: _OperatorAvatar(operator: hit.operator, size: 36),
      title: Text('$countryFlag $title', style: const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: Text(
        code.isSms ? _smsLine(l, code) : code.display,
        textDirection: code.isSms ? null : TextDirection.ltr,
        style: const TextStyle(fontWeight: FontWeight.w700),
      ),
      onTap: onLaunch,
      onLongPress: onCopy,
      trailing: IconButton(
        tooltip: code.isSms ? l.simCodesText : l.simCodesDial,
        icon: Icon(code.isSms ? Icons.sms_rounded : Icons.call_rounded),
        onPressed: onLaunch,
      ),
    );
  }
}

enum _CustomAction { copy, delete }

class _CustomTile extends StatelessWidget {
  const _CustomTile({
    required this.code,
    required this.onLaunch,
    required this.onCopy,
    required this.onDelete,
  });

  final CustomSimCode code;
  final VoidCallback onLaunch;
  final VoidCallback onCopy;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return ListTile(
      minTileHeight: 64,
      leading: const Icon(Icons.star_rounded),
      title: Text(code.label, style: const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: Text(
        code.code,
        textDirection: TextDirection.ltr,
        style: const TextStyle(fontWeight: FontWeight.w700),
      ),
      onTap: onLaunch,
      onLongPress: onCopy,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: l.simCodesDial,
            icon: const Icon(Icons.call_rounded),
            onPressed: onLaunch,
          ),
          PopupMenuButton<_CustomAction>(
            onSelected: (a) => switch (a) {
              _CustomAction.copy => onCopy(),
              _CustomAction.delete => onDelete(),
            },
            itemBuilder: (_) => [
              PopupMenuItem(value: _CustomAction.copy, child: Text(l.simCodesCopyCode)),
              PopupMenuItem(value: _CustomAction.delete, child: Text(l.commonDelete)),
            ],
          ),
        ],
      ),
    );
  }
}

class _AddCodeDialog extends StatefulWidget {
  const _AddCodeDialog();

  @override
  State<_AddCodeDialog> createState() => _AddCodeDialogState();
}

class _AddCodeDialogState extends State<_AddCodeDialog> {
  final _label = TextEditingController();
  final _code = TextEditingController();
  bool _showErrors = false;

  @override
  void dispose() {
    _label.dispose();
    _code.dispose();
    super.dispose();
  }

  void _save() {
    final label = _label.text.trim();
    if (label.isEmpty || !isValidCode(_code.text)) {
      setState(() => _showErrors = true);
      return;
    }
    Navigator.of(context).pop(CustomSimCode(label, normalizeCode(_code.text)));
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(l.simCodesAddCode),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _label,
              autofocus: true,
              textCapitalization: TextCapitalization.sentences,
              textInputAction: TextInputAction.next,
              inputFormatters: [LengthLimitingTextInputFormatter(40)],
              decoration: InputDecoration(
                labelText: l.simCodesName,
                errorText: _showErrors && _label.text.trim().isEmpty ? l.simCodesNameEmpty : null,
              ),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _code,
              keyboardType: TextInputType.phone,
              textDirection: TextDirection.ltr,
              textInputAction: TextInputAction.done,
              inputFormatters: [
                FilteringTextInputFormatter.allow(RegExp(r'[0-9*#+ ٠-٩۰-۹०-९০-৯]')),
                LengthLimitingTextInputFormatter(40),
              ],
              decoration: InputDecoration(
                labelText: l.simCodesCode,
                hintText: '*123#',
                hintTextDirection: TextDirection.ltr,
                errorText: _showErrors && !isValidCode(_code.text) ? l.simCodesCodeInvalid : null,
                errorMaxLines: 2,
              ),
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _save(),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(l.commonCancel)),
        FilledButton(onPressed: _save, child: Text(l.commonSave)),
      ],
    );
  }
}
