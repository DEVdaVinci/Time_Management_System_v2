import 'package:flutter/material.dart';
import '../data/organization_store.dart';
import '../domain/pilot_store.dart' show newId;
import 'object_selector.dart';

class OrganizationFields extends StatelessWidget {
  const OrganizationFields(
      {super.key,
      required this.snapshot,
      required this.value,
      required this.onChanged});
  final OrganizationSnapshot snapshot;
  final OrganizationAssignment value;
  final ValueChanged<OrganizationAssignment> onChanged;
  @override
  Widget build(BuildContext context) =>
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Category'),
            subtitle: Text(value.categoryId == null
                ? 'Uncategorized'
                : snapshot.categoryPath(value.categoryId!)),
            trailing: const Icon(Icons.arrow_drop_down),
            onTap: () async {
              final id = await showNamedOption(context,
                  title: 'Select category',
                  options: [
                    for (final c in snapshot.categories)
                      (c.id, snapshot.categoryPath(c.id))
                  ],
                  selected: value.categoryId,
                  clearLabel: 'Uncategorized');
              if (id != null && context.mounted) {
                onChanged(OrganizationAssignment(
                    ref: value.ref,
                    categoryId: id.isEmpty ? null : id,
                    tagIds: value.tagIds));
              }
            }),
        ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Tags'),
            subtitle: Text(snapshot.tags
                .where((t) => value.tagIds.contains(t.id))
                .map((t) => t.title)
                .join(', ')),
            trailing: const Icon(Icons.edit),
            onTap: () async {
              final chosen = await _tagPicker(
                  context, snapshot.tags, value.tagIds.toSet(), 'Select tags');
              if (chosen != null && context.mounted) {
                onChanged(OrganizationAssignment(
                    ref: value.ref,
                    categoryId: value.categoryId,
                    tagIds: chosen));
              }
            }),
      ]);
}

Future<List<String>?> _tagPicker(BuildContext context, List<TagNode> tags,
    Set<String> initial, String title) async {
  final selected = {...initial};
  var search = '';
  return showDialog<List<String>>(
      context: context,
      builder: (context) => StatefulBuilder(builder: (context, update) {
            final visible = tags
                .where((tag) => tag.title
                    .toLowerCase()
                    .contains(search.trim().toLowerCase()))
                .toList();
            return AlertDialog(
                title: Text(title),
                content: SizedBox(
                    width: 400,
                    height: 300,
                    child: Column(children: [
                      TextField(
                          decoration: const InputDecoration(
                              labelText: 'Search tags',
                              prefixIcon: Icon(Icons.search)),
                          onChanged: (text) => update(() => search = text)),
                      Expanded(
                          child: ListView.builder(
                              itemCount: visible.length,
                              itemBuilder: (context, i) {
                                final tag = visible[i];
                                return CheckboxListTile(
                                    title: Text(tag.title),
                                    value: selected.contains(tag.id),
                                    onChanged: (v) => update(() {
                                          if (v == true) {
                                            selected.add(tag.id);
                                          } else {
                                            selected.remove(tag.id);
                                          }
                                        }));
                              })),
                    ])),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('Cancel')),
                  FilledButton(
                      onPressed: () =>
                          Navigator.pop(context, selected.toList()),
                      child: const Text('Select'))
                ]);
          }));
}

class OrganizationHome extends StatefulWidget {
  const OrganizationHome({super.key, required this.store});
  final OrganizationStore store;
  @override
  State<OrganizationHome> createState() => _OrganizationHomeState();
}

