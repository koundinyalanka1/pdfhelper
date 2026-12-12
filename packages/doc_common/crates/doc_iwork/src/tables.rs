//! Numbers stores independent tables on a canvas. Preserve each table's
//! own coordinates, including gaps. Only stored values enter a new sheet.
use super::*;
use iwa::{bytes, number, optional, reference, repeated, string, Archive};
use std::collections::{HashMap, HashSet};

#[derive(Debug, PartialEq)]
pub enum CellValue {
    Text(String),
    Number(f64),
    /// Days in the 1900 spreadsheet calendar, including a fractional time.
    DateTime(f64),
    /// Elapsed days, including any fractional part.
    Duration(f64),
    Bool(bool),
}
pub struct Table {
    pub sheet: String,
    pub name: String,
    pub cells: Vec<(u32, u32, CellValue)>,
    rows: u32,
    cols: u32,
}
#[derive(Default)]
pub(crate) struct Budget {
    cells: usize,
    text: usize,
}
impl Budget {
    pub(crate) fn reserve(&mut self, n: usize) -> Result<()> {
        self.text = self.text.checked_add(n).ok_or(Error::Limit)?;
        if self.text > 16 << 20 {
            return Err(Error::Limit);
        }
        Ok(())
    }
}
impl Table {
    fn new(sheet: &str, name: &str, rows: u64, cols: u64) -> Result<Self> {
        if sheet.len() > 2048
            || name.len() > 2048
            || !(1..=1048576).contains(&rows)
            || !(1..=16384).contains(&cols)
        {
            return Err(Error::Limit);
        }
        Ok(Self {
            sheet: sheet.into(),
            name: name.into(),
            cells: vec![],
            rows: rows as u32,
            cols: cols as u32,
        })
    }
    fn put(
        &mut self,
        budget: &mut Budget,
        row: u32,
        col: u32,
        value: Option<CellValue>,
    ) -> Result<()> {
        if row >= self.rows || col >= self.cols {
            return Err(Error::Invalid);
        }
        budget.cells += 1;
        if budget.cells > 500000 {
            return Err(Error::Limit);
        }
        if let Some(v) = value {
            match &v {
                CellValue::Text(s) => {
                    if s.len() > 131068 {
                        return Err(Error::Limit);
                    }
                    budget.reserve(s.len())?;
                }
                CellValue::Number(v) | CellValue::DateTime(v) | CellValue::Duration(v)
                    if !v.is_finite() =>
                {
                    return Err(Error::Invalid)
                }
                _ => (),
            }
            self.cells.push((row, col, v))
        }
        Ok(())
    }
}

pub fn workbook(pkg: &Package) -> Result<Vec<Table>> {
    let mut tables = Vec::new();
    let mut budget = Budget::default();
    if let Some(doc) = index(pkg, "index.xml")? {
        let sheets = child(&doc.root, "workspace-array").ok_or(Error::Unsupported)?;
        for sheet in sheets.elements().filter(|e| e.local() == "workspace") {
            let name = attr(sheet, "workspace-name").unwrap_or("");
            let Some(page) = child(sheet, "page-info") else {
                continue;
            };
            for model in page.descendants().filter(|e| e.local() == "tabular-model") {
                if tables.len() >= 256 {
                    return Err(Error::Limit);
                }
                tables.push(xml_table(model, name, &mut budget)?);
            }
        }
    } else {
        let a = Archive::open(pkg)?;
        let mut seen = HashSet::new();
        for sheet in repeated(a.object(1, 1)?, 1, 256)? {
            let ws = a.object(number(sheet, 1)?, 2)?;
            let name = string(bytes(ws, 1)?)?;
            for reference in repeated(ws, 2, 16384)? {
                let id = number(reference, 1)?;
                if let Some((6000, info)) = a.get(id)? {
                    if tables.len() >= 256 {
                        return Err(Error::Limit);
                    }
                    if !seen.insert(id) {
                        return Err(Error::Invalid);
                    }
                    tables.push(binary_table(&a, info, name, &mut budget)?);
                }
            }
        }
    }
    if tables.iter().all(|t| t.cells.is_empty()) {
        return Err(Error::Unsupported);
    }
    Ok(tables)
}

