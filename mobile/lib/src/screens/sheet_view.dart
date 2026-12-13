import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/scheduler.dart';

import '../api.dart';
import '../session.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/glass.dart';
import '../widgets/icons.dart';
import 'routines.dart' show phoneZone;
import 'sheets.dart';

// --- addresses --------------------------------------------------------------------------

/// The sheet's limits (`domain/sheets.py`): 10,000 rows by 200 columns (A to GR).
const maxSheetRows = 10000;
const maxSheetCols = 200;

/// A column's letters from its 0-based index: 0 → A, 26 → AA.
String columnLetter(int col) {
  var n = col + 1;
  final out = StringBuffer();
  final letters = <int>[];
  while (n > 0) {
    final m = (n - 1) % 26;
    letters.add(65 + m);
    n = (n - 1) ~/ 26;
  }
  for (final l in letters.reversed) {
    out.writeCharCode(l);
  }
  return out.toString();
}

/// A cell's address from its 0-based row and column: (4, 1) → B5.
String cellRef(int row, int col) => '${columnLetter(col)}${row + 1}';

/// A cell's 0-based row and column from its address, or null when it isn't one.
(int, int)? parseCellRef(String ref) {
  var col = 0;
  var i = 0;
  while (i < ref.length) {
    final c = ref.codeUnitAt(i);
    if (c >= 65 && c <= 90) {
      col = col * 26 + (c - 64);
    } else if (c >= 97 && c <= 122) {
      col = col * 26 + (c - 96);
    } else {
      break;
    }
    i++;
  }
  if (i == 0 || i == ref.length) return null;
  final row = int.tryParse(ref.substring(i));
  if (row == null || row < 1) return null;
  return (row - 1, col - 1);
}

Color? _hex(String s) {
  final h = s.startsWith('#') ? s.substring(1) : s;
  if (h.length != 6) return null;
  final v = int.tryParse(h, radix: 16);
  return v == null ? null : Color(0xFF000000 | v);
}

// --- the screen -------------------------------------------------------------------------

/// One sheet, as a spreadsheet grid the size of the phone: column letters and row
/// numbers that stay put, both ways scrolling that builds only the cells on screen, and
/// a formula bar showing what the selected cell holds. Tap a cell to select it; tap it
/// again (or the bar) to type, and Return goes on to the cell below. A long press
/// offers rows, columns, sorting and formats; the tabs are along the foot. While it is
/// open it checks every few seconds whether someone (a person or an agent) changed it.
class SheetScreen extends StatefulWidget {
  const SheetScreen({super.key, required this.sheetId, this.title, this.tab});
  final String sheetId;

  /// Shown until the sheet arrives.
  final String? title;

  /// The tab to open on, by name.
  final String? tab;

  @override
  State<SheetScreen> createState() => _SheetScreenState();
}

class _SheetScreenState extends State<SheetScreen> {
  SheetFull? _sheet;
  String? _error;
  int _tab = 0;
  int _row = 0;
  int _col = 0;
  bool _editing = false;
  final _input = TextEditingController();
  final _focus = FocusNode();
  String? _tz;

  /// What the person typed and has not come back from the server yet, by tab and
  /// cell, so the grid shows it at once.
  final _typed = <String, Map<String, String>>{};
  int _inFlight = 0;
  Future<void> _queue = Future.value();

  Timer? _poll;
  bool _checking = false;
  String? _updatedBy;
  Timer? _noticeTimer;

  Api get _api => SessionScope.read(context).api;

