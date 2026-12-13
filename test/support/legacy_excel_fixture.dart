/// A raw Excel 4 worksheet with a local formula and a 1904 date.
List<int> legacyExcelWorksheet() {
  List<int> record(int id, List<int> data) => [
    id & 255,
    id >> 8,
    data.length,
    0,
    ...data,
  ];
  // A1 contains 5. B1 stores the result 10 and the tokens for A1*2.
  return [
    ...record(0x409, [0, 0, 16, 0, 0, 0]),
    ...record(0x22, [1, 0]), // Mac date system
    ...record(0x41e, [0, 0, 7, ...'General'.codeUnits]),
    ...record(0x41e, [0, 0, 10, ...'yyyy-mm-dd'.codeUnits]),
    for (final index in [0, 1])
      ...record(0x443, [0, index, ...List.filled(10, 0)]),
    ...record(0x203, [1, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 240, 63]),
    ...record(0x203, [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 20, 64]),
    ...record(0x406, [
      ...[0, 0, 1, 0, 0, 0], // B1, first cell format
      ...[0, 0, 0, 0, 0, 0, 36, 64], // cached double 10
      ...[0, 0, 8, 0], // flags and formula length
      ...[0x44, 0, 0xc0, 0, 0x1e, 2, 0, 0x05], // A1, 2, multiply
    ]),
    ...record(10, []),
  ];
}
