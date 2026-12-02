import 'package:flutter_test/flutter_test.dart';
import 'package:retroengine/models/cloud_save.dart';
import 'package:retroengine/services/emulator_save_service.dart';

CloudSaveFolder _folder(String path, {String id = 'x'}) => CloudSaveFolder(
      id: id,
      emulatorId: EmulatorKind.retroArch.id,
      label: 'RetroArch 存档',
      localPath: path,
      remoteName: 'RetroArch-saves',
      includeAll: true,
    );

void main() {
  group('存档目录路径归一化', () {
    test('/sdcard 与 /storage/emulated/0 归一为同一路径', () {
      expect(
        EmulatorSaveService.canonicalPath('/sdcard/RetroArch/saves'),
        EmulatorSaveService.canonicalPath('/storage/emulated/0/RetroArch/saves'),
      );
      expect(
        EmulatorSaveService.canonicalPath('/mnt/sdcard/PSP/SAVEDATA'),
        '/storage/emulated/0/PSP/SAVEDATA',
      );
    });

    test('去掉多余的 / 与 . 片段', () {
      expect(
        EmulatorSaveService.canonicalPath('/storage//emulated/0/./RetroArch/'),
        '/storage/emulated/0/RetroArch',
      );
    });
  });

  group('存档目录去重', () {
    test('同一物理目录只保留一项', () {
      final folders = <CloudSaveFolder>[
        _folder('/storage/emulated/0/RetroArch/saves', id: 'a'),
        _folder('/sdcard/RetroArch/saves', id: 'b'),
        _folder('/storage/emulated/0/PSP/SAVEDATA', id: 'c'),
      ];
      final result = EmulatorSaveService.dedupeFolders(folders);
      expect(result.map((f) => f.id), <String>['a', 'c']);
    });

    test('不同目录保持不变', () {
      final folders = <CloudSaveFolder>[
        _folder('/storage/emulated/0/RetroArch/saves', id: 'a'),
        _folder('/storage/emulated/0/RetroArch/states', id: 'b'),
      ];
      expect(EmulatorSaveService.dedupeFolders(folders).length, 2);
    });
  });
}