  SheetTab? get _current {
    final s = _sheet;
    if (s == null || s.tabs.isEmpty) return null;
    return s.tabs[_tab.clamp(0, s.tabs.length - 1)];
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load(first: true));
    _poll = Timer.periodic(const Duration(seconds: 3), (_) => _check());
  }

  @override
  void dispose() {
    _poll?.cancel();
    _noticeTimer?.cancel();
    _input.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _load({bool first = false}) async {
    try {
      _tz ??= await phoneZone();
      final sheet = await _api.getSheet(widget.sheetId, tz: _tz);
      if (!mounted) return;
      setState(() {
        _sheet = sheet;
        _error = null;
        if (first && widget.tab != null) {
          final i = sheet.tabs.indexWhere((t) => t.name == widget.tab);
          if (i >= 0) _tab = i;
        }
        if (_tab >= sheet.tabs.length) _tab = math.max(0, sheet.tabs.length - 1);
      });
    } on ApiError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  /// Has anyone changed it since it loaded? Then load it again, and say who.
  Future<void> _check() async {
    final sheet = _sheet;
    if (sheet == null || _checking || _inFlight > 0) return;
    _checking = true;
    try {
      final v = await _api.sheetVersion(sheet.id);
      if (!mounted || _inFlight > 0 || v.version <= (_sheet?.version ?? 0)) return;
      await _load();
      if (!mounted) return;
      _noticeTimer?.cancel();
      setState(() => _updatedBy = v.updatedBy.isEmpty ? 'someone' : v.updatedBy);
      _noticeTimer = Timer(const Duration(seconds: 4), () {
        if (mounted) setState(() => _updatedBy = null);
      });
    } on ApiError {
      // A missed check; the next one tries again.
    } finally {
      _checking = false;
    }
  }

  /// Sends edits, one batch after another, and shows what comes back. [typed] is what
  /// the grid shows meanwhile.
  void _apply(List<Json> ops, {Map<String, String>? typed}) {
    final tabName = _current?.name ?? '';
    if (typed != null) {
      setState(() => (_typed[tabName] ??= {}).addAll(typed));
    }
    _inFlight++;
    _queue = _queue.then((_) async {
      try {
        final sheet = await _api.editSheet(widget.sheetId, ops, tz: _tz);
        if (!mounted) return;
        setState(() {
          _sheet = sheet;
          if (_tab >= sheet.tabs.length) _tab = math.max(0, sheet.tabs.length - 1);
        });
      } on ApiError catch (e) {
        _toast(e.message);
      } finally {
        _inFlight--;
        if (mounted && typed != null) {
          setState(() {
            final mine = _typed[tabName];
            if (mine != null) {
              for (final k in typed.keys) {
                if (mine[k] == typed[k]) mine.remove(k);
              }
            }
          });
        }
      }
    });
  }

  Json _op(String op, [Json? more]) => {'op': op, 'tab': _current?.name, ...?more};

  void _toast(String text) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  // --- cells ------------------------------------------------------------------------

  String get _ref => cellRef(_row, _col);

  /// What a cell holds, as it would be typed.
  String _rawOf(int row, int col) {
    final tab = _current;
    if (tab == null) return '';
    final ref = cellRef(row, col);
    final typed = _typed[tab.name]?[ref];
    if (typed != null) return typed;
    final cell = tab.cells[ref];
    if (cell == null) return '';
    final kind = tab.formats[ref]?.numFormat ?? '';
    if (cell.raw == null && cell.isNumber && (kind == 'date' || kind == 'datetime' || kind == 'time')) {
      return cell.text;
    }
    return cell.input;
  }

  void _select(int row, int col) {
    if (_editing) _commit();
    setState(() {
      _row = row.clamp(0, maxSheetRows - 1);
      _col = col.clamp(0, maxSheetCols - 1);
    });
  }

  void _tapCell(int row, int col) {
    if (row == _row && col == _col && !_editing) {
      _startEdit();
    } else {
      _select(row, col);
    }
  }

  void _startEdit() {
    tap();
    setState(() {
      _editing = true;
      _input.text = _rawOf(_row, _col);
      _input.selection = TextSelection.collapsed(offset: _input.text.length);
    });
    _focus.requestFocus();
  }

  /// Writes what was typed, if it changed. With [next], typing goes on in the cell below.
  void _commit({bool next = false}) {
    if (!_editing) return;
    final text = _input.text;
    final ref = _ref;
    if (text != _rawOf(_row, _col)) {
      _apply(
        [
          _op('set', {
            'cells': {ref: text},
          }),
        ],
        typed: {ref: text},
      );
    }
    if (next && _row < maxSheetRows - 1) {
      setState(() {
        _row++;
        _input.text = _rawOf(_row, _col);
        _input.selection = TextSelection.collapsed(offset: _input.text.length);
      });
      _focus.requestFocus();
    } else {
      setState(() => _editing = false);
      _focus.unfocus();
    }
  }

  void _cancelEdit() {
    setState(() => _editing = false);
    _focus.unfocus();
  }

  // --- menus ------------------------------------------------------------------------

  Future<void> _cellMenu(int row, int col) async {
    if (_editing) _commit();
    _select(row, col);
    final tab = _current;
    if (tab == null) return;
    final ref = cellRef(row, col);
    final format = tab.formats[ref];
    final letter = columnLetter(col);
    final choice = await showGlassSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (context) => _MenuSheet(
        title: ref,
        actions: [
          const SheetAction('edit', 'Edit', Ic.editOutlined),
          const SheetAction('clear', 'Clear', Ic.eraser),
          SheetAction('bold', format?.bold == true ? 'Not bold' : 'Bold', Ic.bold),
          SheetAction('italic', format?.italic == true ? 'Not italic' : 'Italic', Ic.italic),
          const SheetAction('number', 'Number format…', Ic.numberFormat),
          SheetAction('asc', 'Sort sheet by $letter, A → Z', Ic.sortAsc),
          SheetAction('desc', 'Sort sheet by $letter, Z → A', Ic.sortDesc),
          const SheetAction('row_above', 'Insert row above', Ic.rowInsertAbove),
          const SheetAction('row_below', 'Insert row below', Ic.rowInsertBelow),
          SheetAction('row_delete', 'Delete row ${row + 1}', Ic.rows, danger: true),
          const SheetAction('col_left', 'Insert column left', Ic.colInsertLeft),
          const SheetAction('col_right', 'Insert column right', Ic.colInsertRight),
          SheetAction('col_delete', 'Delete column $letter', Ic.columns, danger: true),
          SheetAction('wider', 'Widen column $letter', Ic.ruler),
          SheetAction('narrower', 'Narrow column $letter', Ic.ruler),
        ],
      ),
    );
    if (!mounted || choice == null) return;
    final width = tab.widths[letter] ?? _Geometry.colWidth;
    switch (choice) {
      case 'edit':
        _startEdit();
      case 'clear':
        _apply([
          _op('clear', {'range': ref}),
        ], typed: {ref: ''});
      case 'bold':
        _apply([
          _op('format', {
            'range': ref,
            'format': {'b': format?.bold != true},
          }),
        ]);
      case 'italic':
        _apply([
          _op('format', {
            'range': ref,
            'format': {'i': format?.italic != true},
          }),
        ]);
      case 'number':
        await _numberFormat(ref);
      case 'asc' || 'desc':
        final first = tab.freezeRows + 1;
        if (tab.rows < first || tab.cols == 0) return _toast('Nothing to sort.');
        _apply([
          _op('sort', {
            'range': 'A$first:${columnLetter(math.max(tab.cols, col + 1) - 1)}${tab.rows}',
            'by': letter,
            'desc': choice == 'desc',
          }),
        ]);
      case 'row_above':
        _apply([
          _op('insert_rows', {'at': row + 1, 'count': 1}),
        ]);
      case 'row_below':
        _apply([
          _op('insert_rows', {'at': row + 2, 'count': 1}),
        ]);
      case 'row_delete':
        _apply([
          _op('delete_rows', {'at': row + 1, 'count': 1}),
        ]);
      case 'col_left':
        _apply([
          _op('insert_cols', {'at': letter, 'count': 1}),
        ]);
      case 'col_right':
        _apply([
          _op('insert_cols', {'at': columnLetter(col + 1), 'count': 1}),
        ]);
      case 'col_delete':
        _apply([
          _op('delete_cols', {'at': letter, 'count': 1}),
        ]);
      case 'wider' || 'narrower':
        final px = (width * (choice == 'wider' ? 1.3 : 0.77)).round().clamp(30, 600);
        _apply([
          _op('width', {'col': letter, 'px': px}),
        ]);
    }
  }

  Future<void> _numberFormat(String ref) async {
    final choice = await showActions<String>(
      context,
      title: 'Number format for $ref',
      actions: const [
        SheetAction('general', 'General', Ic.numberFormat),
        SheetAction('number', 'Number (1,234.50)', Ic.numberFormat),
        SheetAction('currency', 'Currency', Ic.numberFormat),
        SheetAction('percent', 'Percent (12%)', Ic.numberFormat),
        SheetAction('date', 'Date', Ic.numberFormat),
      ],
    );
    if (choice == null || !mounted) return;
    _apply([
      _op('format', {
        'range': ref,
        'format': {'num': choice, if (choice == 'number') 'dp': 2},
      }),
    ]);
  }

  Future<String?> _askName(String title, String action, {String initial = ''}) {
    final controller = TextEditingController(text: initial);
    return showGlassDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: fieldDecoration(context),
          onSubmitted: (v) => Navigator.pop(context, v.trim()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: Text(action),
          ),
        ],
      ),
    ).whenComplete(controller.dispose);
  }

  Future<void> _addTab() async {
    final sheet = _sheet;
    if (sheet == null) return;
    var n = sheet.tabs.length + 1;
    while (sheet.tabs.any((t) => t.name == 'Sheet$n')) {
      n++;
    }
    final name = await _askName('New tab', 'Add', initial: 'Sheet$n');
    if (name == null || name.isEmpty || !mounted) return;
    _apply([
      {'op': 'add_tab', 'name': name},
    ]);
    await _queue;
    if (!mounted) return;
    final i = _sheet?.tabs.indexWhere((t) => t.name == name) ?? -1;
    if (i >= 0) _switchTab(i);
  }

  void _switchTab(int i) {
    if (_editing) _commit();
    tap();
    setState(() {
      _tab = i;
      _row = 0;
      _col = 0;
    });
  }

  Future<void> _tabMenu(int i) async {
    final sheet = _sheet;
    if (sheet == null) return;
    final tab = sheet.tabs[i];
    final choice = await showActions<String>(
      context,
      title: tab.name,
      actions: [
        const SheetAction('rename', 'Rename tab', Ic.editOutlined),
        const SheetAction('csv', 'Export tab as .csv', Ic.downloadOutlined),
        if (sheet.tabs.length > 1)
          const SheetAction('delete', 'Delete tab', Ic.deleteOutline, danger: true),
      ],
    );
    if (!mounted || choice == null) return;
    switch (choice) {
      case 'rename':
        final name = await _askName('Rename tab', 'Rename', initial: tab.name);
        if (name == null || name.isEmpty || name == tab.name) return;
        _apply([
          {'op': 'rename_tab', 'tab': tab.name, 'name': name},
        ]);
      case 'csv':
        await exportSheet(context, _api, sheet.id, '${sheet.name} - ${tab.name}', format: 'csv', tab: tab.name);
      case 'delete':
        final sure = await confirm(
          context,
          title: 'Delete ${tab.name}?',
          message: 'Its cells go with it, for everyone. Formulas that point at it show #REF!.',
          action: 'Delete',
        );
        if (!sure) return;
        if (i <= _tab && _tab > 0) setState(() => _tab--);
        _apply([
          {'op': 'delete_tab', 'tab': tab.name},
        ]);
    }
  }

  Future<void> _more() async {
    final sheet = _sheet;
    final tab = _current;
    if (sheet == null || tab == null) return;
    final frozen = tab.freezeRows > 0 || tab.freezeCols > 0;
    final choice = await showActions<String>(
      context,
      title: sheet.name,
      actions: [
        const SheetAction('rename', 'Rename sheet', Ic.editOutlined),
        SheetAction(
          'freeze',
          'Freeze rows above and columns left of $_ref',
          Ic.freeze,
        ),
        if (frozen) const SheetAction('unfreeze', 'Unfreeze', Ic.freeze),
        const SheetAction('xlsx', 'Export as Excel (.xlsx)', Ic.downloadOutlined),
        const SheetAction('replace', 'Replace from a file…', Ic.uploadOutlined),
        const SheetAction('delete', 'Delete sheet', Ic.deleteOutline, danger: true),
      ],
    );
    if (!mounted || choice == null) return;
    switch (choice) {
      case 'rename':
        final name = await _askName('Rename sheet', 'Rename', initial: sheet.name);
        if (name == null || name.isEmpty || name == sheet.name) return;
        try {
          await _api.renameSheet(sheet.id, name);
          await _load();
        } on ApiError catch (e) {
          _toast(e.message);
        }
      case 'freeze':
        _apply([
          _op('freeze', {'rows': _row, 'cols': _col}),
        ]);
      case 'unfreeze':
        _apply([
          _op('freeze', {'rows': 0, 'cols': 0}),
        ]);
      case 'xlsx':
        await exportSheet(context, _api, sheet.id, sheet.name);
      case 'replace':
        final sure = await confirm(
          context,
          title: 'Replace ${sheet.name}?',
          message: 'Its tabs are replaced by the file’s, for everyone.',
          action: 'Choose a file',
          danger: false,
        );
        if (!sure) return;
        try {
          final file = await pickSheetFile();
          if (file == null || !mounted) return;
          final made = await _api.importSheet(file.name, file.bytes, sheetId: sheet.id);
          if (mounted) setState(() => _sheet = made);
        } on ApiError catch (e) {
          _toast(e.message);
        } catch (e) {
          _toast('$e');
        }
      case 'delete':
        final sure = await confirm(
          context,
          title: 'Delete ${sheet.name}?',
          message: 'Every tab goes with it, for everyone. This can’t be undone.',
          action: 'Delete',
        );
        if (!sure) return;
        try {
          await _api.deleteSheet(sheet.id);
          if (mounted) Navigator.of(context).pop();
        } on ApiError catch (e) {
          _toast(e.message);
        }
    }
  }

  // --- layout -----------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final sheet = _sheet;
    final tab = _current;
    return Scaffold(
      appBar: AppBar(
        leadingWidth: 64,
        leading: const GlassBack(),
        centerTitle: false,
        title: Text(
          sheet?.name ?? widget.title ?? 'Sheet',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: p.text, fontSize: 17, fontWeight: FontWeight.w700),
        ),
        actions: [
          if (_inFlight > 0)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: SizedBox.square(
                dimension: 14,
                child: CircularProgressIndicator(strokeWidth: 1.5, color: p.textFaint),
              ),
            ),
          if (sheet != null) GlassButton(icon: Ic.more, tooltip: 'More', onPressed: _more),
          const SizedBox(width: 10),
        ],
      ),
      body: sheet == null || tab == null
          ? Center(
              child: _error == null
                  ? const CircularProgressIndicator.adaptive()
                  : Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        spacing: 10,
                        children: [
                          Notice(_error!),
                          PillButton(
                            label: 'Try again',
                            kind: ButtonKind.secondary,
                            onPressed: _load,
                          ),
                        ],
                      ),
                    ),
            )
          : Column(
              children: [
                _formulaBar(p),
                AnimatedSize(
                  duration: const Duration(milliseconds: 200),
                  child: _updatedBy == null
                      ? const SizedBox(width: double.infinity)
                      : Container(
                          width: double.infinity,
                          color: p.raised,
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                          child: Text(
                            'Updated by $_updatedBy',
                            style: TextStyle(color: p.textDim, fontSize: 13),
                          ),
                        ),
                ),
                Expanded(
                  child: SheetGrid(
                    key: ValueKey('${sheet.id}/$_tab'),
                    tab: tab,
                    typed: _typed[tab.name] ?? const {},
                    row: _row,
                    col: _col,
                    onTap: _tapCell,
                    onLongPress: _cellMenu,
                  ),
                ),
                _tabsBar(p, sheet),
              ],
            ),
    );
  }

  Widget _formulaBar(Palette p) {
    final raw = _rawOf(_row, _col);
    return Container(
      decoration: BoxDecoration(
        color: p.bg,
        border: Border(bottom: BorderSide(color: p.line)),
      ),
      padding: const EdgeInsets.fromLTRB(12, 4, 6, 4),
      child: Row(
        children: [
          Container(
            constraints: const BoxConstraints(minWidth: 52),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            decoration: BoxDecoration(color: p.raised, borderRadius: BorderRadius.circular(Radii.sm)),
            child: Text(
              _ref,
              textAlign: TextAlign.center,
              style: TextStyle(color: p.textDim, fontSize: 13, fontWeight: FontWeight.w600),
            ),
          ),
          const SizedBox(width: 8),
          Text('fx', style: TextStyle(color: p.textFaint, fontSize: 13, fontStyle: FontStyle.italic)),
          const SizedBox(width: 8),
          Expanded(
            child: _editing
                ? TextField(
                    key: const ValueKey('formula-input'),
                    controller: _input,
                    focusNode: _focus,
                    autofocus: true,
                    autocorrect: false,
                    enableSuggestions: false,
                    textInputAction: TextInputAction.next,
                    // Return writes the cell and goes on to the one below, keyboard up.
                    onEditingComplete: () {},
                    onSubmitted: (_) => _commit(next: true),
                    style: TextStyle(color: p.text, fontSize: 15),
                    decoration: const InputDecoration(
                      isDense: true,
                      border: InputBorder.none,
                      contentPadding: EdgeInsets.symmetric(vertical: 10),
                    ),
                  )
                : Semantics(
                    button: true,
                    label: 'Edit $_ref',
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: _startEdit,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 10),
                        child: Text(
                          raw.isEmpty ? 'Tap to type' : raw,
                          key: const ValueKey('formula-text'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: raw.isEmpty ? p.textFaint : p.text, fontSize: 15),
                        ),
                      ),
                    ),
                  ),
          ),
          if (_editing) ...[
            IconButton(
              tooltip: 'Cancel',
              icon: Icon(Ic.close, color: p.textDim, size: 20),
              onPressed: _cancelEdit,
            ),
            IconButton(
              tooltip: 'Done',
              icon: Icon(Ic.check, color: p.text, size: 20),
              onPressed: _commit,
            ),
          ],
        ],
      ),
    );
  }

  Widget _tabsBar(Palette p, SheetFull sheet) {
    return Container(
      decoration: BoxDecoration(
        color: p.surface,
        border: Border(top: BorderSide(color: p.line)),
      ),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 46,
          child: Row(
            children: [
              Expanded(
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                  children: [
                    for (final (i, t) in sheet.tabs.indexed)
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: Material(
                          color: i == _tab ? p.raised : Colors.transparent,
                          borderRadius: BorderRadius.circular(Radii.sm),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(Radii.sm),
                            onTap: () => i == _tab ? _tabMenu(i) : _switchTab(i),
                            onLongPress: () => _tabMenu(i),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 14),
                              child: Center(
                                child: Text(
                                  t.name,
                                  style: TextStyle(
                                    color: i == _tab ? p.text : p.textDim,
                                    fontSize: 14,
                                    fontWeight: i == _tab ? FontWeight.w600 : FontWeight.w400,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Add tab',
                icon: Icon(Ic.add, color: p.textDim),
                onPressed: _addTab,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A menu that may be longer than the screen: [showActions]'s rows, scrolling.
class _MenuSheet extends StatelessWidget {
  const _MenuSheet({required this.title, required this.actions});
  final String title;
  final List<SheetAction<String>> actions;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.7),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 10),
              child: Text(
                title,
                textAlign: TextAlign.center,
                style: TextStyle(color: p.textDim, fontSize: 14, fontWeight: FontWeight.w600),
              ),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final a in actions)
                    ListTile(
                      contentPadding: const EdgeInsets.symmetric(horizontal: 24),
                      minTileHeight: 50,
                      leading: Icon(a.icon, color: a.danger ? p.danger : p.text),
                      title: Text(
                        a.label,
                        style: TextStyle(
                          color: a.danger ? p.danger : p.text,
                          fontSize: 16.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      onTap: () {
                        tap();
                        Navigator.pop(context, a.value);
                      },
                    ),
                ],
              ),
            ),
            const SizedBox(height: 4),
          ],
        ),
      ),
    );
  }
}

