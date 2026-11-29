/// 书籍详情规则：书源 `ruleBookInfo` 段，定义书籍信息页的解析规则。
library;

import 'json_lenient.dart';

class BookInfoRule {
  String? init;
  String? name;
  String? author;
  String? intro;
  String? kind;
  String? lastChapter;
  String? updateTime;
  String? coverUrl;
  String? tocUrl;
  String? wordCount;
  String? canReName;
  String? downloadUrls;
  String? bookStatus;
  String? recommendations;
  String? relatedBooks;

  BookInfoRule({
    this.init,
    this.name,
    this.author,
    this.intro,
    this.kind,
    this.lastChapter,
    this.updateTime,
    this.coverUrl,
    this.tocUrl,
    this.wordCount,
    this.canReName,
    this.downloadUrls,
    this.bookStatus,
    this.recommendations,
    this.relatedBooks,
  });

  factory BookInfoRule.fromJson(Map<String, dynamic> json) {
    return BookInfoRule(
      init: lenientString(json['init']),
      name: lenientString(json['name']),
      author: lenientString(json['author']),
      intro: lenientString(json['intro']),
      kind: lenientString(json['kind']),
      lastChapter: lenientString(json['lastChapter']),
      updateTime: lenientString(json['updateTime']),
      coverUrl: lenientString(json['coverUrl']),
      tocUrl: lenientString(json['tocUrl']),
      wordCount: lenientString(json['wordCount']),
      canReName: lenientString(json['canReName']),
      downloadUrls: lenientString(json['downloadUrls']),
      bookStatus: lenientString(json['bookStatus']),
      recommendations: lenientString(json['recommendations']),
      relatedBooks: lenientString(json['relatedBooks']),
    );
  }

  Map<String, dynamic> toJson() => {
        if (init != null) 'init': init,
        if (name != null) 'name': name,
        if (author != null) 'author': author,
        if (intro != null) 'intro': intro,
        if (kind != null) 'kind': kind,
        if (lastChapter != null) 'lastChapter': lastChapter,
        if (updateTime != null) 'updateTime': updateTime,
        if (coverUrl != null) 'coverUrl': coverUrl,
        if (tocUrl != null) 'tocUrl': tocUrl,
        if (wordCount != null) 'wordCount': wordCount,
        if (canReName != null) 'canReName': canReName,
        if (downloadUrls != null) 'downloadUrls': downloadUrls,
        if (bookStatus != null) 'bookStatus': bookStatus,
        if (recommendations != null) 'recommendations': recommendations,
        if (relatedBooks != null) 'relatedBooks': relatedBooks,
      };
}
