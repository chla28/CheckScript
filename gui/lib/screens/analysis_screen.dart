/// Écran d'analyse d'un script : source annotée à gauche, notes et problèmes
/// à droite ; actions ouvrir, relancer, corriger, exporter, référence.
library;

import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:check_script/check_script.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../app_state.dart';
import '../code_style.dart';
import '../editor.dart';
import '../help/help_content.dart';
import '../help/help_screen.dart';
import '../help/tips.dart';
import '../strings.dart';
import '../widgets/anomalies_panel.dart';
import '../widgets/findings_list.dart';
import '../widgets/score_panel.dart';
import '../widgets/source_view.dart';
import '../widgets/split_view.dart';
import 'compare_dialog.dart';
import 'fix_history.dart';

class AnalysisScreen extends StatefulWidget {
  const AnalysisScreen({super.key, required this.state, this.findRequest});
  final AppState state;

  /// Demande de recherche (Ctrl+F) : ouvre la recherche dans le code, ou met
  /// le focus sur la recherche des problèmes si cet onglet est affiché.
  final ValueListenable<int>? findRequest;

  @override
  State<AnalysisScreen> createState() => _AnalysisScreenState();
}

class _AnalysisScreenState extends State<AnalysisScreen>
    with SingleTickerProviderStateMixin {
  int? _selectedLine;

  /// Onglets Synthèse / Problèmes / Anomalies (le premier est affiché au
  /// départ).
  late final _tabs = TabController(length: 3, vsync: this);

  /// Recherche dans le code : champ ouvert, texte, occurrence courante.
  bool _searching = false;
  final _codeQuery = TextEditingController();
  final _codeFocus = FocusNode();
  int _matchIndex = 0;

  /// Script en cours de modification dans l'éditeur (null : lecture seule).
  String? _editingPath;

  /// Demande de focus sur la recherche de la liste des problèmes.
  final _issuesFind = ValueNotifier<int>(0);

  AppState get state => widget.state;

  @override
  void initState() {
    super.initState();
    widget.findRequest?.addListener(_onFind);
  }

  @override
  void didUpdateWidget(AnalysisScreen old) {
    super.didUpdateWidget(old);
    if (old.findRequest != widget.findRequest) {
      old.findRequest?.removeListener(_onFind);
      widget.findRequest?.addListener(_onFind);
    }
  }

  @override
  void dispose() {
    widget.findRequest?.removeListener(_onFind);
    _tabs.dispose();
    _codeQuery.dispose();
    _codeFocus.dispose();
    _issuesFind.dispose();
    super.dispose();
  }

  void _onFind() {
    if (state.current == null) return;
    if (_tabs.index == 1) {
      _issuesFind.value++;
    } else {
      _openSearch();
    }
  }

  /// Ouvre la recherche dans le code et lui donne le focus.
  void _openSearch() {
    setState(() => _searching = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _codeFocus.requestFocus();
      _codeQuery.selection =
          TextSelection(baseOffset: 0, extentOffset: _codeQuery.text.length);
    });
  }

  /// Numéros des lignes du code contenant le texte cherché.
  List<int> _matches(ScriptReport report) {
    final q = _codeQuery.text.trim().toLowerCase();
    if (!_searching || q.isEmpty) return const [];
    final lines = report.script.displayLines;
    return [
      for (var i = 0; i < lines.length; i++)
        if (lines[i].toLowerCase().contains(q)) i + 1
    ];
  }

  /// Va à l'occurrence suivante ([step] 1) ou précédente (-1), en boucle.
  void _gotoMatch(ScriptReport report, int step) {
    final m = _matches(report);
    if (m.isEmpty) return;
    setState(() {
      _matchIndex = (_matchIndex + step) % m.length;
      _selectedLine = m[_matchIndex];
    });
  }

  void _closeSearch() => setState(() {
        _searching = false;
        _codeQuery.clear();
        _matchIndex = 0;
      });

  Future<void> _open() async {
    final r = await FilePicker.pickFiles(
        dialogTitle: S(state.lang).openScript);
    for (final f in r) {
      final path = f.path;
      if (path != null) await state.analyzeFile(path);
    }
  }

  /// Taille du code : +/- [delta] points, null : taille par défaut.
  void _zoom(double? delta) =>
      state.updateSettings(state.settings.zoomCode(delta));

  @override
  Widget build(BuildContext context) {
    final s = S(state.lang);
    final report = state.current;
    return _body(context, s, report, Tips(state.lang));
  }

  Widget _body(BuildContext context, S s, ScriptReport? report, Tips tp) {
    return LayoutBuilder(
        builder: (context, outer) => Column(children: [
              // Barre d'outils : au plus 40 % de la hauteur, défilante au-delà
              // (fenêtre basse et étroite : les boutons passent sur plusieurs lignes).
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: outer.maxHeight * 0.4),
                child: SingleChildScrollView(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                    child: Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          tip(
                              tp.openScript,
                              FilledButton.icon(
                                  onPressed: state.busy ? null : _open,
                                  icon: const Icon(Icons.file_open),
                                  label: Text(s.openScript))),
                          tip(
                              tp.reanalyze,
                              OutlinedButton.icon(
                                  onPressed: state.busy || report == null
                                      ? null
                                      : state.reanalyze,
                                  icon: const Icon(Icons.refresh),
                                  label: Text(s.reanalyze))),
                          tip(
                              tp.fix,
                              OutlinedButton.icon(
                                  onPressed: state.busy || report == null
                                      ? null
                                      : () => _fix(context),
                                  icon: const Icon(Icons.auto_fix_high),
                                  label: Text(s.fix))),
                          ..._undoButtons(context, s, tp, report),
                          tip(
                              tp.export,
                              OutlinedButton.icon(
                                  onPressed: report == null
                                      ? null
                                      : () => exportReports(
                                          context, state, [report]),
                                  icon: const Icon(Icons.save_alt),
                                  label: Text(s.export))),
                          tip(
                              tp.openInEditor,
                              OutlinedButton.icon(
                                  onPressed: report == null ||
                                          report.script.path == '<stdin>'
                                      ? null
                                      : () => _edit(context, report.script.path,
                                          _selectedLine ?? 1),
                                  icon: const Icon(Icons.edit_note),
                                  label: Text(s.openInEditor))),
                          ...baselineActions(context, state,
                              hasReport: report != null),
                          HelpButton(HelpTopic.analysis, lang: state.lang),
                          if (report != null)
                            Text(report.script.path,
                                style: Theme.of(context).textTheme.bodySmall),
                        ]),
                  ),
                ),
              ),
              if (state.openTabs.length >= 2)
                _DocTabs(state: state, tips: tp, closeLabel: s.closeTab),
              const Divider(height: 1),
              Expanded(
                child: report == null
                    ? Center(
                        child: Text(s.dropHere, textAlign: TextAlign.center))
                    : LayoutBuilder(builder: (context, c) {
                        final issues = detailFindings(report);
                        final side = Column(children: [
                          TabBar(controller: _tabs, tabs: [
                            tip(tp.tabSummary, Tab(text: s.summary)),
                            tip(tp.tabIssues,
                                Tab(text: '${s.issues} (${issues.length})')),
                            tip(
                                tp.tabAnomalies,
                                Tab(
                                    text: report.anomalies == null
                                        ? s.anomalies
                                        : '${s.anomalies} (${report.anomalies!.length})')),
                          ]),
                          Expanded(
                            child: TabBarView(controller: _tabs, children: [
                              SingleChildScrollView(
                                padding: const EdgeInsets.all(12),
                                child: ScorePanel(
                                    report: report, lang: state.lang),
                              ),
                              Padding(
                                padding: const EdgeInsets.all(12),
                                child: FindingsList(
                                  findings: issues,
                                  findRequest: _issuesFind,
                                  lang: state.lang,
                                  lines: report.script.displayLines,
                                  onSelect: (f) =>
                                      setState(() => _selectedLine = f.line),
                                  onApplyFix: state.busy
                                      ? null
                                      : (f) => _applyOne(context, f),
                                  onDisableRule: (f) =>
                                      _disableRule(context, f),
                                  onApplyRule: state.busy
                                      ? null
                                      : (f) => _applyRule(context, f),
                                  onApplySelection: state.busy
                                      ? null
                                      : (fs) => _applySelection(context, fs),
                                  explanation: report.explanation,
                                  onOpenInEditor: (f) => _edit(
                                      context, report.script.path, f.line),
                                  onReportFalsePositive: state.falsePositives ==
                                          null
                                      ? null
                                      : (f) =>
                                          _falsePositive(context, report, f),
                                ),
                              ),
                              Padding(
                                padding: const EdgeInsets.all(12),
                                child: AnomaliesPanel(
                                    state: state,
                                    report: report,
                                    onSelectLine: (l) =>
                                        setState(() => _selectedLine = l)),
                              ),
                            ]),
                          ),
                        ]);
                        final g0 = state.settings;
                        final editing = _editingPath == report.script.path;
                        final path = report.script.path;
                        final headerBar = Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              _ZoomBar(
                                  state: state,
                                  onZoom: _zoom,
                                  searching: _searching && !editing,
                                  editing: editing,
                                  onEdit: () => setState(() =>
                                      _editingPath = editing ? null : path),
                                  onSearch: editing
                                      ? null
                                      : (_searching
                                          ? _closeSearch
                                          : _openSearch)),
                              if (state.hasDraft(path))
                                _DraftBanner(
                                  lang: state.lang,
                                  onSave: () => _saveDraft(context, path),
                                  onDiscard: () => setState(() {
                                    state.discardDraft(path);
                                    _editingPath = null;
                                  }),
                                  onEdit: editing
                                      ? null
                                      : () =>
                                          setState(() => _editingPath = path),
                                ),
                              if (_searching && !editing)
                                _CodeSearchBar(
                                  controller: _codeQuery,
                                  focus: _codeFocus,
                                  lang: state.lang,
                                  count: _matches(report).length,
                                  index: _matchIndex,
                                  onChanged: () => setState(() {
                                    _matchIndex = 0;
                                    final m = _matches(report);
                                    if (m.isNotEmpty) _selectedLine = m.first;
                                  }),
                                  onStep: (d) => _gotoMatch(report, d),
                                  onClose: _closeSearch,
                                ),
                            ]);
                        final Widget source = editing
                            ? _SourceEditor(
                                key: ValueKey('editor:$path'),
                                initial: state.textForEdit(path) ?? '',
                                lang: state.lang,
                                fontFamily: g0.codeFont,
                                fontSize: g0.codeFontSize,
                                header: headerBar,
                                onChanged: (t) => state.setDraft(path, t),
                                onSave: () => _saveDraft(context, path),
                              )
                            : SourceView(
                                lines: report.script.displayLines,
                                findings: report.findings,
                                selectedLine: _selectedLine,
                                onLineTap: (l) =>
                                    setState(() => _selectedLine = l),
                                language: HighlightLanguage.of(report.script),
                                fontFamily: g0.codeFont,
                                fontSize: g0.codeFontSize,
                                onZoom: _zoom,
                                matchLines: _matches(report).toSet(),
                                header: headerBar,
                              );
                        // Code et résultats séparés par une barre déplaçable ;
                        // répartition mémorisée par disposition.
                        final wide = c.maxWidth > 1000;
                        final g = state.settings;
                        return SplitView(
                          key: ValueKey(wide),
                          axis: wide ? Axis.horizontal : Axis.vertical,
                          first: source,
                          second: side,
                          state: wide ? g.wideSplit : g.narrowSplit,
                          defaultState: wide
                              ? GuiSettings.defaultWideSplit
                              : GuiSettings.defaultNarrowSplit,
                          minFirst: wide ? 240 : 120,
                          minSecond: wide ? 360 : 200,
                          collapseFirstTooltip: s.hideSource,
                          collapseSecondTooltip: s.hideResults,
                          restoreTooltip: s.showBoth,
                          onChanged: (v) => state.updateSettings(wide
                              ? g.copyWith(wideSplit: v)
                              : g.copyWith(narrowSplit: v)),
                        );
                      }),
              ),
            ]));
  }

  /// Boutons « Annuler » (dernière modification du script affiché) et
  /// « Historique… ».
  List<Widget> _undoButtons(
      BuildContext context, S s, Tips tp, ScriptReport? report) {
    final path = report?.script.path;
    final last = path == null ? null : state.lastFixOf(path);
    return [
      tip(
        last == null ? tp.undoFix : tp.undoLast(fixLabel(s, last)),
        OutlinedButton.icon(
            onPressed: state.busy || last == null
                ? null
                : () => undoLastFix(context, state, path!),
            icon: const Icon(Icons.undo),
            label: Text(s.undoFix)),
      ),
      tip(
        tp.historyButton,
        OutlinedButton.icon(
            onPressed:
                report == null ? null : () => showFixHistory(context, state),
            icon: const Icon(Icons.manage_history),
            label: Text(s.fixHistoryButton)),
      ),
    ];
  }

  /// Enregistre le brouillon de [path] ; quitte l'éditeur en cas de succès.
  Future<void> _saveDraft(BuildContext context, String path) async {
    final s = S(state.lang);
    final messenger = ScaffoldMessenger.of(context);
    final why = await state.saveDraft(path);
    if (!mounted) return;
    if (why == null) {
      setState(() => _editingPath = null);
      messenger.showSnackBar(SnackBar(content: Text(s.scriptSaved(path))));
    } else {
      messenger.showSnackBar(SnackBar(
          content:
              Text(why == AppState.staleFix ? s.saveStale : s.error(why))));
    }
  }

  /// Signale un faux positif : aperçu anonymisé, commentaire, puis
  /// proposition de ne plus signaler la règle.
  Future<void> _falsePositive(
      BuildContext context, ScriptReport report, Finding f) async {
    final s = S(state.lang);
    final messenger = ScaffoldMessenger.of(context);
    final preview = FalsePositive.of(f, report);
    final comment = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${s.reportFalsePositive} — ${f.ruleId}'),
        content: SizedBox(
          width: 640,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(s.falsePositiveIntro),
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(8),
              color: Theme.of(ctx).colorScheme.surfaceContainerHighest,
              child: SelectableText(
                  [
                    for (var i = 0; i < preview.context.length; i++)
                      '${i == preview.focus ? '▶' : ' '} '
                          '${preview.context[i] ?? '…'}'
                  ].join('\n'),
                  style: CodeFont.styleOf(ctx)),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: comment,
              maxLines: 2,
              decoration: InputDecoration(
                  labelText: s.falsePositiveComment,
                  border: const OutlineInputBorder()),
            ),
          ]),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(s.cancel)),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true), child: Text(s.save)),
        ],
      ),
    );
    final text = comment.text;
    comment.dispose();
    if (ok != true) return;
    final n = await state.reportFalsePositive(f, comment: text);
    if (n == null) return;
    messenger.showSnackBar(SnackBar(
      content: Text(s.falsePositiveSaved(n)),
      action: SnackBarAction(
          label: s.doNotReport(f.ruleId),
          onPressed: () => state.setRuleEnabled(f.ruleId, false)),
    ));
  }

  /// Ouvre le script dans l'éditeur, à la ligne [line].
  Future<void> _edit(BuildContext context, String path, int line) async {
    final s = S(state.lang);
    final messenger = ScaffoldMessenger.of(context);
    final err = await openInEditor(state.settings.editorCommand, path, line);
    if (err != null) {
      messenger.showSnackBar(SnackBar(content: Text(s.error(err))));
    }
  }

  /// Corrige toutes les occurrences de la règle d'un problème.
  Future<void> _applyRule(BuildContext context, Finding f) async {
    final s = S(state.lang);
    final messenger = ScaffoldMessenger.of(context);
    final n = state.fixableOfRule(f).length;
    final why = await state.applyRuleFixes(f);
    messenger.showSnackBar(SnackBar(
        content: Text(switch (why) {
      null => s.rulesFixed(n, f.ruleId),
      AppState.staleFix => s.fixStale,
      _ => s.fixAborted(why),
    })));
  }

  /// Désactive la règle d'un problème (effet à la prochaine analyse).
  Future<void> _disableRule(BuildContext context, Finding f) async {
    final s = S(state.lang);
    final messenger = ScaffoldMessenger.of(context);
    await state.setRuleEnabled(f.ruleId, false);
    messenger.showSnackBar(SnackBar(
      content: Text(s.ruleDisabled(f.ruleId)),
      action: SnackBarAction(
          label: s.reanalyze,
          onPressed: () {
            if (!state.busy) state.reanalyze();
          }),
    ));
  }

  /// Applique la correction d'un seul problème, depuis la liste.
  /// Corrections cochées : diff global, puis application en une fois.
  Future<void> _applySelection(
      BuildContext context, List<Finding> findings) async {
    final s = S(state.lang);
    final messenger = ScaffoldMessenger.of(context);
    final preview = await state.previewFixes(findings);
    if (!context.mounted) return;
    if (preview == null) {
      messenger.showSnackBar(SnackBar(content: Text(s.fixStale)));
      return;
    }
    final (before, after) = preview;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s.selectionTitle(findings.length)),
        content: SizedBox(
          width: 760,
          height: 480,
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(findings.map((f) => '${f.ruleId} L${f.line}').join(', ')),
            Text(s.backupHint, style: Theme.of(ctx).textTheme.bodySmall),
            const SizedBox(height: 8),
            Expanded(child: DiffView(diff: unifiedDiff(before, after))),
          ]),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(s.cancel)),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true), child: Text(s.apply)),
        ],
      ),
    );
    if (ok != true) return;
    final why = await state.applySelectedFixes(findings);
    messenger.showSnackBar(SnackBar(
        content: Text(switch (why) {
      null => s.selectionApplied(findings.length),
      AppState.staleFix => s.fixStale,
      _ => s.fixAborted(why),
    })));
  }

  Future<void> _applyOne(BuildContext context, Finding f) async {
    final s = S(state.lang);
    final messenger = ScaffoldMessenger.of(context);
    final why = await state.applyFindingFix(f);
    messenger.showSnackBar(SnackBar(
        content: Text(switch (why) {
      null => s.singleFixApplied(f.ruleId),
      AppState.staleFix => s.fixStale,
      _ => s.fixAborted(why),
    })));
  }

  Future<void> _fix(BuildContext context) async {
    final s = S(state.lang);
    final messenger = ScaffoldMessenger.of(context);
    final r = await state.proposeFix();
    if (r == null || !context.mounted) return;
    if (r.aborted != null) {
      messenger.showSnackBar(SnackBar(content: Text(s.fixAborted(r.aborted!))));
      return;
    }
    if (!r.changed) {
      messenger.showSnackBar(SnackBar(content: Text(s.noFix)));
      return;
    }
    final summary =
        r.applied.entries.map((e) => '${e.key} ×${e.value}').join(', ');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s.fixTitle),
        content: SizedBox(
          width: 760,
          height: 480,
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(summary),
            Text(s.backupHint, style: Theme.of(ctx).textTheme.bodySmall),
            const SizedBox(height: 8),
            Expanded(child: DiffView(diff: unifiedDiff(r.original, r.fixed))),
          ]),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(s.cancel)),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true), child: Text(s.apply)),
        ],
      ),
    );
    if (ok == true) {
      await state.applyFix(r);
      messenger.showSnackBar(SnackBar(content: Text(s.fixApplied(summary))));
    }
  }
}

