import 'package:flutter/material.dart';
import '../domain/organization.dart';

class SelectableObject {
  const SelectableObject(
      {required this.ref, required this.title, this.subtitle});
  final ObjectRef ref;
  final String title;
  final String? subtitle;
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
            onCreate: onCreate));

class _ObjectSelector extends StatefulWidget {
  const _ObjectSelector(
      {required this.objects,
      required this.organization,
      required this.selected,
      required this.multiple,
      required this.title,
      this.allowedKinds,
      this.onCreate});
  final List<SelectableObject> objects;
  final OrganizationSnapshot organization;
  final Set<ObjectRef> selected;
  final bool multiple;
  final String title;
  final Set<OrganizationKind>? allowedKinds;
  final Future<SelectableObject?> Function(OrganizationKind)? onCreate;
  @override
  State<_ObjectSelector> createState() => _ObjectSelectorState();
}

class _ObjectSelectorState extends State<_ObjectSelector> {
  late final objects = [...widget.objects];
  late final selected = {...widget.selected};
  String search = '';
  OrganizationKind? kind;
  String? category, tag;
  bool reverse = false;
  bool creating = false;
  @override
  Widget build(BuildContext context) {
    final org = widget.organization;
    final kinds = widget.allowedKinds ?? OrganizationKind.values.toSet();
    final rows = objects.where((item) {
      if (!kinds.contains(item.ref.kind) ||
          (kind != null && item.ref.kind != kind)) return false;
      if (category != null && !org.categoryMatches(item.ref, category!)) {
        return false;
      }
      if (tag != null && !org.tagMatches(item.ref, tag!)) return false;
      final text = '${item.title} ${item.subtitle ?? ''}'.toLowerCase();
      return text.contains(search.trim().toLowerCase());
    }).toList()
      ..sort((a, b) => reverse
          ? b.title.toLowerCase().compareTo(a.title.toLowerCase())
          : a.title.toLowerCase().compareTo(b.title.toLowerCase()));
    return Dialog(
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
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(Icons.close))
                  ]),
                  TextField(
                      decoration: const InputDecoration(
                          labelText: 'Search', prefixIcon: Icon(Icons.search)),
                      onChanged: (v) => setState(() => search = v)),
                  Row(children: [
                    Expanded(
                        child: DropdownButtonFormField<OrganizationKind>(
                            isExpanded: true,
                            value: kind,
                            decoration:
                                const InputDecoration(labelText: 'Type'),
                            items: [
                              const DropdownMenuItem(
                                  value: null, child: Text('All types')),
                              for (final k in kinds)
                                DropdownMenuItem(value: k, child: Text(k.name))
                            ],
                            onChanged: (v) => setState(() => kind = v))),
                    IconButton(
                        tooltip: reverse ? 'Sort A–Z' : 'Sort Z–A',
                        onPressed: () => setState(() => reverse = !reverse),
                        icon: const Icon(Icons.sort_by_alpha)),
                  ]),
                  Row(children: [
                    Expanded(
                        child: DropdownButtonFormField<String>(
                            isExpanded: true,
                            value: category,
                            decoration:
                                const InputDecoration(labelText: 'Category'),
                            items: [
                              const DropdownMenuItem(
                                  value: null, child: Text('All categories')),
                              for (final c in org.categories)
                                DropdownMenuItem(
                                    value: c.id,
                                    child: Text(org.categoryPath(c.id),
                                        overflow: TextOverflow.ellipsis))
                            ],
                            onChanged: (v) => setState(() => category = v))),
                    const SizedBox(width: 8),
                    Expanded(
                        child: DropdownButtonFormField<String>(
                            isExpanded: true,
                            value: tag,
                            decoration: const InputDecoration(labelText: 'Tag'),
                            items: [
                              const DropdownMenuItem(
                                  value: null, child: Text('All tags')),
                              for (final t in org.tags)
                                DropdownMenuItem(
                                    value: t.id,
                                    child: Text(t.title,
                                        overflow: TextOverflow.ellipsis))
                            ],
                            onChanged: (v) => setState(() => tag = v))),
                  ]),
                  if (widget.onCreate != null)
                    Align(
                        alignment: Alignment.centerLeft,
                        child: PopupMenuButton<OrganizationKind>(
                            enabled: !creating,
                            tooltip: 'Create object',
                            onSelected: (kind) async {
                              setState(() => creating = true);
                              try {
                                final item = await widget.onCreate!(kind);
                                if (!context.mounted ||
                                    !mounted ||
                                    item == null) return;
                                if (!widget.multiple) {
                                  Navigator.pop(context, [item.ref]);
                                  return;
                                }
                                setState(() {
                                  objects.removeWhere((o) => o.ref == item.ref);
                                  objects.add(item);
                                  selected.add(item.ref);
                                  search = '';
                                  this.kind = null;
                                  category = null;
                                  tag = null;
                                });
                              } finally {
                                if (mounted) setState(() => creating = false);
                              }
                            },
                            itemBuilder: (_) => [
                                  for (final k in kinds)
                                    PopupMenuItem(
                                        value: k, child: Text('New ${k.name}'))
                                ],
                            child: const Padding(
                                padding: EdgeInsets.symmetric(vertical: 12),
                                child: Text('＋ Create new')))),
                  Expanded(
                      child: rows.isEmpty
                          ? const Center(child: Text('No matches'))
                          : ListView.builder(
                              itemCount: rows.length,
                              itemBuilder: (context, index) {
                                final item = rows[index];
                                final subtitle = [
                                  item.ref.kind.name,
                                  if (item.subtitle != null) item.subtitle!,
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
                              })),
                  if (widget.multiple)
                    Row(children: [
                      Expanded(child: Text('${selected.length} selected')),
                      FilledButton(
                          onPressed: () =>
                              Navigator.pop(context, selected.toList()),
                          child: const Text('Select'))
                    ]),
                ]))));
  }
}