// --- the grid ---------------------------------------------------------------------------

/// Sizes at 100%, before pinch zoom.
abstract final class _Geometry {
  static const rowHeight = 30.0;
  static const colWidth = 100.0;
  static const headHeight = 26.0;
  static const numbersWidth = 46.0;
  static const fontSize = 13.5;
}

enum _Lock { none, horizontal, vertical }

/// A tab as a grid. It scrolls itself, both ways, and builds only the cells on screen:
/// gridlines are painted, and a widget is made only for each visible cell that holds
/// something. The column letters and row numbers stay put, and so do frozen rows and
/// columns. Pinch to zoom.
class SheetGrid extends StatefulWidget {
  const SheetGrid({
    super.key,
    required this.tab,
    required this.typed,
    required this.row,
    required this.col,
    required this.onTap,
    required this.onLongPress,
  });
  final SheetTab tab;

  /// Typed but not yet saved: shown in place of what the cell held.
  final Map<String, String> typed;
  final int row;
  final int col;
  final void Function(int row, int col) onTap;
  final void Function(int row, int col) onLongPress;

  @override
  State<SheetGrid> createState() => _SheetGridState();
}

class _SheetGridState extends State<SheetGrid> with SingleTickerProviderStateMixin {
  double _sx = 0;
  double _sy = 0;
  double _zoom = 1;
  double _zoomAtStart = 1;
  _Lock _lock = _Lock.none;
  bool _locked = false;
  Size _size = Size.zero;