/// Taille du texte du code : A− / taille / A+ ; clic sur la taille :
/// taille par défaut.
class _ZoomBar extends StatelessWidget {
  const _ZoomBar({
    required this.state,
    required this.onZoom,
    required this.searching,
    required this.onSearch,
    required this.editing,
    required this.onEdit,
  });
  final AppState state;
  final void Function(double? delta) onZoom;

  /// Recherche dans le code ouverte ; [onSearch] l'ouvre ou la ferme (null :
  /// indisponible, par exemple pendant l'édition).
  final bool searching;
  final VoidCallback? onSearch;

  /// Éditeur ouvert ; [onEdit] l'ouvre ou le ferme.
  final bool editing;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final s = S(state.lang);
    final g = state.settings;
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.surfaceContainer,
      child: Row(children: [
        const SizedBox(width: 8),
        Flexible(
          child: tip(
              Tips(state.lang).codeFont,
              Text(g.codeFont ?? defaultCodeFont,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall)),
        ),
        const Spacer(),
        IconButton(
          visualDensity: VisualDensity.compact,
          tooltip: Tips(state.lang).editScript,
          isSelected: editing,
          onPressed: onEdit,
          icon: Icon(editing ? Icons.edit_off : Icons.edit_outlined, size: 18),
        ),
        IconButton(
          visualDensity: VisualDensity.compact,
          tooltip: Tips(state.lang).searchCode,
          isSelected: searching,
          onPressed: onSearch,
          icon: const Icon(Icons.search, size: 18),
        ),
        IconButton(
          visualDensity: VisualDensity.compact,
          tooltip: '${s.smallerText} (Ctrl+−)',
          onPressed:
              g.codeFontSize <= minCodeFontSize ? null : () => onZoom(-1),
          icon: const Icon(Icons.text_decrease, size: 18),
        ),
        Tooltip(
          message: '${s.defaultTextSize} (Ctrl+0)',
          child: TextButton(
            style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                minimumSize: const Size(48, 32)),
            onPressed: () => onZoom(null),
            child: Text('${g.codeFontSize.round()} pt'),
          ),
        ),
        IconButton(
          visualDensity: VisualDensity.compact,
          tooltip: '${s.largerText} (Ctrl+plus)',
          onPressed: g.codeFontSize >= maxCodeFontSize ? null : () => onZoom(1),
          icon: const Icon(Icons.text_increase, size: 18),
        ),
      ]),
    );
  }
}

