import 'package:codex_pad/browser.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('preview check keeps load and interaction results separate', () {
    expect(formatPreviewCheck({'supported': false}), contains('只能确认加载完成'));
    expect(
      formatPreviewCheck({
        'supported': true,
        'result': {
          'passed': true,
          'cases': [
            {'name': '页面加载', 'ok': true},
            {'name': '按钮正确响应', 'ok': true},
          ],
        },
      }),
      contains('交互验收通过（2/2）'),
    );
    expect(
      formatPreviewCheck({
        'supported': true,
        'result': {
          'passed': false,
          'cases': [
            {'name': '按钮无响应', 'ok': true},
            {'name': '按钮正确响应', 'ok': false, 'detail': '状态未变化'},
          ],
        },
      }),
      contains('交互验收未通过（1/2）'),
    );
  });

  test('preview check reports script errors separately from case results', () {
    final result = formatPreviewCheck({
      'supported': true,
      'scriptError': 'Uncaught ReferenceError: missing is not defined',
      'result': {'passed': true, 'cases': <Object>[]},
    });
    expect(result, contains('交互验收通过'));
    expect(result, contains('检测到脚本错误'));
    expect(
      formatPreviewCheck({'supported': true, 'error': '验收脚本超时'}),
      contains('预览验收执行失败：验收脚本超时'),
    );
  });
}