  late final Ticker _ticker = createTicker(_fling);
  Simulation? _flingX;
  Simulation? _flingY;
  double _flingFromX = 0;
  double _flingFromY = 0;

  // Laid out from the tab: column edges, and which columns of each row hold something.
  late List<double> _lefts;
  late Map<int, List<int>> _filled;
  late int _rows;
  late int _cols;

  @override
  void initState() {
    super.initState();
    _index();
  }

  @override
  void didUpdateWidget(SheetGrid old) {
    super.didUpdateWidget(old);
    if (old.tab != widget.tab || old.typed != widget.typed || old.typed.length != widget.typed.length) {
      _index();
    }
    if (old.row != widget.row || old.col != widget.col) _reveal(widget.row, widget.col);
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  void _index() {
    final tab = widget.tab;
    _filled = {};
    void add(String ref) {
      final rc = parseCellRef(ref);
      if (rc == null) return;
      (_filled[rc.$1] ??= []).add(rc.$2);
    }

    for (final ref in tab.cells.keys) {
      add(ref);
    }
    for (final ref in tab.formats.keys) {
      if (!tab.cells.containsKey(ref)) add(ref);
    }
    for (final ref in widget.typed.keys) {
      if (!tab.cells.containsKey(ref) && !tab.formats.containsKey(ref)) add(ref);
    }
    for (final cols in _filled.values) {
      cols.sort();
    }
    // Room to type past what is filled, within the sheet's limits.
    _rows = math.min(maxSheetRows, math.max(tab.rows + 50, 100));
    _cols = math.min(maxSheetCols, math.max(tab.cols + 6, 26));
    _layoutColumns();
  }

  void _layoutColumns() {
    _lefts = List<double>.filled(_cols + 1, 0);
    for (var c = 0; c < _cols; c++) {
      final w = widget.tab.widths[columnLetter(c)] ?? _Geometry.colWidth;
      _lefts[c + 1] = _lefts[c] + w * _zoom;
    }
  }

  double get _rowH => _Geometry.rowHeight * _zoom;
  double get _headH => _Geometry.headHeight * math.max(1, math.min(_zoom, 1.4));
  double get _numW => _Geometry.numbersWidth * math.max(1, math.min(_zoom, 1.4));
  int get _fr => math.min(widget.tab.freezeRows, _rows);
  int get _fc => math.min(widget.tab.freezeCols, _cols);
  double get _frozenW => _lefts[_fc];
  double get _frozenH => _fr * _rowH;
  double get _bodyW => math.max(0, _size.width - _numW - _frozenW);
  double get _bodyH => math.max(0, _size.height - _headH - _frozenH);
  double get _maxX => math.max(0, _lefts[_cols] - _frozenW - _bodyW);
  double get _maxY => math.max(0, (_rows - _fr) * _rowH - _bodyH);

  void _clamp() {
    _sx = _sx.clamp(0, _maxX);
    _sy = _sy.clamp(0, _maxY);
  }

  /// The first column whose right edge is past [x].
  int _colAt(double x) {
    var lo = 0, hi = _cols - 1;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (_lefts[mid + 1] > x) {
        hi = mid;
      } else {
        lo = mid + 1;
      }
    }
    return lo;
  }

