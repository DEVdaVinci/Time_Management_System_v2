import 'package:flutter/material.dart';
import '../domain/organization.dart';

class SelectableObject {
  const SelectableObject(
      {required this.ref,
      required this.title,
      this.subtitle,
      this.undefined = false,
      this.lastUsedAt,
      this.useCount});
  final bool undefined;
  final ObjectRef ref;
  String get kindName => undefined ? 'Undefined' : ref.kind.name;
  final String title;
  final String? subtitle;
  final DateTime? lastUsedAt;
  final int? useCount;
}

enum _ObjectSort { ascending, descending, recent, frequent }

/// A lazy searchable single-choice list. An empty identifier clears the filter;
/// null means the dialog was dismissed.
Future<String?> showNamedOption(
  BuildContext context, {
  required String title,
  required List<(String, String)> options,
  String? selected,
  String? clearLabel,
}) {
  var query = '';
  return showDialog<String>(
      context: context,
      builder: (context) => StatefulBuilder(builder: (context, update) {
            final visible = options
                .where((item) =>
                    item.$2.toLowerCase().contains(query.trim().toLowerCase()))
                .toList();
            return AlertDialog(
                title: Text(title),
                content: SizedBox(
                    width: 400,
                    height: 360,
                    child: Column(children: [
                      TextField(
                          decoration: const InputDecoration(
                              labelText: 'Search options',
                              prefixIcon: Icon(Icons.search)),
                          onChanged: (value) => update(() => query = value)),
                      if (clearLabel != null)
                        ListTile(
                            title: Text(clearLabel),
                            selected: selected == null,
                            onTap: () => Navigator.pop(context, '')),
                      Expanded(
                          child: visible.isEmpty
                              ? const Center(child: Text('No matches'))
                              : ListView.builder(
                                  itemCount: visible.length,
                                  itemBuilder: (context, i) {
                                    final item = visible[i];
                                    return ListTile(
                                        title: Text(item.$2),
                                        selected: selected == item.$1,
                                        onTap: () =>
                                            Navigator.pop(context, item.$1));
                                  })),
                    ])),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('Cancel'))
                ]);
          }));
}

Future<List<ObjectRef>?> showObjectSelector(
  BuildContext context, {
  required List<SelectableObject> objects,
  required OrganizationSnapshot organization,
  Set<ObjectRef> selected = const {},
  bool multiple = true,
  String title = 'Select objects',
  Set<OrganizationKind>? allowedKinds,
  Future<SelectableObject?> Function(OrganizationKind)? onCreate,
  Future<SelectableObject?> Function(String)? onQuickCreate,
}) =>
    showDialog<List<ObjectRef>>(
        context: context,
        builder: (_) => _ObjectSelector(
            objects: objects,
            organization: organization,
            selected: selected,
            multiple: multiple,
            title: title,
            allowedKinds: allowedKinds,
            onQuickCreate: onQuickCreate,
            onCreate: onCreate));

class _ObjectSelector extends StatefulWidget {
  const _ObjectSelector(
      {required this.objects,
      required this.organization,
      required this.selected,
      required this.multiple,
      required this.title,
      this.allowedKinds,
      this.onQuickCreate,
      this.onCreate});
  final List<SelectableObject> objects;
  final OrganizationSnapshot organization;
  final Set<ObjectRef> selected;
  final bool multiple;
  final String title;
  final Set<OrganizationKind>? allowedKinds;
  final Future<SelectableObject?> Function(String)? onQuickCreate;
  final Future<SelectableObject?> Function(OrganizationKind)? onCreate;
  @override
  State<_ObjectSelector> createState() => _ObjectSelectorState();
}

class _ObjectSelectorState extends State<_ObjectSelector> {
  late final objects = [...widget.objects];
  late final selected = {...widget.selected};
  final _searchController = TextEditingController();
  String search = '';
  String? kind;
  String? category, tag;
  late _ObjectSort sort = widget.objects.any((item) => item.lastUsedAt != null)
      ? _ObjectSort.recent
      : _ObjectSort.ascending;
  bool onlySelected = false;
  bool creating = false;
  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> create(Future<SelectableObject?> Function() callback) async {
    if (creating) return;
    setState(() {
      creationError = null;
      creating = true;
    });
    try {
      FocusScope.of(context).unfocus();
      final item = await callback();
      if (!mounted || item == null) return;
      if (!widget.multiple) {
        Navigator.pop(context, [item.ref]);
        return;
      }
      setState(() {
        objects.removeWhere((o) => o.ref == item.ref);
        objects.add(item);
        selected.add(item.ref);
        search = '';
        _searchController.clear();
        kind = null;
        category = null;
        tag = null;
        onlySelected = false;
      });
    } catch (error) {
      if (mounted) setState(() => creationError = error.toString());
    } finally {
      if (mounted) setState(() => creating = false);
    }
  }

