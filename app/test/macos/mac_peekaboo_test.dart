import 'package:dsh_app/macos/mac_peekaboo.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Peekaboo status maps permissions and helper fields', () {
    final status = MacPeekabooStatus.fromMap({
      'supported': true,
      'osVersion': '15.6',
      'helperFlavor': 'modern',
      'enabled': true,
      'helperReady': true,
      'helperVersion': '4.9.8',
      'eventSynthesizingSupported': true,
      'permissions': {'screenRecording': true, 'accessibility': false, 'eventSynthesizing': true},
    });
    expect(status.supported, isTrue);
    expect(status.osVersion, '15.6');
    expect(status.legacy, isFalse);
    expect(status.enabled, isTrue);
    expect(status.helperVersion, '4.9.8');
    expect(status.screenRecording, isTrue);
    expect(status.accessibility, isFalse);
    expect(status.eventSynthesizing, isTrue);
    expect(status.eventSynthesizingSupported, isTrue);
    expect(status.permissionsReady, isFalse);
  });

  test('macOS 14 maps the compatibility build and hides the event row', () {
    final status = MacPeekabooStatus.fromMap({
      'supported': true,
      'osVersion': '14.7.1',
      'helperFlavor': 'legacy',
      'enabled': true,
      'helperReady': true,
      'helperVersion': '3.0.0-beta1',
      'eventSynthesizingSupported': false,
      'permissions': {'screenRecording': true, 'accessibility': true},
    });
    expect(status.supported, isTrue);
    expect(status.legacy, isTrue);
    expect(status.helperVersion, '3.0.0-beta1');
    expect(status.eventSynthesizingSupported, isFalse);
    expect(status.eventSynthesizing, isFalse);
    expect(status.permissionsReady, isTrue);
  });

  test('macOS 12–13 reports not supported and no permissions', () {
    final status = MacPeekabooStatus.fromMap({'supported': false, 'osVersion': '13.6.9'});
    expect(status.supported, isFalse);
    expect(status.legacy, isFalse);
    expect(status.enabled, isFalse);
    expect(status.permissionsReady, isFalse);
  });
}