  /// Scrolls just enough to show the cell, as the selection moves past the edge.
  void _reveal(int row, int col) {
    if (_size == Size.zero) return;
    if (col >= _fc && col < _cols) {
      final left = _lefts[col] - _frozenW;
      final right = _lefts[col + 1] - _frozenW;
      if (left < _sx) _sx = left;
      if (right > _sx + _bodyW) _sx = right - _bodyW;
    }
    if (row >= _fr) {
      final top = (row - _fr) * _rowH;
      if (top < _sy) _sy = top;
      if (top + _rowH > _sy + _bodyH) _sy = top + _rowH - _bodyH;
    }
    _clamp();
  }

  /// The cell under a point on the grid, or null on the letters or numbers.
  (int, int)? _hit(Offset at) {
    final x = at.dx - _numW;
    final y = at.dy - _headH;
    if (x < 0 || y < 0) return null;
    final cx = x < _frozenW ? x : x + _sx;
    final cy = y < _frozenH ? y : y + _sy;
    final row = (cy / _rowH).floor();
    if (row >= _rows || cx >= _lefts[_cols]) return null;
    return (row, _colAt(cx));
  }

  // --- gestures

  void _stop() {
    if (_ticker.isActive) _ticker.stop();
  }

  void _start(ScaleStartDetails d) {
    _stop();
    _zoomAtStart = _zoom;
    _lock = _Lock.none;
    _locked = false;
  }