fn numeric(e: &Element, key: &str) -> Result<f64> {
    attr(e, key)
        .unwrap_or("0")
        .parse()
        .map_err(|_| Error::Invalid)
}
// iWork counts seconds since 2001-01-01. Excel inserts a fictitious
// 1900-02-29 at serial 60, so January and February need a different offset.
fn date_time(seconds: f64) -> CellValue {
    let serial = 36892. + seconds / 86400.;
    CellValue::DateTime(if serial < 61. { serial - 1. } else { serial })
}

fn xml_value(e: &Element) -> Result<Option<CellValue>> {
    let cell = match e.local() {
        "f" => child(e, "r").and_then(|r| r.elements().next()),
        "pm" => {
            let selected = child(e, "proxied-cell-ref").and_then(|r| attr(r, "IDREF"));
            child(e, "menu-choices").and_then(|m| {
                m.elements()
                    .find(|v| selected.is_some() && attr(v, "ID") == selected)
            })
        }
        _ => Some(e),
    };
    let Some(c) = cell else { return Ok(None) };
    Ok(Some(match c.local() {
        "n" | "rn" => CellValue::Number(numeric(c, "v")?),
        "d" | "rd" => date_time(numeric(c, "cell-date")?),
        "du" | "rdu" => CellValue::Duration(numeric(c, "du")? / 86400.),
        "cb" | "b" | "rb" => CellValue::Bool(matches!(attr(c, "v"), Some("1" | "true"))),
        "t" | "rt" => {
            let Some(ct) = child(c, "ct") else {
                return Ok(None);
            };
            CellValue::Text(if let Some(s) = attr(ct, "s") {
                s.to_string()
            } else {
                let mut parts = vec![];
                let mut total = 0;
                for p in ct.descendants().filter(|x| x.local() == "p").take(4097) {
                    if parts.len() == 4096 {
                        return Err(Error::Limit);
                    }
                    let content = text(p)?;
                    total += content.len();
                    if total > 131068 {
                        return Err(Error::Limit);
                    }
                    parts.push(content)
                }
                parts.join("\n")
            })
        }
        _ => return Ok(None),
    }))
}
pub(crate) fn xml_table(model: &Element, sheet: &str, budget: &mut Budget) -> Result<Table> {
    let grid = child(model, "grid").ok_or(Error::Invalid)?;
    let dim = |k| {
        attr(grid, k)
            .and_then(|v| v.parse().ok())
            .ok_or(Error::Invalid)
    };
    let mut table = Table::new(
        sheet,
        attr(model, "name").unwrap_or("Table"),
        dim("numrows")?,
        dim("numcols")?,
    )?;
    let data = child(grid, "datasource").ok_or(Error::Invalid)?;
    // Each ct delta advances a packed (row << 8 | column) coordinate.
    let mut position = 0u32;
    for (index, cell) in data.elements().enumerate() {
        let step = attr(cell, "ct")
            .unwrap_or("1")
            .parse::<u32>()
            .map_err(|_| Error::Invalid)?;
        if step == 0 && index > 0 {
            return Err(Error::Invalid);
        }
        position = position.checked_add(step).ok_or(Error::Limit)?;
        table.put(budget, position >> 8, position & 255, xml_value(cell)?)?;
    }
    Ok(table)
}