/// Ferme l'onglet [path] ; s'il a des modifications non enregistrées, demande
/// d'abord confirmation.
Future<void> requestCloseTab(
    BuildContext context, AppState state, String path) async {
  if (state.hasDraft(path)) {
    final s = S(state.lang);
    final name = path.split('/').last;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s.closeUnsavedTitle(name)),
        content: Text(s.closeUnsavedBody),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(s.cancel)),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(s.closeWithoutSaving)),
        ],
      ),
    );
    if (ok != true) return;
  }
  await state.closeTab(path);
}

/// Bandeau « modifications non enregistrées » : enregistrer, abandonner, ou
/// rouvrir l'éditeur.
class _DraftBanner extends StatelessWidget {
  const _DraftBanner({
    required this.lang,
    required this.onSave,
    required this.onDiscard,
    this.onEdit,
  });
  final Lang lang;
  final VoidCallback onSave;
  final VoidCallback onDiscard;
  final VoidCallback? onEdit;

  @override
  Widget build(BuildContext context) {
    final s = S(lang);
    final tp = Tips(lang);
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.tertiaryContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 2, 4, 2),
        child: Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 4,
          children: [
            Text('● ${s.unsavedChanges}',
                style: theme.textTheme.labelMedium?.copyWith(
                    color: theme.colorScheme.onTertiaryContainer,
                    fontWeight: FontWeight.w700)),
            if (onEdit != null)
              TextButton(onPressed: onEdit, child: Text(s.editScript)),
            tip(
              tp.saveScript,
              FilledButton.tonal(
                  style: FilledButton.styleFrom(
                      visualDensity: VisualDensity.compact),
                  onPressed: onSave,
                  child: Text(s.saveScript)),
            ),
            tip(
              tp.discardChanges,
              TextButton(onPressed: onDiscard, child: Text(s.discardChanges)),
            ),
          ],
        ),
      ),
    );
  }
}

