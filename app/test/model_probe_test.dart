/// 模型探活的**决策**测试（0.86：探活改成"先读模型清单"）。
///
/// ## 为什么这一条值得单独钉住
///
/// 探活有两条路，走的顺序决定了两件互相矛盾的事：
///   * 走**读清单**：零消耗、不会被"端点对生成参数挑剔"误报（AMD 那次 400 就是它），
///     但证明不了模型能不能生成；
///   * 走**最小对话**：能证明"端点 + Key + 模型名"三者真能用，但要花一次额度，
///     而且会被 400 误伤。
///
/// 0.86 的顺序是"清单打头、清单给不出结论才花那一次"。这里的断言就是那个顺序的
/// 边界：什么时候**必须**花钱（模型名不在清单里 = 可能写错了），什么时候**不该**花。
///
/// 决策函数是纯函数 —— 网络那半段有真服务器才能测，这半段必须能一行断言钉住。
library;

import 'package:dsh_mobile/data/model_fetcher.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('清单探活之后该不该再发一次对话', () {
    test('清单里有这个模型 → 直接通过（零消耗）', () {
      expect(
        decideAfterListProbe(
          listOk: true,
          ids: <String>['deepseek-chat', 'deepseek-reasoner'],
          modelId: 'deepseek-reasoner',
        ),
        ProbeDecision.passByList,
      );
    });

    test('清单里没有这个模型 → 落到最小对话（模型名写错必须被抓住）', () {
      // 这条是**安全阀**：模型名写错是最常见的失败原因，只读清单会把"清单里没有"
      // 误当成"通过"。所以这种情况必须回到会真发一次的那条路。
      expect(
        decideAfterListProbe(
          listOk: true,
          ids: <String>['deepseek-chat'],
          modelId: 'deepseek-chat-turbo-typo',
        ),
        ProbeDecision.fallbackToChat,
      );
    });

    test('清单为空 → 直接通过（只能证明端点通、鉴权过，但已够消掉 400 误报）', () {
      expect(
        decideAfterListProbe(
          listOk: true,
          ids: const <String>[],
          modelId: 'any-model',
        ),
        ProbeDecision.passByList,
      );
    });

    test('这家不支持 /models（探活本身失败）→ 落到最小对话', () {
      expect(
        decideAfterListProbe(
          listOk: false,
          ids: const <String>[],
          modelId: 'm',
        ),
        ProbeDecision.fallbackToChat,
      );
    });

    test('模型 id 前后带空格也能命中（用户从别处复制过来常带空格）', () {
      expect(
        decideAfterListProbe(
          listOk: true,
          ids: <String>['deepseek-chat'],
          modelId: '  deepseek-chat  ',
        ),
        ProbeDecision.passByList,
      );
    });
  });

  test('三项缺一 → 直接失败，且**不发请求**（不会卡在网络上）', () async {
    final r = await testModelConnection(baseUrl: '', apiKey: 'k', modelId: 'm');
    expect(r.ok, isFalse);
    expect(r.error, isNotNull);
  });
}
