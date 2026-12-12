const _r =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
const _types =
    '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
    '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
    '<Default Extension="xml" ContentType="application/xml"/></Types>';

String _rels(List<(String, String)> entries) =>
    '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
    '${[for (final (i, e) in entries.indexed) '<Relationship Id="rId${i + 1}" Type="$_r/${e.$1}" Target="${e.$2}"/>'].join()}'
    '</Relationships>';

const _chart =
    r'<chartSpace><chart><title><tx><rich><p><r><t>Expenses</t></r></p></rich></tx></title>'
    '<plotArea><barChart><barDir val="col"/><ser><tx><v>Budget</v></tx>'
    '<cat><strLit><pt idx="0"><v>May</v></pt><pt idx="1"><v>June</v></pt></strLit></cat>'
    r'<val><numRef><f>Sales!$A$1:$A$2</f><numCache><pt idx="0"><v>10</v></pt><pt idx="1"><v>-5</v></pt>'
    '</numCache></numRef></val></ser></barChart></plotArea></chart></chartSpace>';

Map<String, String> chartWorkbook() => {
  '[Content_Types].xml': _types,
  '_rels/.rels': _rels([('officeDocument', 'xl/workbook.xml')]),
  'xl/workbook.xml':
      '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="$_r"><sheets>'
      '<sheet name="Sales" sheetId="1" r:id="rId1"/><sheet name="Graph" sheetId="2" r:id="rId2"/>'
      '</sheets></workbook>',
  'xl/_rels/workbook.xml.rels': _rels([
    ('worksheet', 'sales.xml'),
    ('chartsheet', 'graph.xml'),
  ]),
  'xl/sales.xml':
      '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="$_r"><sheetData>'
      '<row r="1"><c r="A1"><v>12</v></c></row><row r="2"><c r="A2"><v>-9</v></c></row>'
      '</sheetData><drawing r:id="rId1"/></worksheet>',
  'xl/graph.xml':
      '<chartsheet xmlns:r="$_r"><drawing r:id="rId1"/></chartsheet>',
  for (final name in ['sales', 'graph'])
    'xl/_rels/$name.xml.rels': _rels([('drawing', 'drawing.xml')]),
  'xl/drawing.xml':
      '<wsDr xmlns:r="$_r"><graphicFrame><graphicData><chart r:id="rId1"/></graphicData></graphicFrame></wsDr>',
  'xl/_rels/drawing.xml.rels': _rels([('chart', 'chart.xml')]),
  'xl/chart.xml': _chart,
};

Map<String, String> chartDeck() => {
  '[Content_Types].xml': _types,
  '_rels/.rels': _rels([('officeDocument', 'ppt/presentation.xml')]),
  'ppt/presentation.xml':
      '<presentation xmlns:r="$_r"><sldIdLst><sldId id="256" r:id="rId1"/>'
      '<sldId id="257" r:id="rId2"/></sldIdLst><sldSz cx="9144000" cy="6858000"/></presentation>',
  'ppt/_rels/presentation.xml.rels': _rels([
    ('slide', 'one.xml'),
    ('slide', 'two.xml'),
  ]),
  for (final name in ['one', 'two'])
    'ppt/_rels/$name.xml.rels': _rels([
      ('slideLayout', 'layout.xml'),
      ('chart', 'chart.xml'),
    ]),
  'ppt/_rels/layout.xml.rels': _rels([('slideMaster', 'master.xml')]),
  'ppt/layout.xml': '<sldLayout><cSld><spTree/></cSld></sldLayout>',
  'ppt/master.xml': '<sldMaster><cSld><spTree/></cSld></sldMaster>',
  'ppt/one.xml':
      '<sld xmlns:r="$_r"><cSld><spTree><graphicFrame>'
      '<nvGraphicFramePr><cNvPr id="7" name="Chart"/></nvGraphicFramePr>'
      '<xfrm><off x="0" y="0"/><ext cx="9144000" cy="6858000"/></xfrm>'
      '<graphic><graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/chart">'
      '<chart r:id="rId2"/></graphicData></graphic></graphicFrame></spTree></cSld>'
      '<timing><tnLst><par><cTn presetClass="entr" presetID="10" nodeType="clickEffect">'
      '<childTnLst><animEffect filter="fade"><cBhvr><cTn dur="400"/><tgtEl><spTgt spid="7"/></tgtEl>'
      '</cBhvr></animEffect></childTnLst></cTn><cTn presetClass="exit" presetID="1" nodeType="clickEffect">'
      '<spTgt spid="7"/></cTn></par></tnLst></timing></sld>',
  'ppt/two.xml':
      '<sld><cSld><spTree/></cSld><transition spd="med"><wipe dir="r"/></transition></sld>',
  'ppt/chart.xml': _chart,
};