/// Éditeur de texte du script, dans la police du code : chaque frappe met à
/// jour le brouillon ; Ctrl+S enregistre ; Tab insère une tabulation.
class _SourceEditor extends StatefulWidget {
  const _SourceEditor({
    super.key,
    required this.initial,
    required this.lang,
    required this.fontFamily,
    required this.fontSize,
    required this.header,
    required this.onChanged,
    required this.onSave,
  });
  final String initial;
  final Lang lang;
  final String? fontFamily;
  final double fontSize;
  final Widget header;
  final void Function(String text) onChanged;
  final VoidCallback onSave;

  @override
  State<_SourceEditor> createState() => _SourceEditorState();
}

class _SourceEditorState extends State<_SourceEditor> {
  late final _controller = TextEditingController(text: widget.initial);
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// Tab : une tabulation à la place du changement de focus.
  void _insertTab() {
    final v = _controller.value;
    final sel = v.selection;
    if (!sel.isValid) return;
    final text = v.text.replaceRange(sel.start, sel.end, '\t');
    _controller.value = TextEditingValue(
        text: text, selection: TextSelection.collapsed(offset: sel.start + 1));
    widget.onChanged(text);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      widget.header,
      Expanded(
        child: Container(
          color: theme.colorScheme.surfaceContainerLowest,
          child: Semantics(
            label: Tips(widget.lang).editor,
            textField: true,
            child: CallbackShortcuts(
              bindings: {
                const SingleActivator(LogicalKeyboardKey.keyS, control: true):
                    widget.onSave,
                const SingleActivator(LogicalKeyboardKey.tab): _insertTab,
              },
              child: TextField(
                controller: _controller,
                focusNode: _focus,
                maxLines: null,
                expands: true,
                textAlignVertical: TextAlignVertical.top,
                keyboardType: TextInputType.multiline,
                style: codeTextStyle(widget.fontFamily, widget.fontSize,
                    color: theme.colorScheme.onSurface),
                decoration: const InputDecoration(
                    border: InputBorder.none,
                    contentPadding: EdgeInsets.all(8)),
                onChanged: widget.onChanged,
              ),
            ),
          ),
        ),
      ),
    ]);
  }
}

