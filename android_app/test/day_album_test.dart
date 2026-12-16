import 'package:airstation_app/services/photo_today.dart';
import 'package:airstation_app/services/send_queue.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('альбом дня: особливий день першим, потім обрані спогади, без повторів', () {
    final a = PhotoToday.fromAlbums({
      'occasions': [
        {
          'id': 'date:a1',
          'title': 'Весілля',
          'sub': '11 років',
          'when': 'Сьогодні',
          'photos': ['a.jpg', 'b.jpg'],
        },
      ],
      'featured': ['otd', 'missing'],
      'memories': [
        {
          'id': 'trip:1',
          'title': 'Яремче',
          'photos': ['x.jpg'],
        },
        {
          'id': 'otd',
          'title': 'У цей день',
          'sub': '3 роки тому',
          'photos': ['b.jpg', 'c.jpg'],
        },
      ],
    }, now: DateTime(2026, 12, 17, 8));
    expect(a.date, '2026-12-17');
    expect(a.special, isTrue);
    expect(a.sections.map((s) => s.id), ['date:a1', 'otd']);
    expect(a.photos, ['a.jpg', 'b.jpg', 'c.jpg']);
    expect(a.sig, 'date:a1|otd');
    expect(a.sectionOf('c.jpg')!.title, 'У цей день');
    final (t, b) = PhotoToday.note(a);
    expect(t, 'Сьогодні: Весілля · 11 років');
    expect(b, contains('3 фото'));
    final back = DayAlbum.fromJson(a.toJson());
    expect(back.photos, a.photos);
  });

  test('порожній день — без фото', () {
    final a = PhotoToday.fromAlbums({'occasions': [], 'featured': [], 'memories': []});
    expect(a.photos, isEmpty);
  });

  test('не більше maxPhotos фото', () {
    final a = PhotoToday.fromAlbums({
      'featured': ['m'],
      'memories': [
        {
          'id': 'm',
          'title': 'Багато',
          'photos': [for (var i = 0; i < 80; i++) '$i.jpg'],
        },
      ],
    });
    expect(a.photos.length, PhotoToday.maxPhotos);
  });

  test('наступний ранковий запуск', () {
    PhotoToday.time.value = '08:30';
    expect(PhotoToday.nextRun(DateTime(2026, 12, 16, 7)), DateTime(2026, 12, 16, 8, 30));
    expect(PhotoToday.nextRun(DateTime(2026, 12, 16, 9)), DateTime(2026, 12, 17, 8, 30));
    expect(PhotoToday.morningPassed(DateTime(2026, 12, 16, 8, 30)), isTrue);
    expect(PhotoToday.morningPassed(DateTime(2026, 12, 16, 8, 29)), isFalse);
  });

  test('черга фото: запис переживає перезапуск (json)', () {
    final i = QueueItem(
      id: '1_0',
      name: 'IMG 1.jpg',
      path: '/x/1_0.img',
      rot: 90,
      crop: [1.5, 0.4, 0.6],
      show: true,
      tries: 2,
      err: 'сервер',
    );
    final j = QueueItem.fromJson(i.toJson());
    expect(j.name, 'IMG 1.jpg');
    expect(j.rot, 90);
    expect(j.crop, [1.5, 0.4, 0.6]);
    expect(j.show, isTrue);
    expect(j.tries, 2);
    expect(j.look, {'rot': 90, 'fit': '', 'align': 'center'});
  });

  test('добірка «З фоторамки», коли спогадів нема: без прихованих, до 12, щодня інша', () {
    final list = {
      'list': [
        for (var i = 0; i < 20; i++)
          {
            'name': 'p$i.jpg',
            'meta': {'hidden': i == 3},
          },
      ],
    };
    final a = PhotoToday.fallbackAlbum(list, now: DateTime(2026, 12, 16));
    final b = PhotoToday.fallbackAlbum(list, now: DateTime(2026, 12, 17));
    expect(a.photos.length, 12);
    expect(a.photos, isNot(contains('p3.jpg')));
    expect(a.title, 'З фоторамки');
    expect(a.photos.first, isNot(b.photos.first));
    expect(PhotoToday.fallbackAlbum({'list': []}).photos, isEmpty);
    final c = PhotoToday.fallbackAlbum(
      list,
      now: DateTime(2026, 12, 16),
      photoOfDay: {'name': 'p7.jpg', 'title': 'Фото дня', 'sub': 'Яремче, 2024'},
    );
    expect(c.photos.first, 'p7.jpg');
    expect(c.title, 'Фото дня');
    expect(c.photos.where((e) => e == 'p7.jpg').length, 1);
  });
}
