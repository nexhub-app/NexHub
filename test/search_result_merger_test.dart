/// 搜索结果合并器回归（准确率优先排序）。
///
/// 锁定五件事：按 id 跨页/跨源去重并合并来源；本地内容恒置顶；
/// 分档排序（作品名 > 作者/导演/主演 > 标签，档内按命中精度 完全 > 开头 > 包含）；
/// 字段筛选加权；1000 条上限按「分值最低 → 来源最少 → 最晚并入」淘汰。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/core/models/media_item.dart';
import 'package:nexhub/core/scraper/search_result_merger.dart';

MediaItem _item(
  String id,
  String title, {
  String? author,
  String? director,
  String? actors,
  List<String>? tags,
}) =>
    MediaItem(
      id: id,
      title: title,
      author: author,
      director: director,
      actors: actors,
      tags: tags,
    );

void main() {
  group('去重与来源合并', () {
    test('同 id 多来源只保留一条并记录来源', () {
      final merger = SearchResultMerger(keyword: '遮天');
      merger.addAll([_item('u1', '遮天')], originId: 'srcA', originName: 'A');
      merger.addAll([_item('u1', '遮天')], originId: 'srcB', originName: 'B');
      expect(merger.count, 1);
      expect(merger.originsOf('u1'), <String>['srcA', 'srcB']);
      expect(merger.ordered().single.id, 'u1');
    });

    test('跨页重复不重复入列，新条目正常追加', () {
      final merger = SearchResultMerger(keyword: '遮天');
      merger.addAll([_item('u1', '遮天'), _item('u2', '遮天II')],
          originId: 'srcA');
      final fresh = merger.addAll(
          [_item('u2', '遮天II'), _item('u3', '遮天III')], originId: 'srcA');
      expect(fresh.map((e) => e.id), <String>['u3']);
      expect(merger.count, 3);
    });
  });

  group('分档优先级（作品 > 作者 > 标签）', () {
    test('本地 > 作品完全 > 作品包含 > 作者完全 > 标签 > 无关', () {
      final merger = SearchResultMerger(keyword: '遮天');
      merger.addAll([_item('other', '完美世界')], originId: 's');
      merger.addAll([_item('tag', '某作品', tags: <String>['遮天同人'])],
          originId: 's');
      merger.addAll([_item('author', '某书', author: '遮天')], originId: 's');
      merger.addAll([_item('contains', '新遮天外传')], originId: 's');
      merger.addAll([_item('equal', '遮天')], originId: 's');
      merger.addAll([_item('local', '本地遮天')],
          originId: '__local__', local: true);
      expect(
        merger.ordered().map((e) => e.id),
        <String>['local', 'equal', 'contains', 'author', 'tag', 'other'],
      );
    });

    test('作品名开头匹配优于作品名中间包含', () {
      final merger = SearchResultMerger(keyword: '遮天');
      merger.addAll([_item('middle', '新遮天外传')], originId: 's');
      merger.addAll([_item('prefix', '遮天外传')], originId: 's');
      expect(merger.ordered().map((e) => e.id), <String>['prefix', 'middle']);
    });

    test('作者命中的三档：完全 > 开头 > 包含，且都在作品名之后', () {
      final merger = SearchResultMerger(keyword: '辰东');
      merger.addAll([_item('creatorContains', '某书', author: '小辰东迷')],
          originId: 's');
      merger.addAll([_item('creatorStarts', '某书二', author: '辰东粉')],
          originId: 's');
      merger.addAll([_item('creatorEqual', '某书三', author: '辰东')],
          originId: 's');
      merger.addAll([_item('titleStarts', '辰东作品集')], originId: 's');
      expect(
        merger.ordered().map((e) => e.id),
        <String>['titleStarts', 'creatorEqual', 'creatorStarts', 'creatorContains'],
      );
    });

    test('标签多值按分隔符拆开后逐项匹配', () {
      final merger = SearchResultMerger(keyword: '武侠');
      merger.addAll([_item('tag', '某作品', tags: <String>['玄幻,武侠,热血'])],
          originId: 's');
      expect(merger.relevanceOf('tag'), greaterThan(0));
      expect(merger.ordered().single.id, 'tag');
    });

    test('影视模块的导演/主演与作者同档', () {
      final merger = SearchResultMerger(keyword: '诺兰');
      merger.addAll([_item('director', '某片', director: '诺兰')], originId: 's');
      merger.addAll([_item('actors', '另一片', actors: '诺兰, 别人')],
          originId: 's');
      merger.addAll([_item('other', '无关片')], originId: 's');
      expect(
        merger.ordered().map((e) => e.id),
        <String>['director', 'actors', 'other'],
      );
    });

    test('同分按来源数降序，同数量保持插入顺序', () {
      final merger = SearchResultMerger(keyword: '遮天');
      merger.addAll([_item('one', '遮天')], originId: 'a');
      merger.addAll([_item('two', '遮天')], originId: 'b');
      merger.addAll([_item('two', '遮天')], originId: 'c');
      merger.addAll([_item('three', '遮天')], originId: 'd');
      expect(
        merger.ordered().map((e) => e.id),
        <String>['two', 'one', 'three'],
      );
    });
  });

  group('字段筛选加权', () {
    test('选中「作者」时作者命中整体提前', () {
      final byKeyword = SearchResultMerger(keyword: '辰东');
      byKeyword.addAll([_item('title', '辰东作品集')], originId: 's');
      byKeyword.addAll([_item('author', '某书', author: '辰东')], originId: 's');
      expect(byKeyword.ordered().map((e) => e.id), <String>['title', 'author']);

      final byAuthor = SearchResultMerger(keyword: '辰东', field: 'author');
      byAuthor.addAll([_item('title', '辰东作品集')], originId: 's');
      byAuthor.addAll([_item('author', '某书', author: '辰东')], originId: 's');
      expect(byAuthor.ordered().map((e) => e.id), <String>['author', 'title']);
    });

    test('选中「作品」时作品名命中整体提前', () {
      final merger = SearchResultMerger(keyword: '辰东', field: 'title');
      merger.addAll([_item('author', '某书', author: '辰东')], originId: 's');
      merger.addAll([_item('title', '辰东作品集')], originId: 's');
      expect(merger.ordered().map((e) => e.id), <String>['title', 'author']);
    });

    test('选中字段但该字段无命中时保持默认排序', () {
      final merger = SearchResultMerger(keyword: '遮天', field: 'tags');
      merger.addAll([_item('contains', '新遮天外传')], originId: 's');
      merger.addAll([_item('equal', '遮天')], originId: 's');
      expect(merger.ordered().map((e) => e.id), <String>['equal', 'contains']);
    });
  });

  group('1000 条上限', () {
    test('超限先淘汰分值最低者，并置 limitReached', () {
      final merger = SearchResultMerger(keyword: '遮天', maxResults: 3);
      merger.addAll([_item('o1', '无关一')], originId: 's');
      merger.addAll([_item('o2', '无关二')], originId: 's');
      merger.addAll([_item('o3', '无关三')], originId: 's');
      expect(merger.count, 3);
      merger.addAll([_item('o4', '无关四')], originId: 's');
      expect(merger.count, 3);
      expect(merger.limitReached, isTrue);
      // 同分值且来源数相同：淘汰最晚并入的 o4。
      expect(merger.contains('o4'), isFalse);
      expect(merger.contains('o1'), isTrue);
    });

    test('分值高的条目优先保留，淘汰未命中条目', () {
      final merger = SearchResultMerger(keyword: '遮天', maxResults: 2);
      merger.addAll([_item('eq', '遮天')], originId: 's');
      merger.addAll([_item('o1', '无关一')], originId: 's');
      merger.addAll([_item('o2', '无关二')], originId: 's');
      expect(merger.count, 2);
      expect(merger.contains('eq'), isTrue);
      expect(merger.contains('o1'), isTrue);
      expect(merger.contains('o2'), isFalse);
    });

    test('本地条目不被淘汰', () {
      final merger = SearchResultMerger(keyword: '遮天', maxResults: 2);
      merger.addAll([_item('local', '本地遮天')],
          originId: '__local__', local: true);
      merger.addAll([_item('o1', '无关一')], originId: 's');
      merger.addAll([_item('o2', '无关二')], originId: 's');
      expect(merger.contains('local'), isTrue);
      expect(merger.count, 2);
    });
  });

  test('空关键词时所有条目同分，保持插入顺序', () {
    final merger = SearchResultMerger(keyword: '   ');
    merger.addAll([_item('a', '遮天')], originId: 's');
    merger.addAll([_item('b', '完美世界')], originId: 's');
    expect(merger.ordered().map((e) => e.id), <String>['a', 'b']);
  });
}