/// Barre de recherche dans le code : champ, nombre d'occurrences,
/// précédente / suivante, fermeture. Entrée : suivante ; Maj+Entrée :
/// précédente ; Échap : ferme.
class _CodeSearchBar extends StatelessWidget {
  const _CodeSearchBar({
    required this.controller,
    required this.focus,
    required this.lang,
    required this.count,
    required this.index,
    required this.onChanged,
    required this.onStep,
    required this.onClose,
  });

  final TextEditingController controller;
  final FocusNode focus;
  final Lang lang;
  final int count;
  final int index;
  final VoidCallback onChanged;
  final void Function(int step) onStep;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final s = S(lang);
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.surfaceContainer,
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.enter, shift: true): () =>
              onStep(-1),
          const SingleActivator(LogicalKeyboardKey.escape): onClose,
        },
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 0, 4, 4),
          child: Row(children: [
            Expanded(
              child: TextField(
                controller: controller,
                focusNode: focus,
                autofocus: true,
                style: theme.textTheme.bodySmall,
                decoration: InputDecoration(
                  isDense: true,
                  hintText: s.searchCode,
                  border: const OutlineInputBorder(),
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                ),
                onChanged: (_) => onChanged(),
                onSubmitted: (_) {
                  onStep(1);
                  focus.requestFocus();
                },
              ),
            ),
            const SizedBox(width: 8),
            if (controller.text.trim().isNotEmpty)
              Text(s.matchCount(index, count),
                  style: theme.textTheme.labelSmall),
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: s.previousMatch,
              onPressed: count == 0 ? null : () => onStep(-1),
              icon: const Icon(Icons.keyboard_arrow_up, size: 20),
            ),
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: s.nextMatch,
              onPressed: count == 0 ? null : () => onStep(1),
              icon: const Icon(Icons.keyboard_arrow_down, size: 20),
            ),
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: s.closeSearch,
              onPressed: onClose,
              icon: const Icon(Icons.close, size: 18),
            ),
          ]),
        ),
      ),
    );
  }
}