type Strings = HashMap<u32, String>;
fn strings(a: &Archive, store: &[u8], key: u64) -> Result<Strings> {
    let mut list = Strings::new();
    let Some(iwa::Value::Bytes(r)) = iwa::find(store, key)? else {
        return Ok(list);
    };
    let entries = a.object(number(r, 1)?, 6005)?;
    let mut size = 0;
    for item in repeated(entries, 3, 200000)? {
        let id = u32::try_from(number(item, 1)?).map_err(|_| Error::Invalid)?;
        let value = if key == 4 {
            string(bytes(item, 3)?)?.to_string()
        } else {
            let wrapper = a.object(reference(item, 9)?, 6218)?;
            iwa::storage(a.object(reference(wrapper, 1)?, 2001)?)?
        };
        size += value.len();
        if size > 16 << 20 {
            return Err(Error::Limit);
        }
        if list.insert(id, value).is_some() {
            return Err(Error::Invalid);
        }
    }
    Ok(list)
}

fn read<const N: usize>(cell: &[u8], at: usize) -> Result<[u8; N]> {
    cell.get(at..)
        .and_then(|b| b.first_chunk().copied())
        .ok_or(Error::Invalid)
}

fn cell_value(cell: &[u8], texts: &Strings, rich: &Strings) -> Result<Option<CellValue>> {
    let [version, kind] = read(cell, 0)?;
    if matches!(kind, 0 | 8) {
        return Ok(None);
    }
    let (data, flags) = match version {
        5 => (12, u32::from_le_bytes(read(cell, 8)?) & 31),
        // The old record has optional style, formula and format references
        // before its value. Skip only the metadata words present in this cell.
        4 => {
            let f = u32::from_le_bytes(read(cell, 4)?);
            let pos = 12 + 4 * (f & 0xd8e).count_ones() as usize;
            (
                pos,
                if f & 0x10 != 0 {
                    8
                } else if f & 0x20 != 0 {
                    2
                } else if f & 0x40 != 0 {
                    4
                } else {
                    0
                },
            )
        }
        _ => return Err(Error::Unsupported),
    };
    let value = match (kind, flags) {
        (3, 8) | (9, 16) => {
            let dict = if kind == 3 { texts } else { rich };
            let id = u32::from_le_bytes(read(cell, data)?);
            CellValue::Text(dict.get(&id).ok_or(Error::Invalid)?.clone())
        }
        (2 | 10, 1) => {
            // Finite base-ten decimal128, converted to the XLSX number type.
            let v = u128::from_le_bytes(read(cell, data)?);
            let exponent = ((v >> 113) & 0x3fff) as i32 - 6176;
            let coefficient = v & ((1u128 << 113) - 1);
            if coefficient >= 10u128.pow(34) || exponent > 6111 {
                return Err(Error::Invalid);
            }
            let n = format!("{coefficient}e{exponent}")
                .parse::<f64>()
                .map_err(|_| Error::Invalid)?;
            CellValue::Number(if v >> 127 != 0 { -n } else { n })
        }
        (2 | 10, 2) | (5, 4) | (6 | 7, 2) => {
            let v = f64::from_le_bytes(read(cell, data)?);
            if !v.is_finite() {
                return Err(Error::Invalid);
            }
            match kind {
                5 => date_time(v),
                6 => CellValue::Bool(v != 0.),
                7 => CellValue::Duration(v / 86400.),
                _ => CellValue::Number(v),
            }
        }
        _ => return Ok(None),
    };
    Ok(Some(value))
}