  void _update(ScaleUpdateDetails d) {
    setState(() {
      if (d.pointerCount > 1 && d.scale != 1) {
        final next = (_zoomAtStart * d.scale).clamp(0.5, 2.5);
        if (next != _zoom) {
          final ratio = next / _zoom;
          _zoom = next;
          _sx *= ratio;
          _sy *= ratio;
          _layoutColumns();
        }
      }
      var dx = d.focalPointDelta.dx;
      var dy = d.focalPointDelta.dy;
      // A drag that starts mostly up or down stays up or down, and likewise across.
      if (!_locked && d.pointerCount == 1 && (dx != 0 || dy != 0)) {
        _locked = true;
        if (dy.abs() > dx.abs() * 2) {
          _lock = _Lock.vertical;
        } else if (dx.abs() > dy.abs() * 2) {
          _lock = _Lock.horizontal;
        }
      }
      if (_lock == _Lock.vertical) dx = 0;
      if (_lock == _Lock.horizontal) dy = 0;
      _sx -= dx;
      _sy -= dy;
      _clamp();
    });
  }

  void _end(ScaleEndDetails d) {
    if (d.pointerCount > 0) return;
    var v = d.velocity.pixelsPerSecond;
    if (_lock == _Lock.vertical) v = Offset(0, v.dy);
    if (_lock == _Lock.horizontal) v = Offset(v.dx, 0);
    if (v.distance < 50) return;
    _flingFromX = _sx;
    _flingFromY = _sy;
    _flingX = FrictionSimulation(0.135, 0, -v.dx);
    _flingY = FrictionSimulation(0.135, 0, -v.dy);
    _ticker.start();
  }

  void _fling(Duration elapsed) {
    final t = elapsed.inMicroseconds / 1e6;
    final fx = _flingX, fy = _flingY;
    if (fx == null || fy == null) return _stop();
    setState(() {
      _sx = _flingFromX + fx.x(t);
      _sy = _flingFromY + fy.x(t);
      _clamp();
    });
    final stuckX = _sx <= 0 || _sx >= _maxX || fx.isDone(t);
    final stuckY = _sy <= 0 || _sy >= _maxY || fy.isDone(t);
    if ((fx.isDone(t) && fy.isDone(t)) || (stuckX && stuckY)) _stop();
  }

  void _wheel(PointerSignalEvent e) {
    if (e is PointerScrollEvent) {
      _stop();
      setState(() {
        _sx += e.scrollDelta.dx;
        _sy += e.scrollDelta.dy;
        _clamp();
      });
    }
  }