  String? creationError;

  @override
  Widget build(BuildContext context) {
    final org = widget.organization;
    final typing = MediaQuery.viewInsetsOf(context).bottom > 0;
    final showFilters =
        !typing || kind != null || category != null || tag != null;
    final kinds = widget.allowedKinds ?? OrganizationKind.values.toSet();
    final rows = objects.where((item) {
      if (!kinds.contains(item.ref.kind) ||
          (kind != null && item.kindName != kind)) return false;
      if (onlySelected && !selected.contains(item.ref)) return false;
      if (category != null && !org.categoryMatches(item.ref, category!)) {
        return false;
      }
      if (tag != null && !org.tagMatches(item.ref, tag!)) return false;
      final text =
          '${item.title} ${item.kindName} ${item.subtitle ?? ''}'.toLowerCase();
      return text.contains(search.trim().toLowerCase());
    }).toList()
      ..sort((a, b) {
        final byTitle = a.title.toLowerCase().compareTo(b.title.toLowerCase());
        final result = switch (sort) {
          _ObjectSort.ascending => byTitle,
          _ObjectSort.descending => -byTitle,
          _ObjectSort.recent => (b.lastUsedAt?.millisecondsSinceEpoch ?? -1)
              .compareTo(a.lastUsedAt?.millisecondsSinceEpoch ?? -1),
          _ObjectSort.frequent =>
            (b.useCount ?? -1).compareTo(a.useCount ?? -1),
        };
        return result == 0 ? byTitle : result;
      });
    return Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 600, maxHeight: 650),
            child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(children: [
                  Row(children: [
                    Expanded(
                        child: Text(widget.title,
                            style: Theme.of(context).textTheme.titleLarge)),
                    IconButton(
                        tooltip: 'Close',
                        onPressed:
                            creating ? null : () => Navigator.pop(context),
                        icon: const Icon(Icons.close))
                  ]),
                  TextField(
                      controller: _searchController,
                      decoration: const InputDecoration(
                          labelText: 'Search', prefixIcon: Icon(Icons.search)),
                      onChanged: (v) => setState(() => search = v)),
                  Expanded(
                      child: CustomScrollView(
                          keyboardDismissBehavior:
                              ScrollViewKeyboardDismissBehavior.onDrag,
                          slivers: [
                        SliverToBoxAdapter(
                            child: Column(children: [
                          if (creationError != null)
                            Text(creationError!,
                                style: TextStyle(
                                    color:
                                        Theme.of(context).colorScheme.error)),
                          if (widget.onQuickCreate != null)
                            TextButton(
                                onPressed: creating
                                    ? null
                                    : () => create(() =>
                                        widget.onQuickCreate!(search.trim())),
                                child: const Text('Create now, define later')),
                          if (widget.onCreate != null)
                            Align(
                                alignment: Alignment.centerLeft,
                                child: PopupMenuButton<OrganizationKind>(
                                    enabled: !creating,
                                    tooltip: 'Create object',
                                    onSelected: (kind) =>
                                        create(() => widget.onCreate!(kind)),
                                    itemBuilder: (_) => [
                                          for (final k in kinds)
                                            PopupMenuItem(
                                                value: k,
                                                child: Text('New ${k.name}'))
                                        ],
                                    child: const Padding(
                                        padding:
                                            EdgeInsets.symmetric(vertical: 12),
                                        child: Text('＋ Create new')))),
                        ])),
                        if (showFilters)
                          SliverToBoxAdapter(
                              child: Column(children: [
                            Row(children: [
                              Expanded(
                                  child: DropdownButtonFormField<String>(
                                      isExpanded: true,
                                      value: kind,
                                      decoration: const InputDecoration(
                                          labelText: 'Type'),
                                      items: [
                                        const DropdownMenuItem(
                                            value: null,
                                            child: Text('All types')),
                                        for (final k in kinds)
                                          DropdownMenuItem(
                                              value: k.name,
                                              child: Text(k.name)),
                                        if (objects.any((o) => o.undefined))
                                          const DropdownMenuItem(
                                              value: 'Undefined',
                                              child: Text('Undefined'))
                                      ],
                                      onChanged: (v) =>
                                          setState(() => kind = v))),
                              PopupMenuButton<_ObjectSort>(
                                  tooltip: 'Sort',
                                  icon: const Icon(Icons.sort_by_alpha),
                                  initialValue: sort,
                                  onSelected: (value) =>
                                      setState(() => sort = value),
                                  itemBuilder: (_) => [
                                        const PopupMenuItem(
                                            value: _ObjectSort.ascending,
                                            child: Text('A–Z')),
                                        const PopupMenuItem(
                                            value: _ObjectSort.descending,
                                            child: Text('Z–A')),
                                        if (objects
                                            .any((o) => o.lastUsedAt != null))
                                          const PopupMenuItem(
                                              value: _ObjectSort.recent,
                                              child: Text('Recently used')),
                                        if (objects
                                            .any((o) => o.useCount != null))
                                          const PopupMenuItem(
                                              value: _ObjectSort.frequent,
                                              child: Text('Frequently used')),
                                      ]),
                            ]),
                            Row(children: [
                              Expanded(
                                  child: OutlinedButton(
                                      onPressed: () async {
                                        final value = await showNamedOption(
                                            context,
                                            title: 'Filter category',
                                            options: [
                                              for (final c in org.categories)
                                                (c.id, org.categoryPath(c.id))
                                            ],
                                            selected: category,
                                            clearLabel: 'All categories');
                                        if (value != null && mounted) {
                                          setState(() => category =
                                              value.isEmpty ? null : value);
                                        }
                                      },
                                      child: Text(
                                          category == null
                                              ? 'All categories'
                                              : org.categoryPath(category!),
                                          overflow: TextOverflow.ellipsis))),
                              const SizedBox(width: 8),
                              Expanded(
                                  child: OutlinedButton(
                                      onPressed: () async {
                                        final value = await showNamedOption(
                                            context,
                                            title: 'Filter tag',
                                            options: [
                                              for (final t in org.tags)
                                                (t.id, t.title)
                                            ],
                                            selected: tag,
                                            clearLabel: 'All tags');
                                        if (value != null && mounted) {
                                          setState(() => tag =
                                              value.isEmpty ? null : value);
                                        }
                                      },
                                      child: Text(
                                          tag == null
                                              ? 'All tags'
                                              : org.tags
                                                      .where((t) => t.id == tag)
                                                      .firstOrNull
                                                      ?.title ??
                                                  'All tags',
                                          overflow: TextOverflow.ellipsis))),
                            ]),
                          ])),
                        if (rows.isEmpty)
                          const SliverToBoxAdapter(
                              child: Center(child: Text('No matches')))
                        else
                          SliverList.builder(
                              itemCount: rows.length,
                              itemBuilder: (context, index) {
                                final item = rows[index];
                                final subtitle = [
                                  item.kindName,
                                  if (item.subtitle != null &&
                                      item.kindName != item.subtitle)
                                    item.subtitle!,
                                  if (org.assignedCategory(item.ref) != null)
                                    org.categoryPath(
                                        org.assignedCategory(item.ref)!.id)
                                ].join(' · ');
                                return widget.multiple
                                    ? CheckboxListTile(
                                        value: selected.contains(item.ref),
                                        title: Text(item.title),
                                        subtitle: Text(subtitle),
                                        onChanged: (v) => setState(() {
                                              if (v == true) {
                                                selected.add(item.ref);
                                              } else {
                                                selected.remove(item.ref);
                                              }
                                            }))
                                    : ListTile(
                                        title: Text(item.title),
                                        subtitle: Text(subtitle),
                                        selected: selected.contains(item.ref),
                                        onTap: () =>
                                            Navigator.pop(context, [item.ref]));
                              }),
                      ])),
                  if (widget.multiple)
                    Row(children: [
                      Expanded(
                          child: TextButton(
                              onPressed: () => setState(() {
                                    onlySelected = !onlySelected;
                                    if (onlySelected) {
                                      search = '';
                                      _searchController.clear();
                                      kind = null;
                                      category = null;
                                      tag = null;
                                    }
                                  }),
                              child: Text(
                                  '${selected.length} selected${onlySelected ? ' (showing)' : ''}'))),
                      IconButton(
                          tooltip: 'Clear selection',
                          onPressed: selected.isEmpty
                              ? null
                              : () => setState(() {
                                    selected.clear();
                                    onlySelected = false;
                                  }),
                          icon: const Icon(Icons.clear_all)),
                      FilledButton(
                          onPressed: creating
                              ? null
                              : () => Navigator.pop(context, selected.toList()),
                          child: const Text('Select'))
                    ]),
                ]))));
  }
}
