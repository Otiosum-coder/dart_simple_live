import 'package:get/get.dart';
import 'package:simple_live_app/app/controller/base_controller.dart';
import 'package:simple_live_app/app/sites.dart';
import 'package:simple_live_core/simple_live_core.dart';

final Expando<Future<List<LiveCategory>>> _categoryRequests =
    Expando<Future<List<LiveCategory>>>('category requests');
final Expando<_CachedCategories> _categoryCache =
    Expando<_CachedCategories>('category cache');
const _categoryCacheDuration = Duration(seconds: 30);

class _CachedCategories {
  const _CachedCategories(this.categories, this.fetchedAt);

  final List<LiveCategory> categories;
  final DateTime fetchedAt;
}

List<LiveCategory> _copyCategories(List<LiveCategory> categories) =>
    List<LiveCategory>.unmodifiable(
      categories.map(
        (category) => LiveCategory(
          id: category.id,
          name: category.name,
          children: List<LiveSubCategory>.unmodifiable(
            category.children.map(
              (child) => LiveSubCategory(
                id: child.id,
                name: child.name,
                parentId: child.parentId,
                pic: child.pic,
              ),
            ),
          ),
        ),
      ),
    );

Future<List<LiveCategory>> _getCategories(
  LiveSite site, {
  required DateTime Function() now,
  required bool forceRefresh,
}) {
  final cached = _categoryCache[site];
  if (!forceRefresh && cached != null) {
    final age = now().difference(cached.fetchedAt);
    if (!age.isNegative && age < _categoryCacheDuration) {
      return Future.value(cached.categories);
    }
  }
  if (forceRefresh) _categoryCache[site] = null;

  final pending = _categoryRequests[site];
  if (pending != null) return pending;

  late final Future<List<LiveCategory>> request;
  void clearRequest() {
    if (identical(_categoryRequests[site], request)) {
      _categoryRequests[site] = null;
    }
  }

  request = Future<List<LiveCategory>>.sync(site.getCategores).then(
    (categories) {
      clearRequest();
      final snapshot = _copyCategories(categories);
      _categoryCache[site] = _CachedCategories(snapshot, now());
      return snapshot;
    },
    onError: (Object error, StackTrace stackTrace) {
      clearRequest();
      Error.throwWithStackTrace(error, stackTrace);
    },
  );
  _categoryRequests[site] = request;
  return request;
}

class CategoryListController extends BasePageController<AppLiveCategory> {
  final Site site;
  final DateTime Function() _now;
  bool _forceNetworkRefresh = false;

  CategoryListController(this.site, {DateTime Function()? now})
      : _now = now ?? DateTime.now;

  Future<void> loadInitialData() => _refresh(forceNetwork: false);

  @override
  Future<void> refreshData() => _refresh(forceNetwork: true);

  Future<void> _refresh({required bool forceNetwork}) async {
    _forceNetworkRefresh = forceNetwork;
    try {
      await super.refreshData();
    } finally {
      _forceNetworkRefresh = false;
    }
  }

  @override
  Future<List<AppLiveCategory>> getData(int page, int pageSize) async {
    if (page > 1) return [];

    var result = await _getCategories(
      site.liveSite,
      now: _now,
      forceRefresh: _forceNetworkRefresh,
    );

    return result.map((e) => AppLiveCategory.fromLiveCategory(e)).toList();
  }
}

class AppLiveCategory extends LiveCategory {
  var showAll = false.obs;
  AppLiveCategory({
    required super.id,
    required super.name,
    required super.children,
  }) {
    showAll.value = children.length < 19;
  }

  List<LiveSubCategory> get take15 => children.take(15).toList();

  factory AppLiveCategory.fromLiveCategory(LiveCategory item) {
    return AppLiveCategory(
      children: item.children
          .map(
            (child) => LiveSubCategory(
              id: child.id,
              name: child.name,
              parentId: child.parentId,
              pic: child.pic,
            ),
          )
          .toList(),
      id: item.id,
      name: item.name,
    );
  }
}
