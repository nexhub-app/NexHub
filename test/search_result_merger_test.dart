/// 搜索结果合并器回归（对等余量 LI11）。
///
/// 锁定四件事：按 id 跨页/跨源去重并合并来源；本地内容恒置顶；
/// 分桶优先级（完全匹配 > 标签 > 包含 > 其他）且桶内顺序稳定；
/// 1000 条上限按基准淘汰顺序生效。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/core/models/media_item.dart';
import 'package:nexhub/core/scraper/search_result_merger.dart';

MediaItem _item(
  String id,
  String title, {
  String? author,
  List<String>? tags,
}) =>
    MediaItem(id: id, title: title, author: author, tags: tags);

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

  group('分桶优先级', () {
    test('本地 > 完全匹配 > 标签 > 包含 > 其他', () {
      final merger = SearchResultMerger(keyword: '遮天');
      merger.addAll([_item('other', '完美世界')], originId: 's');
      merger.addAll([_item('contains', '新遮天外传')], originId: 's');
      merger.addAll([
        _item('tag', '某作品', tags: <String>['遮天同人']),
      ], originId: 's');
      merger.addAll([_item('equal', '遮天')], originId: 's');
      merger.addAll([_item('local', '本地遮天')],
          originId: '__local__', local: true);
      expect(
        merger.ordered().map((e) => e.id),
        <String>['local', 'equal', 'tag', 'contains', 'other'],
      );
    });

    test('作者完全匹配也算完全匹配', () {
      final merger = SearchResultMerger(keyword: '辰东');
      merger.addAll([_item('a', '某书', author: '辰东')], originId: 's');
      merger.addAll([_item('b', '辰东作品集')], originId: 's');
      expect(merger.ordered().map((e) => e.id), <String>['a', 'b']);
    });

    test('桶内按来源数降序，同数量保持插入顺序', () {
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

  group('1000 条上限', () {
    test('超限淘汰「其他」桶末位，并置 limitReached', () {
      final merger = SearchResultMerger(keyword: '遮天', maxResults: 3);
      merger.addAll([_item('o1', '无关一')], originId: 's');
      merger.addAll([_item('o2', '无关二')], originId: 's');
      merger.addAll([_item('o3', '无关三')], originId: 's');
      expect(merger.count, 3);
      merger.addAll([_item('o4', '无关四')], originId: 's');
      expect(merger.count, 3);
      expect(merger.limitReached, isTrue);
      // 淘汰的是最晚进入「其他」桶的 o4：它刚插入就被裁掉。
      expect(merger.contains('o4'), isFalse);
      expect(merger.contains('o1'), isTrue);
    });

    test('优先淘汰其他桶，保留完全匹配', () {
      final merger = SearchResultMerger(keyword: '遮天', maxResults: 2);
      merger.addAll([_item('eq', '遮天')], originId: 's');
      merger.addAll([_item('o1', '无关一')], originId: 's');
      merger.addAll([_item('o2', '无关二')], originId: 's');
      expect(merger.count, 2);
      expect(merger.contains('eq'), isTrue);
      // 「其他」桶按插入序末位淘汰：o1 先入保留，o2 刚入即被裁。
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

  test('空关键词时除本地外都归「其他」，保持插入顺序', () {
    final merger = SearchResultMerger(keyword: '   ');
    merger.addAll([_item('a', '遮天')], originId: 's');
    merger.addAll([_item('b', '完美世界')], originId: 's');
    expect(merger.ordered().map((e) => e.id), <String>['a', 'b']);
  });
}
