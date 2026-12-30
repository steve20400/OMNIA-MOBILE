import 'package:flutter_test/flutter_test.dart';
import 'package:omnia_mobile/core/utils/volume_curve.dart';

void main() {
  group('Au-delà de 100 % : la loi de VLC (retour du 30 décembre)', () {
    test('rien ne s’ajoute jusqu’à 100 %', () {
      expect(boostMillibelsFor(0), 0);
      expect(boostMillibelsFor(80), 0);
      expect(boostMillibelsFor(100), 0);
    });

    test('200 % ajoute +18 dB, comme VLC (×8)', () {
      expect(boostMillibelsFor(200), 1806);
      expect(vlcGain(200), 8);
    });

    test('le gain monte régulièrement, sans dépasser celui de 200 %', () {
      var previous = 0;
      for (var p = 101.0; p <= 200; p += 1) {
        final gain = boostMillibelsFor(p);
        expect(gain, greaterThanOrEqualTo(previous));
        previous = gain;
      }
      expect(boostMillibelsFor(250), 1806);
    });

    test('sans l’effet du système, la courbe adoucie du mobile reste en secours', () {
      expect(mpvVolumeFor(100), 100);
      expect(percentForMpvVolume(mpvVolumeFor(150)), 150);
    });
  });
}