/// Onglets des scripts ouverts : un clic affiche le script, la croix le
/// ferme.
class _DocTabs extends StatelessWidget {
  const _DocTabs(
      {required this.state, required this.tips, required this.closeLabel});
  final AppState state;
  final Tips tips;
  final String closeLabel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.surfaceContainerLow,
      child: SizedBox(
        height: 36,
        child: ListView(
          scrollDirection: Axis.horizontal,
          children: [
            for (final path in state.openTabs)
              _DocTab(
                path: path,
                active: path == state.activeTab,
                tooltip: '$path\n${tips.tab}',
                closeLabel: closeLabel,
                onTap: () => state.selectTab(path),
                dirty: state.hasDraft(path),
                onClose: () => requestCloseTab(context, state, path),
              ),
          ],
        ),
      ),
    );
  }
}

class _DocTab extends StatelessWidget {
  const _DocTab({
    required this.path,
    required this.active,
    required this.tooltip,
    required this.closeLabel,
    required this.onTap,
    required this.onClose,
    this.dirty = false,
  });
  final String path;
  final bool active;

  /// Modifications non enregistrées : pastille devant le nom.
  final bool dirty;
  final String tooltip;
  final String closeLabel;
  final VoidCallback onTap;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final fg = active
        ? theme.colorScheme.onSecondaryContainer
        : theme.colorScheme.onSurfaceVariant;
    return Tooltip(
      message: tooltip,
      waitDuration: const Duration(milliseconds: 500),
      child: InkWell(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.only(left: 12, right: 2),
          decoration: BoxDecoration(
            color: active ? theme.colorScheme.secondaryContainer : null,
            border: Border(
                bottom: BorderSide(
                    width: 2,
                    color: active
                        ? theme.colorScheme.primary
                        : Colors.transparent)),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 180),
              child: Text('${dirty ? '● ' : ''}${path.split('/').last}',
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelLarge?.copyWith(
                      color: fg,
                      fontWeight: active ? FontWeight.w700 : FontWeight.w500)),
            ),
            IconButton(
              visualDensity: VisualDensity.compact,
              iconSize: 14,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints.tightFor(width: 24, height: 24),
              tooltip: closeLabel,
              onPressed: onClose,
              icon: Icon(Icons.close, color: fg),
            ),
          ]),
        ),
      ),
    );
  }
}

