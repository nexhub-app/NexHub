/// 筛选模板展开：空占位符只省略自身与边界，保留段内固定参数（审计 N29-19）。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:nexhub/features/shuyuan/web_book/web_book_types.dart';

void main() {
  group('路径段', () {
    test('纯占位符段为空时整段省略', () {
      expect(
        applyFilterTemplate(
            'https://h/list/{list}/tags/{tags}', {'list': '1'}),
        'https://h/list/1/tags',
      );
    });

    test('段内固定文本保留，只去掉占位符与相邻分隔符', () {
      expect(
        applyFilterTemplate('https://h/list-{tag}/p', {'tag': ''}),
        'https://h/list/p',
      );
      expect(
        applyFilterTemplate('https://h/novel/{tag}.html', {'tag': ''}),
        'https://h/novel',
      );
    });

    test('非空占位符正常替换', () {
      expect(
        applyFilterTemplate('https://h/c/{cat}', {'cat': 'x'}),
        'https://h/c/x',
      );
    });
  });

  group('query', () {
    test('空值只去掉该参数对，固定参数保留', () {
      expect(
        applyFilterTemplate(
            'https://h/c/{cat}?tag={tag}&sort=new', {'cat': 'x'}),
        'https://h/c/x?sort=new',
      );
    });

    test('同段多个占位符只删空的那个', () {
      expect(
        applyFilterTemplate('https://h/s?k={key}&p={page}',
            {'page': '2'}),
        'https://h/s?p=2',
      );
    });

    test('query 全部为空时不留问号', () {
      expect(
        applyFilterTemplate('https://h/s?tag={tag}', {'tag': ''}),
        'https://h/s',
      );
    });

    test('fragment 保留', () {
      expect(
        applyFilterTemplate('https://h/s?tag={tag}#top', {'tag': ''}),
        'https://h/s#top',
      );
    });
  });

  test('空模板返回空串', () {
    expect(applyFilterTemplate('   ', {'a': '1'}), '');
  });
}
