import 'package:cim_enerji_app/main.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('DXF kapalı panel dikdörtgenlerini satırlara ayırır', () {
    const dxf = '''
0
SECTION
2
ENTITIES
0
LWPOLYLINE
70
1
10
0
20
10
10
8
20
10
10
8
20
14
10
0
20
14
0
LWPOLYLINE
70
1
10
10
20
10
10
18
20
10
10
18
20
14
10
10
20
14
0
LWPOLYLINE
70
1
10
0
20
0
10
8
20
0
10
8
20
4
10
0
20
4
0
ENDSEC
0
EOF
''';

    final rows = DxfReader.parse(dxf);

    expect(rows, hasLength(2));
    expect(rows.map((row) => row.panelCount), [2, 1]);
  });

  test('DXF içinde panel nesnesi yoksa boş sonuç döndürür', () {
    const dxf = '''
0
SECTION
2
ENTITIES
0
LINE
10
0
20
0
11
10
21
10
0
ENDSEC
0
EOF
''';

    expect(DxfReader.parse(dxf), isEmpty);
  });

  test('eski tip kapalı POLYLINE ve VERTEX nesnelerini okur', () {
    const dxf = '''
0
SECTION
2
ENTITIES
0
POLYLINE
70
1
0
VERTEX
10
0
20
0
0
VERTEX
10
8
20
0
0
VERTEX
10
8
20
4
0
VERTEX
10
0
20
4
0
SEQEND
0
ENDSEC
0
EOF
''';

    final rows = DxfReader.parse(dxf);

    expect(rows, hasLength(1));
    expect(rows.single.panelCount, 1);
  });

  test('SOLID dikdörtgenlerini okur', () {
    const dxf = '''
0
SECTION
2
ENTITIES
0
SOLID
10
0
20
10
11
8
21
10
12
8
22
14
13
0
23
14
0
ENDSEC
0
EOF
''';

    final rows = DxfReader.parse(dxf);

    expect(rows, hasLength(1));
    expect(rows.single.panelCount, 1);
  });

  test('INSERT nesnelerini panel noktası olarak sayıp sıralara ayırır', () {
    const dxf = '''
0
SECTION
2
ENTITIES
0
INSERT
2
Panel
10
0
20
10
0
INSERT
2
Panel
10
8
20
10
0
INSERT
2
Panel
10
0
20
0
0
ENDSEC
0
EOF
''';

    final rows = DxfReader.parse(dxf);

    expect(rows.map((row) => row.panelCount), [2, 1]);
  });

  test('MASALAR ve PANELLER LINE çizgilerinden panel satırlarını çıkarır', () {
    const dxf = '''
0
SECTION
2
ENTITIES
0
LINE
8
MASALAR
10
0
20
0
11
4
21
0
0
LINE
8
MASALAR
10
4
20
0
11
4
21
4
0
LINE
8
MASALAR
10
4
20
4
11
0
21
4
0
LINE
8
MASALAR
10
0
20
4
11
0
21
0
0
LINE
8
PANELLER
10
1
20
0
11
1
21
4
0
LINE
8
PANELLER
10
2
20
0
11
2
21
4
0
LINE
8
PANELLER
10
0
20
2
11
4
21
2
0
ENDSEC
0
EOF
''';

    final rows = DxfReader.parse(dxf);

    expect(rows.map((row) => row.panelCount), [3, 3]);
  });

  test('UTF-16 DXF is decoded before parsing', () {
    const dxf = '0\nSECTION\n2\nENTITIES\n0\nENDSEC\n0\nEOF\n';
    final bytes = <int>[0xFF, 0xFE];
    for (final codeUnit in dxf.codeUnits) {
      bytes
        ..add(codeUnit & 0xFF)
        ..add(codeUnit >> 8);
    }

    expect(DxfReader.decode(bytes), dxf);
    expect(DxfReader.parse(DxfReader.decode(bytes)), isEmpty);
  });

  test('binary DXF reports that ASCII export is required', () {
    expect(
      () => DxfReader.decode('AutoCAD Binary DXF'.codeUnits),
      throwsA(isA<FormatException>()),
    );
  });
}