  // --- painting

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return LayoutBuilder(
      builder: (context, box) {
        final size = Size(box.maxWidth, box.maxHeight);
        if (size != _size) {
          final first = _size == Size.zero;
          _size = size;
          if (first) _reveal(widget.row, widget.col);
          _clamp();
        }
        final numW = _numW, headH = _headH, frozenW = _frozenW, frozenH = _frozenH;
        final bodyW = _bodyW, bodyH = _bodyH;
        final children = <Widget>[
          // Cells: the frozen corner, the frozen rows, the frozen columns, and the rest.
          if (_fr > 0 && _fc > 0)
            _pane(p, Rect.fromLTWH(numW, headH, frozenW, frozenH), 0, _fr, 0, _fc, 0, 0),
          if (_fr > 0)
            _pane(p, Rect.fromLTWH(numW + frozenW, headH, bodyW, frozenH), 0, _fr, _fc, _cols, _sx, 0),
          if (_fc > 0)
            _pane(p, Rect.fromLTWH(numW, headH + frozenH, frozenW, bodyH), _fr, _rows, 0, _fc, 0, _sy),
          _pane(p, Rect.fromLTWH(numW + frozenW, headH + frozenH, bodyW, bodyH), _fr, _rows, _fc, _cols, _sx, _sy),
          // The letters across the top, and the numbers down the side.
          if (_fc > 0) _letters(p, Rect.fromLTWH(numW, 0, frozenW, headH), 0, _fc, 0),
          _letters(p, Rect.fromLTWH(numW + frozenW, 0, bodyW, headH), _fc, _cols, _sx),
          if (_fr > 0) _numbers(p, Rect.fromLTWH(0, headH, numW, frozenH), 0, _fr, 0),
          _numbers(p, Rect.fromLTWH(0, headH + frozenH, numW, bodyH), _fr, _rows, _sy),
          Positioned(
            left: 0,
            top: 0,
            width: numW,
            height: headH,
            child: Container(
              decoration: BoxDecoration(
                color: p.surface,
                border: Border(
                  right: BorderSide(color: p.lineStrong, width: 0.5),
                  bottom: BorderSide(color: p.lineStrong, width: 0.5),
                ),
              ),
            ),
          ),
          // Where the frozen panes end.
          if (_fr > 0)
            Positioned(
              left: 0,
              right: 0,
              top: headH + frozenH - 1,
              height: 2,
              child: IgnorePointer(child: ColoredBox(color: p.lineStrong)),
            ),
          if (_fc > 0)
            Positioned(
              top: 0,
              bottom: 0,
              left: numW + frozenW - 1,
              width: 2,
              child: IgnorePointer(child: ColoredBox(color: p.lineStrong)),
            ),
        ];
        return Listener(
          onPointerSignal: _wheel,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onScaleStart: _start,
            onScaleUpdate: _update,
            onScaleEnd: _end,
            onTapDown: (_) => _stop(),
            onTapUp: (d) {
              final hit = _hit(d.localPosition);
              if (hit != null) widget.onTap(hit.$1, hit.$2);
            },
            onLongPressStart: (d) {
              final hit = _hit(d.localPosition);
              if (hit != null) widget.onLongPress(hit.$1, hit.$2);
            },
            child: ClipRect(
              child: ColoredBox(color: p.bg, child: Stack(children: children)),
            ),
          ),
        );
      },
    );
  }

  /// The visible rows of [r0]..[r1] and columns of [c0]..[c1], scrolled by [sx], [sy]
  /// within them, drawn into [area].
  ({int r0, int r1, int c0, int c1}) _visible(Rect area, int r0, int r1, int c0, int c1, double sx, double sy) {
    final rowH = _rowH;
    final first = math.min(r1, r0 + (sy / rowH).floor());
    final last = math.min(r1, r0 + ((sy + area.height) / rowH).ceil());
    final x0 = _lefts[c0] + sx;
    final cFirst = c0 >= c1 ? c1 : math.max(c0, _colAt(x0));
    var cLast = cFirst;
    while (cLast < c1 && _lefts[cLast] < x0 + area.width) {
      cLast++;
    }
    return (r0: first, r1: last, c0: cFirst, c1: cLast);
  }

  Widget _pane(Palette p, Rect area, int r0, int r1, int c0, int c1, double sx, double sy) {
    if (area.width <= 0 || area.height <= 0) return const SizedBox.shrink();
    final v = _visible(area, r0, r1, c0, c1, sx, sy);
    final rowH = _rowH;
    final ox = _lefts[c0] + sx;
    final oy = r0 * rowH + sy;
    final tab = widget.tab;
    final cells = <Widget>[];
    for (var r = v.r0; r < v.r1; r++) {
      final cols = _filled[r];
      if (cols == null) continue;
      for (final c in cols) {
        if (c < v.c0 || c >= v.c1) continue;
        final ref = cellRef(r, c);
        cells.add(
          Positioned(
            key: ValueKey(ref),
            left: _lefts[c] - ox,
            top: r * rowH - oy,
            width: _lefts[c + 1] - _lefts[c],
            height: rowH,
            child: _Cell(
              cell: tab.cells[ref],
              format: tab.formats[ref],
              typed: widget.typed[ref],
              zoom: _zoom,
            ),
          ),
        );
      }
    }
    final sel = widget.row >= r0 && widget.row < r1 && widget.col >= c0 && widget.col < c1;
    return Positioned.fromRect(
      rect: area,
      child: ClipRect(
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            ...cells,
            Positioned.fill(
              child: IgnorePointer(
                child: CustomPaint(
                  painter: _Lines(
                    xs: [for (var c = v.c0; c <= v.c1 && c <= _cols; c++) _lefts[c] - ox],
                    ys: [for (var r = v.r0; r <= v.r1; r++) r * rowH - oy],
                    color: p.line,
                  ),
                ),
              ),
            ),
            if (sel)
              Positioned(
                left: _lefts[widget.col] - ox - 1,
                top: widget.row * rowH - oy - 1,
                width: _lefts[widget.col + 1] - _lefts[widget.col] + 2,
                height: rowH + 2,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(border: Border.all(color: p.signal, width: 2)),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _letters(Palette p, Rect area, int c0, int c1, double sx) {
    if (area.width <= 0) return const SizedBox.shrink();
    final v = _visible(area, 0, 1, c0, c1, sx, 0);
    final ox = _lefts[c0] + sx;
    final size = 11.5 * math.max(1, math.min(_zoom, 1.4));
    return Positioned.fromRect(
      rect: area,
      child: ClipRect(
        child: ColoredBox(
          color: p.surface,
          child: Stack(
            children: [
              for (var c = v.c0; c < v.c1; c++)
                Positioned(
                  left: _lefts[c] - ox,
                  top: 0,
                  bottom: 0,
                  width: _lefts[c + 1] - _lefts[c],
                  child: Container(
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: c == widget.col ? p.raised : null,
                      border: Border(
                        right: BorderSide(color: p.line, width: 0.5),
                        bottom: BorderSide(color: p.lineStrong, width: 0.5),
                      ),
                    ),
                    child: Text(
                      columnLetter(c),
                      style: TextStyle(
                        color: c == widget.col ? p.text : p.textFaint,
                        fontSize: size,
                        fontWeight: c == widget.col ? FontWeight.w700 : FontWeight.w500,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _numbers(Palette p, Rect area, int r0, int r1, double sy) {
    if (area.height <= 0) return const SizedBox.shrink();
    final v = _visible(area, r0, r1, 0, 0, 0, sy);
    final rowH = _rowH;
    final oy = r0 * rowH + sy;
    final size = 11.5 * math.max(1, math.min(_zoom, 1.4));
    return Positioned.fromRect(
      rect: area,
      child: ClipRect(
        child: ColoredBox(
          color: p.surface,
          child: Stack(
            children: [
              for (var r = v.r0; r < v.r1; r++)
                Positioned(
                  left: 0,
                  right: 0,
                  top: r * rowH - oy,
                  height: rowH,
                  child: Container(
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: r == widget.row ? p.raised : null,
                      border: Border(
                        right: BorderSide(color: p.lineStrong, width: 0.5),
                        bottom: BorderSide(color: p.line, width: 0.5),
                      ),
                    ),
                    child: Text(
                      '${r + 1}',
                      maxLines: 1,
                      style: TextStyle(
                        color: r == widget.row ? p.text : p.textFaint,
                        fontSize: size,
                        fontWeight: r == widget.row ? FontWeight.w700 : FontWeight.w500,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One cell that holds something: its text as worked out and formatted.
class _Cell extends StatelessWidget {
  const _Cell({required this.cell, required this.format, required this.typed, required this.zoom});
  final SheetCell? cell;
  final CellFormat? format;
  final String? typed;
  final double zoom;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final f = format;
    final text = typed ?? cell?.text ?? '';
    final number = typed != null ? num.tryParse(typed!.replaceAll(',', '')) != null : (cell?.isNumber ?? false);
    final error = typed == null && (cell?.isError ?? false);
    final align = switch (f?.align ?? '') {
      'left' => Alignment.centerLeft,
      'center' => Alignment.center,
      'right' => Alignment.centerRight,
      _ => number ? Alignment.centerRight : (error ? Alignment.center : Alignment.centerLeft),
    };
    final fill = f == null ? null : _hex(f.fill);
    var color = f == null ? null : _hex(f.color);
    color ??= error ? p.danger : p.text;
    if (fill != null && f!.color.isEmpty) {
      // Readable on the fill whatever the theme: dark text on a light fill.
      color = fill.computeLuminance() > 0.5 ? const Color(0xFF111111) : const Color(0xFFF5F5F5);
    }
    return Container(
      color: fill,
      alignment: align,
      padding: EdgeInsets.symmetric(horizontal: 5 * zoom),
      child: Text(
        text,
        maxLines: 1,
        softWrap: false,
        overflow: TextOverflow.clip,
        style: TextStyle(
          color: color,
          fontSize: _Geometry.fontSize * zoom,
          fontWeight: f?.bold == true ? FontWeight.w700 : FontWeight.w400,
          fontStyle: f?.italic == true ? FontStyle.italic : FontStyle.normal,
          decoration: f?.underline == true ? TextDecoration.underline : null,
          decorationColor: color,
          fontFeatures: number ? const [FontFeature.tabularFigures()] : null,
        ),
      ),
    );
  }
}

/// The gridlines of what is on screen.
class _Lines extends CustomPainter {
  _Lines({required this.xs, required this.ys, required this.color});
  final List<double> xs;
  final List<double> ys;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 0.5;
    for (final x in xs) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), paint);
    }
    for (final y in ys) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), paint);
    }
  }

  @override
  bool shouldRepaint(_Lines old) => true;
}
