import 'package:flutter_test/flutter_test.dart';
import 'package:savedeck_toolkit/services/cloud_save_service.dart';

void main() {
  group('GameSaveMatcher', () {
    test('匹配以游戏名命名的存档文件', () {
      final matcher = GameSaveMatcher.forGame('Chrono Trigger');
      expect(matcher, isNotNull);
      expect(matcher!.matches('Chrono Trigger.srm'), isTrue);
      expect(matcher.matches('states/Chrono Trigger.state1'), isTrue);
      expect(matcher.matches('saves/Chrono Trigger/SRAM.bin'), isTrue);
    });

    test('忽略地区与版本标注、大小写和常见符号', () {
      final matcher = GameSaveMatcher.forGame('Final Fantasy VII (USA) [Rev 1]');
      expect(matcher, isNotNull);
      expect(matcher!.matches('Final Fantasy VII.srm'), isTrue);
      expect(matcher.matches('final-fantasy-vii.sav'), isTrue);
    });

    test('不匹配其他游戏的存档', () {
      final matcher = GameSaveMatcher.forGame('Chrono Trigger')!;
      expect(matcher.matches('Final Fantasy VII.srm'), isFalse);
      expect(matcher.matches('Chrono Cross.srm'), isFalse);
      expect(matcher.matches('states/other.state1'), isFalse);
    });

    test('不做包含匹配，避免通用名误伤同系列存档', () {
      final matcher = GameSaveMatcher.forGame('Mario')!;
      expect(matcher.matches('Mario.srm'), isTrue);
      expect(matcher.matches('Super Mario World.srm'), isFalse);
    });

    test('允许存档名在游戏名后带槽位标记', () {
      final matcher = GameSaveMatcher.forGame('Chrono Trigger')!;
      expect(matcher.matches('states/Chrono Trigger.state3'), isTrue);
      expect(matcher.matches('Chrono Trigger slot 2.sav'), isTrue);
      // 续作不能被当成同一款游戏
      expect(matcher.matches('Chrono Trigger 2.srm'), isFalse);
    });

    test('保留中日韩文字，过短的名字无法匹配', () {
      final japanese = GameSaveMatcher.forGame('ゼルダの伝説');
      expect(japanese, isNotNull);
      expect(japanese!.matches('ゼルダの伝説.srm'), isTrue);

      expect(GameSaveMatcher.forGame('ab'), isNull);
      expect(GameSaveMatcher.forGame('   '), isNull);
    });
  });
}