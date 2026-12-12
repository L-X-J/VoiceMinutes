import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voiceminutes/models.dart';
import 'package:voiceminutes/vault.dart';

void main() {
  test(
    'meeting state and resumable work are encrypted and bound to their row',
    () async {
      final vault = Vault(
        NativeDatabase.memory(),
        await AesGcm.with256bits().newSecretKey(),
      );
      addTearDown(vault.close);
      final m = Meeting(id: 'm01', title: 'Private budget', dir: 'private/path')
        ..checkpoint = {'cursor': 1550}
        ..names = {'S1': '张三'}
        ..vectors = {
          'S1': [.4],
        };
      final encoded = jsonEncode(m.toJson());
      expect(encoded, isNot(contains('private/path')));
      expect(encoded, isNot(contains('vectors')));
      await vault.replace({'m01': encoded});
      final row = await vault
          .customSelect('SELECT body FROM vault')
          .getSingle();
      expect(
        latin1.decode(row.data['body']),
        isNot(contains('Private budget')),
      );
      final restored = Meeting.fromJson(
        (await vault.readAll())['m01'],
        'sandbox',
      );
      expect(restored.dir, 'sandbox/m01');
      expect(restored.display('S1'), '张三');
      expect(restored.checkpoint['cursor'], 1550);
      await vault.customStatement("UPDATE vault SET id='m02'");
      await expectLater(
        vault.readAll(),
        throwsA(isA<SecretBoxAuthenticationError>()),
      );
    },
  );
  test('reject directory escape in restored records', () {
    expect(
      () => Meeting.fromJson({'id': '../tmp'}, '/root'),
      throwsFormatException,
    );
  });
}