/// Affichage coloré d'un diff unifié.
class DiffView extends StatelessWidget {
  const DiffView({super.key, required this.diff});
  final String diff;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final lines = diff.split('\n');
    return Container(
      color: theme.colorScheme.surfaceContainerLowest,
      child: ListView.builder(
        itemCount: lines.length,
        itemBuilder: (_, i) {
          final l = lines[i];
          Color? bg;
          if (l.startsWith('+') && !l.startsWith('+++')) {
            bg = Colors.green.withValues(alpha: 0.18);
          } else if (l.startsWith('-') && !l.startsWith('---')) {
            bg = Colors.red.withValues(alpha: 0.18);
          } else if (l.startsWith('@@')) {
            bg = theme.colorScheme.primary.withValues(alpha: 0.12);
          }
          return Container(
            color: bg,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Text(l, style: CodeFont.styleOf(context), softWrap: false),
          );
        },
      ),
    );
  }
}

/// Bouton de chargement / retrait de la référence.
class BaselineButton extends StatelessWidget {
  const BaselineButton({super.key, required this.state});
  final AppState state;

  @override
  Widget build(BuildContext context) {
    final s = S(state.lang);
    if (state.baseline != null) {
      return tip(
        Tips(state.lang).baselineChip,
        InputChip(
          avatar: const Icon(Icons.compare_arrows, size: 18),
          label: Text(
              '${s.baselineLoaded} : ${state.baselinePath!.split('/').last}'),
          onDeleted: state.busy ? null : state.clearBaseline,
          deleteButtonTooltipMessage: s.clearBaseline,
        ),
      );
    }
    return tip(
        Tips(state.lang).loadBaseline,
        OutlinedButton.icon(
          onPressed: state.busy
              ? null
              : () async {
                  final r = await FilePicker.pickFile(
                      dialogTitle: s.loadBaseline,
                      type: FileType.custom,
                      allowedExtensions: ['json']);
                  final path = r?.path;
                  if (path != null) await state.loadBaseline(path);
                },
          icon: const Icon(Icons.compare_arrows),
          label: Text(s.loadBaseline),
        ));
  }
}

