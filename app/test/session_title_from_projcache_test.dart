// 会话标题来自投影缓存（2026-12-12）
//
// 用户报：「会话列表里边显示的全部是未命名会话，让人不知道会话是干嘛的」。
// 根因：投影缓存里明明有一行 `title`（val 就是 DSH 起的标题），
// 而 readSessionFacts 只读了 `titleInput.count`（标题被取过几次），
// **从没读过标题本身**，所以磁盘会话的 title 永远是 null。
//
// 这张网钉住：标题能读出来；没有标题时返回 null（界面照旧显示未命名，不编）。

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:dsh_mobile/local/session_projcache.dart';

void main() {
  late Directory home;

  setUp(() {
    home = Directory.systemTemp.createTempSync('projcache_title');
    Directory('${home.path}/storages/session_projcache/sessions')
        .createSync(recursive: true);
  });

  tearDown(() => home.deleteSync(recursive: true));

  void writeCache(String id, Map<String, Object?> rows) {
    File('${home.path}/storages/session_projcache/sessions/$id.json')
        .writeAsStringSync(jsonEncode(<String, Object?>{
      'record': <String, Object?>{'rows': rows},
    }));
  }

  test('title 行的 val 就是标题（本机实测形状）', () {
    writeCache('sess-1-1234567890', <String, Object?>{
      'title': <String, Object?>{'ver': 1, 'seq': 170785, 'val': 'DSH打包桌面安装版'},
      'titleInput': <String, Object?>{
        'val': <String, Object?>{'count': 1}
      },
    });
    final facts = readSessionFacts(
        dshHome: home.path, sessionId: 'sess-1-1234567890');
    expect(facts.title, 'DSH打包桌面安装版');
    expect(facts.state, SessionContentState.hasMessages);
  });

  test('标题是纯空白的也算没有（不把空格当标题显示）', () {
    writeCache('sess-2-1234567890', <String, Object?>{
      'title': <String, Object?>{'val': '   '},
      'turnBoundary': <String, Object?>{'val': <String, Object?>{'lastTurn': 3}},
    });
    final facts = readSessionFacts(
        dshHome: home.path, sessionId: 'sess-2-1234567890');
    expect(facts.title, isNull);
  });

  test('没有 title 行 → null（界面显示「未命名会话」，不编造）', () {
    writeCache('sess-3-1234567890', <String, Object?>{
      'turnBoundary': <String, Object?>{'val': <String, Object?>{'lastTurn': 1}},
    });
    final facts = readSessionFacts(
        dshHome: home.path, sessionId: 'sess-3-1234567890');
    expect(facts.title, isNull);
  });
}
