import 'dart:io';

import 'package:dsh_app/macos/mac_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

/// macOS 本机引擎的启动参数 / overlay：不用真装运行时就该能验证。
void main() {
  const manifest = <String, Object?>{
    'launch': <String, Object?>{
      'argv': <String>[
        '{RUNTIME}/node/bin/node',
        '{RUNTIME}/dsh/node_modules/@deepseek-ai/dsh/lib/bin.js',
        '{DSH_PROFILE_ARGS}',
        '--host',
        '127.0.0.1',
        '--port',
        '{PORT}',
        '--no-open',
      ],
    },
  };

  List<String> expand({bool safe = false}) =>
      expandMacLaunchArgs(manifest, runtimeDir: '/R', home: '/H', port: 4123, safe: safe);

  test('正常启动：web + 正常 overlay', () {
    expect(expand(), <String>[
      '/R/node/bin/node',
      '/R/dsh/node_modules/@deepseek-ai/dsh/lib/bin.js',
      'web',
      '--patch',
      '/R/etc/dsh-app/dsh-web.patch.yml',
      '--host',
      '127.0.0.1',
      '--port',
      '4123',
      '--no-open',
    ]);
  });

  test('安全模式：救援 profile + 安全 overlay，端口照常', () {
    expect(expand(safe: true), <String>[
      '/R/node/bin/node',
      '/R/dsh/node_modules/@deepseek-ai/dsh/lib/bin.js',
      '--profile',
      'dsh-app-safe',
      '--from-default-profile',
      'web',
      '--patch',
      '/R/etc/dsh-app/safe-mode.patch.yml',
      '--host',
      '127.0.0.1',
      '--port',
      '4123',
      '--no-open',
    ]);
  });

  test('overlay 里是运行时的绝对路径，DSH 才能按路径加载 bridge', () {
    expect(macLaunchOverlay('/R'), contains('name: /R/bridge/lib/index.js'));
    expect(macLaunchOverlay('/R'), contains('- id: plugin-manager'));
    final peekaboo = macLaunchOverlay('/R', peekaboo: '/P/peekaboo');
    expect(peekaboo, contains('mcp-peekaboo'));
    expect(peekaboo, contains("command: '/P/peekaboo'"));
    expect(peekaboo, contains('PEEKABOO_ALLOW_TOOLS'));
    // 4.9.8 accepts both `mcp` and `mcp serve`; the compatibility build needs `serve`.
    expect(peekaboo, contains('args: [mcp, serve]'));
  });

  test('overlay 按 macOS 版本选择 Peekaboo 工具集', () {
    final modern = macLaunchOverlay('/R', peekaboo: '/P/peekaboo');
    expect(modern, contains('verify_state'));
    expect(modern, isNot(contains('hotkey')));

    final legacy = macLaunchOverlay('/R', peekaboo: '/P/peekaboo', peekabooLegacy: true);
    expect(legacy, contains("command: '/P/peekaboo'"));
    expect(legacy, contains('args: [mcp, serve]'));
    expect(legacy, contains('hotkey'));
    expect(legacy, isNot(contains('verify_state')));
    expect(legacy, isNot(contains('set_value')));
  });

  test('macOS 版本门：14 起支持，14 走兼容包', () {
    expect(macMajorVersion('Version 14.7.1 (Build 23H222)'), 14);
    expect(macMajorVersion('Version 15.0 (Build 24A335)'), 15);
    expect(macMajorVersion('Version 26.1'), 26);
    expect(macMajorVersion('not a version'), 0);
    expect(peekabooSupportedForMajor(13), isFalse);
    expect(peekabooSupportedForMajor(14), isTrue);
    expect(peekabooSupportedForMajor(15), isTrue);
    expect(peekabooLegacyForMajor(14), isTrue);
    expect(peekabooLegacyForMajor(15), isFalse);
  });

  test('Peekaboo helper is only injected when enabled and executable', () async {
    final root = await Directory.systemTemp.createTemp('dsh-peekaboo-gate-');
    addTearDown(() => root.delete(recursive: true));
    final runtime = Directory('${root.path}/runtime')..createSync();
    final helper = File('${root.path}/peekaboo/peekaboo');
    await helper.create(recursive: true);
    await Process.run('chmod', ['+x', helper.path]);
    final config = File('${root.path}/mac-peekaboo.json');

    expect(await peekabooHelperPath(runtime), isNull);
    await config.writeAsString('{"enabled":true}');
    expect(await peekabooHelperPath(runtime), helper.path);
    await config.writeAsString('{"enabled":false}');
    expect(await peekabooHelperPath(runtime), isNull);
  });

  test('安全模式 overlay 不加载 bridge', () {
    expect(macSafeOverlay, contains('disabled: true'));
    expect(macSafeOverlay, isNot(contains('dsh-go-bridge')));
  });
}