pub(crate) fn binary_table(
    a: &Archive,
    info: &[u8],
    sheet: &str,
    budget: &mut Budget,
) -> Result<Table> {
    let model = a.object(reference(info, 2)?, 6001)?;
    let mut table = Table::new(
        sheet,
        string(bytes(model, 8)?)?,
        number(model, 6)?,
        number(model, 7)?,
    )?;
    let store = bytes(model, 4)?;
    let texts = strings(a, store, 4)?;
    let rich = strings(a, store, 17)?;
    let tiles = bytes(store, 3)?;
    let stride = optional(tiles, 2)?.unwrap_or(256);
    if !(1..=65536).contains(&stride) {
        return Err(Error::Invalid);
    }
    let mut rows = HashSet::new();
    for part in repeated(tiles, 1, 4096)? {
        let base = number(part, 1)?.checked_mul(stride).ok_or(Error::Limit)?;
        let tile = a.object(reference(part, 2)?, 6002)?;
        for row in repeated(tile, 5, stride as usize)? {
            let index = number(row, 1)?;
            if index >= stride {
                return Err(Error::Invalid);
            }
            let r = u32::try_from(base.checked_add(index).ok_or(Error::Limit)?)
                .map_err(|_| Error::Limit)?;
            if !rows.insert(r) || r >= table.rows {
                return Err(Error::Invalid);
            }
            let start = if optional(row, 5)?.unwrap_or(4) >= 5 {
                6
            } else {
                3
            };
            let data = bytes(row, start)?;
            let offsets = bytes(row, start + 1)?;
            let unit = if optional(row, 8)?.unwrap_or(0) != 0 {
                4
            } else {
                1
            };
            if !offsets.len().is_multiple_of(2) || offsets.len() > 32768 {
                return Err(Error::Invalid);
            }
            // Walk backwards so each offset has a checked end, even with blank columns.
            let mut end = data.len();
            let mut count = 0;
            for (col, b) in offsets.as_chunks::<2>().0.iter().enumerate().rev() {
                let offset = u16::from_le_bytes(*b);
                if offset == u16::MAX {
                    continue;
                }
                let offset = offset as usize * unit;
                let cell = data.get(offset..end).ok_or(Error::Invalid)?;
                table.put(budget, r, col as u32, cell_value(cell, &texts, &rich)?)?;
                end = offset;
                count += 1;
            }
            if end != 0 || count != number(row, 2)? {
                return Err(Error::Invalid);
            }
        }
    }
    table.cells.sort_unstable_by_key(|c| (c.0, c.1));
    Ok(table)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn dates_and_elapsed_time_keep_their_type_across_storage_versions() {
        let strings = Strings::new();
        for (kind, flag, seconds, expected) in [
            (5, 4, 43200., CellValue::DateTime(36892.5)),
            (7, 2, 129600., CellValue::Duration(1.5)),
            (2, 2, 129600., CellValue::Number(129600.)),
        ] {
            for version in [4, 5] {
                let mut cell = vec![0; 12];
                cell[0] = version;
                cell[1] = kind;
                if version == 4 {
                    cell[4] = flag << 4;
                } else {
                    cell[8] = flag;
                }
                cell.extend_from_slice(&f64::to_le_bytes(seconds));
                assert_eq!(
                    cell_value(&cell, &strings, &strings).unwrap().as_ref(),
                    Some(&expected)
                );
            }
        }
        assert_eq!(date_time((60. - 36892.) * 86400.), CellValue::DateTime(59.));
        assert_eq!(date_time((61. - 36892.) * 86400.), CellValue::DateTime(61.));
    }
    #[test]
    fn finite_decimal_cells_preserve_sign_and_scale() {
        let mut cell = vec![5, 2, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0];
        cell.extend(((1u128 << 127) | (6174 << 113) | 12345).to_le_bytes());
        let strings = Strings::new();
        assert_eq!(
            cell_value(&cell, &strings, &strings).unwrap(),
            Some(CellValue::Number(-123.45))
        );
        for i in 0..cell.len() {
            assert!(cell_value(&cell[..i], &strings, &strings).is_err());
        }
        cell[27] = 0x7f;
        assert!(cell_value(&cell, &strings, &strings).is_err());
    }
    #[test]
    fn typed_string_references_must_resolve() {
        let cell = [5, 3, 0, 0, 0, 0, 0, 0, 8, 0, 0, 0, 1, 0, 0, 0];
        let strings = Strings::new();
        assert_eq!(cell_value(&cell, &strings, &strings), Err(Error::Invalid));
        let table = Strings::from([(1, "=SUM(A1)".into())]);
        assert_eq!(
            cell_value(&cell, &table, &strings),
            Ok(Some(CellValue::Text("=SUM(A1)".into())))
        );
    }
}