class _OrganizationHomeState extends State<OrganizationHome> {
  OrganizationSnapshot? data;
  String? error;
  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    try {
      final next = await widget.store.snapshot();
      if (mounted) {
        setState(() {
          data = next;
          error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    }
  }

  Future<void> _edit(
      {CategoryNode? category, TagNode? tag, required bool isTag}) async {
    final name = TextEditingController(text: category?.title ?? tag?.title);
    String? parent = category?.parentId;
    var parents = [...?tag?.parentIds];
    String? issue;
    bool saving = false;
    await showDialog<void>(
        context: context,
        builder: (ctx) => StatefulBuilder(
            builder: (ctx, update) => AlertDialog(
                    title: Text(category != null || tag != null
                        ? 'Edit ${isTag ? 'tag' : 'category'}'
                        : 'New ${isTag ? 'tag' : 'category'}'),
                    content: SingleChildScrollView(
                        child:
                            Column(mainAxisSize: MainAxisSize.min, children: [
                      TextField(
                          controller: name,
                          decoration: const InputDecoration(labelText: 'Name')),
                      if (isTag)
                        ListTile(
                            title: const Text('Parent tags'),
                            subtitle: Text(data!.tags
                                .where((t) => parents.contains(t.id))
                                .map((t) => t.title)
                                .join(', ')),
                            onTap: () async {
                              final result = await _tagPicker(
                                  ctx,
                                  data!.tags
                                      .where((t) => t.id != tag?.id)
                                      .toList(),
                                  parents.toSet(),
                                  'Parent tags');
                              if (result != null && ctx.mounted) {
                                update(() => parents = result);
                              }
                            })
                      else
                        DropdownButtonFormField<String>(
                            isExpanded: true,
                            value: parent,
                            decoration: const InputDecoration(
                                labelText: 'Parent category'),
                            items: [
                              const DropdownMenuItem(
                                  value: null, child: Text('Root category')),
                              for (final item in data!.categories
                                  .where((c) => c.id != category?.id))
                                DropdownMenuItem(
                                    value: item.id,
                                    child: Text(data!.categoryPath(item.id),
                                        overflow: TextOverflow.ellipsis))
                            ],
                            onChanged: (v) => update(() => parent = v)),
                      if (issue != null)
                        Text(issue!,
                            style: TextStyle(
                                color: Theme.of(ctx).colorScheme.error)),
                    ])),
                    actions: [
                      TextButton(
                          onPressed: saving ? null : () => Navigator.pop(ctx),
                          child: const Text('Cancel')),
                      FilledButton(
                          onPressed: saving
                              ? null
                              : () async {
                                  update(() => saving = true);
                                  try {
                                    if (isTag) {
                                      await widget.store.saveTag(TagNode(
                                          id: tag?.id ?? newId(),
                                          title: name.text,
                                          parentIds: parents));
                                    } else {
                                      await widget.store.saveCategory(
                                          CategoryNode(
                                              id: category?.id ?? newId(),
                                              title: name.text,
                                              parentId: parent));
                                    }
                                    if (ctx.mounted) Navigator.pop(ctx);
                                  } catch (e) {
                                    if (ctx.mounted) {
                                      update(() {
                                        issue = e.toString();
                                        saving = false;
                                      });
                                    }
                                  }
                                },
                          child: const Text('Save'))
                    ])));
    await Future<void>.delayed(const Duration(milliseconds: 250));
    name.dispose();
    await _refresh();
  }

  Future<void> _delete(String id, bool isTag) async {
    final accepted = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
                title: Text('Delete ${isTag ? 'tag' : 'category'}?'),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(context, false),
                      child: const Text('Cancel')),
                  FilledButton(
                      onPressed: () => Navigator.pop(context, true),
                      child: const Text('Delete'))
                ]));
    if (accepted != true) return;
    try {
      if (isTag) {
        await widget.store.deleteTag(id);
      } else {
        await widget.store.deleteCategory(id);
      }
      await _refresh();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.toString())));
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: const Text('Organization')),
      body: data == null
          ? Center(
              child: error == null
                  ? const CircularProgressIndicator()
                  : Text(error!))
          : ListView(padding: const EdgeInsets.all(16), children: [
              Row(children: [
                Expanded(
                    child: Text('Categories',
                        style: Theme.of(context).textTheme.titleLarge)),
                TextButton.icon(
                    icon: const Icon(Icons.add),
                    label: const Text('Add'),
                    onPressed: () => _edit(isTag: false))
              ]),
              for (final c in data!.categories)
                ListTile(
                    title: Text(data!.categoryPath(c.id)),
                    onTap: () => _edit(category: c, isTag: false),
                    trailing: IconButton(
                        tooltip: 'Delete category',
                        icon: const Icon(Icons.delete_outline),
                        onPressed: () => _delete(c.id, false))),
              const Divider(),
              Row(children: [
                Expanded(
                    child: Text('Tags',
                        style: Theme.of(context).textTheme.titleLarge)),
                TextButton.icon(
                    icon: const Icon(Icons.add),
                    label: const Text('Add'),
                    onPressed: () => _edit(isTag: true))
              ]),
              for (final t in data!.tags)
                ListTile(
                    title: Text(t.title),
                    subtitle: Text(data!.tags
                        .where((p) => t.parentIds.contains(p.id))
                        .map((p) => p.title)
                        .join(', ')),
                    onTap: () => _edit(tag: t, isTag: true),
                    trailing: IconButton(
                        tooltip: 'Delete tag',
                        icon: const Icon(Icons.delete_outline),
                        onPressed: () => _delete(t.id, true))),
            ]));
}
