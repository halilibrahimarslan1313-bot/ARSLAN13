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
}
