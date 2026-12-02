/// 源列表排序方式回归（对等余量 §27.7.5）。
///
/// 书源的 weight / lastUpdateTime / respondTime 随导入持久化在
/// `selectors['xiaoshuo']`，但此前没有任何消费者：用户只能拖动自定义顺序。
/// 这里锁定三种字段排序的方向与同值稳定性。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/core/services/source_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

Map<String, dynamic> _src(
  String id, {
  int weight = 0,
  int updated = 0,
  int respond = 180000,
}) =>
    <String, dynamic>{
      'id': id,
      'name': id,
      'type': 'novelSource',
      'site': <String, dynamic>{
        'domain': 'www.example.com',
        'baseUrl': 'https://www.example.com/',
      },
      'parser': <String, dynamic>{'type': 'css'},
      'routes': <String, dynamic>{'latest': '/latest'},
      'selectors': <String, dynamic>{
        'xiaoshuo': <String, dynamic>{
          'weight': weight,
          'lastUpdateTime': updated,
          'respondTime': respond,
        },
      },
    };

SourceRepository _repo() => SourceRepository.fromJsonList(<Map<String, dynamic>>[
      _src('a', weight: 5, updated: 100, respond: 3000),
      _src('b', weight: 9, updated: 50, respond: 800),
      _src('c', weight: 1, updated: 900, respond: 1500),
    ]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

  test('默认自定义顺序：保持原始顺序', () {
    final repo = _repo();
    expect(repo.sortMode, SourceSortMode.custom);
    expect(repo.all.map((c) => c.id).toList(), <String>['a', 'b', 'c']);
  });

  test('按权重降序', () async {
    final repo = _repo();
    await repo.setSortMode(SourceSortMode.weight);
    expect(repo.all.map((c) => c.id).toList(), <String>['b', 'a', 'c']);
  });

  test('按更新时间降序', () async {
    final repo = _repo();
    await repo.setSortMode(SourceSortMode.lastUpdateTime);
    expect(repo.all.map((c) => c.id).toList(), <String>['c', 'a', 'b']);
  });

  test('按响应时间升序（快者在前）', () async {
    final repo = _repo();
    await repo.setSortMode(SourceSortMode.respondTime);
    expect(repo.all.map((c) => c.id).toList(), <String>['b', 'c', 'a']);
  });

  test('同值按自定义顺序保持稳定', () async {
    final repo = SourceRepository.fromJsonList(<Map<String, dynamic>>[
      _src('x', weight: 3),
      _src('y', weight: 3),
      _src('z', weight: 3),
    ]);
    await repo.setSortMode(SourceSortMode.weight);
    expect(repo.all.map((c) => c.id).toList(), <String>['x', 'y', 'z']);
  });

  test('排序方式持久化后可读回', () async {
    final repo = _repo();
    await repo.setSortMode(SourceSortMode.respondTime);
    final reloaded = SourceRepository.fromJsonList(<Map<String, dynamic>>[
      _src('a'),
    ]);
    await reloaded.loadImported();
    expect(reloaded.sortMode, SourceSortMode.respondTime);
  });
}
