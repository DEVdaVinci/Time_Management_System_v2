enum OrganizationKind { task, action, activity, goal }

class ObjectRef {
  const ObjectRef(this.kind, this.id);
  final OrganizationKind kind;
  final String id;
  @override
  bool operator ==(Object other) =>
      other is ObjectRef && other.kind == kind && other.id == id;
  @override
  int get hashCode => Object.hash(kind, id);
}

class CategoryNode {
  const CategoryNode({required this.id, required this.title, this.parentId});
  final String id, title;
  final String? parentId;
}

class TagNode {
  const TagNode(
      {required this.id, required this.title, this.parentIds = const []});
  final String id, title;
  final List<String> parentIds;
}

class OrganizationAssignment {
  const OrganizationAssignment(
      {required this.ref, this.categoryId, this.tagIds = const []});
  final ObjectRef ref;
  final String? categoryId;
  final List<String> tagIds;
}

class OrganizationSnapshot {
  const OrganizationSnapshot(
      {this.categories = const [],
      this.tags = const [],
      this.assignments = const []});
  final List<CategoryNode> categories;
  final List<TagNode> tags;
  final List<OrganizationAssignment> assignments;
  OrganizationAssignment assignmentFor(ObjectRef ref) =>
      assignments.where((a) => a.ref == ref).firstOrNull ??
      OrganizationAssignment(ref: ref);
  CategoryNode? assignedCategory(ObjectRef ref) => categories
      .where((c) => c.id == assignmentFor(ref).categoryId)
      .firstOrNull;
  List<TagNode> assignedTags(ObjectRef ref) =>
      tags.where((t) => assignmentFor(ref).tagIds.contains(t.id)).toList();

  Set<String> _ancestors(
      Iterable<String> ids, Map<String, List<String>> parents) {
    final seen = <String>{};
    final pending = ids.toList();
    while (pending.isNotEmpty) {
      final item = pending.removeLast();
      if (seen.add(item)) pending.addAll(parents[item] ?? const []);
    }
    return seen;
  }

  Map<String, List<String>> get _categoryParents => {
        for (final c in categories) c.id: [if (c.parentId != null) c.parentId!]
      };
  Map<String, List<String>> get _tagParents =>
      {for (final t in tags) t.id: t.parentIds};
  bool categoryMatches(ObjectRef ref, String id) {
    final category = assignmentFor(ref).categoryId;
    return category != null &&
        _ancestors([category], _categoryParents).contains(id);
  }

  bool tagMatches(ObjectRef ref, String id) =>
      _ancestors(assignmentFor(ref).tagIds, _tagParents).contains(id);
  String categoryPath(String id) {
    final path = <String>[];
    final seen = <String>{};
    String? current = id;
    while (current != null && seen.add(current)) {
      final item = categories.where((c) => c.id == current).firstOrNull;
      if (item == null) break;
      path.insert(0, item.title);
      current = item.parentId;
    }
    return path.join(' / ');
  }

  void validate() {
    void graph(Map<String, List<String>> parents, String kind) {
      for (final entry in parents.entries) {
        for (final parent in entry.value) {
          if (!parents.containsKey(parent)) {
            throw ArgumentError('Unknown $kind parent.');
          }
          if (_ancestors([parent], parents).contains(entry.key)) {
            throw ArgumentError('$kind hierarchy cannot contain a cycle.');
          }
        }
      }
    }

    if (categories.any((c) => c.title.trim().isEmpty) ||
        tags.any((t) => t.title.trim().isEmpty)) {
      throw ArgumentError('Enter a name.');
    }
    graph(_categoryParents, 'Category');
    graph(_tagParents, 'Tag');
    for (final a in assignments) {
      if (a.categoryId != null && !_categoryParents.containsKey(a.categoryId)) {
        throw ArgumentError('Unknown category.');
      }
      if (a.tagIds.any((id) => !_tagParents.containsKey(id))) {
        throw ArgumentError('Unknown tag.');
      }
    }
  }
}
