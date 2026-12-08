// 工具卡「真实退出码」的回归网（0.87，2026-12-08）
//
// 为什么要这张网：`extractExitCode` 是从**一段自由文本**里认一个数字，
// 这是最容易"看起来对、实际认错"的那类代码 —— 认错比不认更糟，
// 因为用户会照着错误的退出码去查（127 和 1 的排查方向完全不同）。
// 所以这里既有"该认出来的"，也有**一堆必须认不出**的反面例子。

import 'package:flutter_test/flutter_test.dart';
import 'package:dsh_mobile/ui/widgets/message_stream.dart';

void main() {
  group('extractExitCode：该认出来的写法', () {
    test('exit code 2', () {
      expect(extractExitCode('bash: foo: command not found\nexit code 2'), 2);
    });

    test('exit_code: 1', () {
      expect(extractExitCode('Error: ENOENT\nexit_code: 1'), 1);
    });

    test('退出码 127（中文口径）', () {
      expect(extractExitCode('node: command not found\n退出码 127'), 127);
    });

    test('exit code = 0（成功也算一个真实结论）', () {
      expect(extractExitCode('done\nexit code = 0'), 0);
    });

    test('大小写与多余空格都能认', () {
      expect(extractExitCode('EXIT   CODE   130'), 130);
    });

    test('出现多次时取最后一个（收尾的那个才是结论）', () {
      expect(
        extractExitCode('retry 1: exit code 1\nretry 2: exit code 137'),
        137,
      );
    });
  });

  group('extractExitCode：必须认不出（宁可少说，也不要猜）', () {
    test('空输出与 null', () {
      expect(extractExitCode(null), isNull);
      expect(extractExitCode(''), isNull);
    });

    test('普通文本里出现的数字不算退出码', () {
      expect(extractExitCode('listening on port 8080'), isNull);
      expect(extractExitCode('built in 1234 ms'), isNull);
    });

    test('数字后面紧跟字母/数字时不认（避免 exit code 25ms 认成 25）', () {
      expect(extractExitCode('exit code 25ms'), isNull);
      expect(extractExitCode('exit code 2x'), isNull);
    });

    test('超出 POSIX 范围（0–255）的不认', () {
      expect(extractExitCode('exit code 1024'), isNull);
    });

    test('只有 4 位以上的数字不认', () {
      expect(extractExitCode('exit code 9999'), isNull);
    });

    test('只扫尾部 800 字符：正文深处的旧退出码不算', () {
      final filler = 'x' * 900;
      // 退出码在**很早**的位置，后面还有 900 字 → 不属于"收尾信息"，不认。
      expect(extractExitCode('exit code 3\n$filler'), isNull);
    });

    test('尾部 800 字符内的能认出来（同一份数据，位置换了就要认）', () {
      final filler = 'x' * 900;
      expect(extractExitCode('$filler\nexit code 3'), 3);
    });
  });
}
