import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:omnia_mobile/core/services/audio_extraction_service.dart';
import 'package:omnia_mobile/core/services/audio_extractor.dart';
import 'package:path/path.dart' as p;

void main() {
  group('Extraction du son, vue de l’interface', () {
    test('l’avancement, puis le fichier créé', () async {
      final service = AudioExtractionService(
        extractor: (source, {folders, onProgress, cancelled}) async {
          onProgress?.call(0.5);
          return File('/films/vacances (son).m4a');
        },
      );
      addTearDown(service.dispose);
      final seen = <AudioExtractionStatus?>[];
      final subscription = service.changes.listen(seen.add);
      addTearDown(subscription.cancel);

      await service.start('/films/vacances.mp4');
      await Future<void>.delayed(Duration.zero);

      expect(seen.first!.running, isTrue);
      expect(service.current!.output, '/films/vacances (son).m4a');
      expect(service.current!.running, isFalse);
      expect(service.current!.progress, 1);
    });

    test('une seule à la fois, et l’annulation se dit', () async {
      final release = Completer<void>();
      var calls = 0;
      final service = AudioExtractionService(
        extractor: (source, {folders, onProgress, cancelled}) async {
          calls++;
          await release.future;
          if (cancelled?.call() ?? false) throw const AudioExtractionException('Extraction annulée.');
          return File('/x (son).m4a');
        },
      );
      addTearDown(service.dispose);

      final first = service.start('/a.mp4');
      // Une seconde demande pendant la première : ignorée.
      await service.start('/b.mp4');
      expect(calls, 1);

      service.cancel();
      release.complete();
      await first;
      expect(service.current!.error, 'Extraction annulée.');

      // Fermer le bandeau.
      service.dismiss();
      expect(service.current, isNull);
    });

    test('un dossier caché (copie interne d’Android) : le son va directement dans le repli', () async {
      List<String>? asked;
      final service = AudioExtractionService(
        fallbackFolders: const ['/storage/emulated/0/Music/OMNIA'],
        // Les séparateurs varient d'un système à l'autre : on reconnaît le
        // dossier à son nom.
        isHiddenFolder: (folder) => folder.endsWith('cache'),
        extractor: (source, {folders, onProgress, cancelled}) async {
          asked = folders;
          return File('/storage/emulated/0/Music/OMNIA/x (son).m4a');
        },
      );
      addTearDown(service.dispose);

      await service.start('/data/user/0/dev.omnia.mobile/cache/x.mp4');
      expect(asked, ['/storage/emulated/0/Music/OMNIA']);

      await service.start('/storage/emulated/0/Movies/x.mp4');
      expect(asked, [p.dirname('/storage/emulated/0/Movies/x.mp4'), '/storage/emulated/0/Music/OMNIA']);
    });

    test('le fichier créé est annoncé au système', () async {
      final announced = <String>[];
      final service = AudioExtractionService(
        onCreated: (path) async => announced.add(path),
        extractor: (source, {folders, onProgress, cancelled}) async => File('/m/x (son).m4a'),
      );
      addTearDown(service.dispose);
      await service.start('/m/x.mp4');
      expect(announced, ['/m/x (son).m4a']);
    });
  });
}