/// Boutons de la référence : charger ou retirer, et « Définir comme
/// référence » (enregistre l'analyse affichée en JSON puis la charge).
/// [folder] : l'analyse du dossier plutôt que du script.
List<Widget> baselineActions(BuildContext context, AppState state,
    {required bool hasReport, bool folder = false}) {
  final s = S(state.lang);
  return [
    BaselineButton(state: state),
    if (state.baseline == null)
      tip(
        Tips(state.lang).setBaseline,
        OutlinedButton.icon(
          onPressed: state.busy || !hasReport
              ? null
              : () => _setBaseline(context, state, folder: folder),
          icon: const Icon(Icons.bookmark_add_outlined),
          label: Text(s.setBaseline),
        ),
      ),
    tip(
      Tips(state.lang).compare,
      OutlinedButton.icon(
        onPressed: state.busy || !hasReport
            ? null
            : () => showCompareDialog(context, state, folder: folder),
        icon: const Icon(Icons.difference_outlined),
        label: Text(s.compareAnalyses),
      ),
    ),
  ];
}

Future<void> _setBaseline(BuildContext context, AppState state,
    {required bool folder}) async {
  final s = S(state.lang);
  final messenger = ScaffoldMessenger.of(context);
  final base = folder
      ? 'baseline'
      : (state.current?.script.path.split('/').last ?? 'script')
          .replaceAll(RegExp(r'\.\w+$'), '');
  final path = (await getSaveLocation(
    confirmButtonText: s.setBaseline,
    suggestedName: '$base-baseline.json',
    acceptedTypeGroups: [XTypeGroup(extensions: ['json'])],
  ))
      ?.path;
  if (path == null) return;
  try {
    final written = await state.setAsBaseline(path, folder: folder);
    if (written != null) {
      messenger.showSnackBar(SnackBar(content: Text(s.baselineSet(written))));
    }
  } on FileSystemException catch (e) {
    messenger.showSnackBar(SnackBar(content: Text(s.error(e.message))));
  }
}

/// Exporte des rapports vers un fichier choisi (format selon l'extension).
Future<void> exportReports(
    BuildContext context, AppState state, List<ScriptReport> reports) async {
  final s = S(state.lang);
  final messenger = ScaffoldMessenger.of(context);
  final base = reports.length == 1
      ? reports.single.script.path
          .split('/')
          .last
          .replaceAll(RegExp(r'\.\w+$'), '')
      : 'check-script';
  final path = (await getSaveLocation(
    confirmButtonText: s.export,
    suggestedName: '$base-report.html',
    acceptedTypeGroups: [XTypeGroup(extensions: ['html', 'pdf', 'md', 'adoc', 'json', 'sarif', 'txt'])],
  ))
      ?.path;
  if (path == null) return;
  try {
    await state.export(path, reports);
    messenger.showSnackBar(SnackBar(content: Text(s.exported(path))));
  } on FileSystemException catch (e) {
    messenger.showSnackBar(SnackBar(content: Text(s.error(e.message))));
  }
}
