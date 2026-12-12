//! Extract visible slide text and table values. Slide order is taken from
//! the presentation tree. Notes, masters and unattached text stay private.
use super::*;
use iwa::{bytes, number, reference, repeated, Archive, Value};
use std::collections::HashSet;
use tables::Budget;

pub struct Presentation {
    pub size: [f64; 2],
    pub slides: Vec<Vec<Frame>>,
}
pub struct Frame {
    pub rect: [f64; 4],
    pub title: bool,
    pub text: String,
}
impl Presentation {
    fn new(size: [f64; 2]) -> Result<Self> {
        if !size.iter().all(|v| (1.0..=14400.).contains(v)) {
            return Err(Error::Invalid);
        }
        Ok(Self {
            size,
            slides: vec![],
        })
    }
    fn begin(&mut self) -> Result<()> {
        if self.slides.len() >= 512 {
            return Err(Error::Limit);
        }
        self.slides.push(Vec::new());
        Ok(())
    }
    fn push(
        &mut self,
        rect: Option<[f64; 4]>,
        title: bool,
        text: String,
        budget: &mut Budget,
    ) -> Result<()> {
        if text.trim().is_empty() {
            return Ok(());
        }
        budget.reserve(text.len() + 256)?;
        let slide = self.slides.last_mut().ok_or(Error::Invalid)?;
        if slide.len() >= 4096 || text.len() > 1 << 20 {
            return Err(Error::Limit);
        }
        let [w, h] = self.size;
        let fallback = if title {
            [w * 0.06, h * 0.05, w * 0.88, h * 0.19]
        } else {
            [w * 0.06, h * 0.26, w * 0.88, h * 0.68]
        };
        let rect = rect
            .filter(|r| r[2] > 0. && r[3] > 0. && r.iter().all(|x| x.is_finite() && x.abs() <= 1e6))
            .unwrap_or(fallback);
        slide.push(Frame { rect, title, text });
        Ok(())
    }
}
pub fn presentation(pkg: &Package) -> Result<Presentation> {
    let pres = if let Some(doc) = index(pkg, "index.apxl")? {
        xml(&doc.root)?
    } else {
        binary(&Archive::open(pkg)?)?
    };
    if pres.slides.iter().all(Vec::is_empty) {
        return Err(Error::Unsupported);
    }
    Ok(pres)
}
fn table_text(table: Table) -> Result<String> {
    let mut out = String::new();
    let mut last: Option<(u32, u32)> = None;
    for (r, c, value) in table.cells {
        if let Some((pr, pc)) = last {
            if pr == r {
                for _ in 0..(c - pc).min(32) {
                    out.push('\t')
                }
            } else {
                out.push('\n')
            }
        }
        last = Some((r, c));
        match value {
            CellValue::Text(s) => out.push_str(&s),
            CellValue::Number(n) => out.push_str(&n.to_string()),
            CellValue::Bool(b) => out.push_str(if b { "TRUE" } else { "FALSE" }),
        }
        if out.len() > 1 << 20 {
            return Err(Error::Limit);
        }
    }
    Ok(out)
}
fn xy(e: &Element, x: &str, y: &str) -> Option<[f64; 2]> {
    Some([attr(e, x)?.parse().ok()?, attr(e, y)?.parse().ok()?])
}
fn rect(e: &Element) -> Option<[f64; 4]> {
    let g = child(e, "geometry")?;
    let [x, y] = xy(child(g, "position")?, "x", "y")?;
    let [w, h] = xy(child(g, "size")?, "w", "h")?;
    Some([x, y, w, h])
}

fn xml(root: &Element) -> Result<Presentation> {
    if root.local() != "presentation" {
        return Err(Error::Unsupported);
    }
    let mut deck = Presentation::new(
        child(root, "size")
            .and_then(|e| xy(e, "w", "h"))
            .unwrap_or([1024., 768.]),
    )?;
    let mut budget = Budget::default();
    let list = child(root, "slide-list").ok_or(Error::Unsupported)?;
    for s in list.descendants().filter(|e| e.local() == "slide") {
        deck.begin()?;
        let Some(page) = child(s, "page") else {
            continue;
        };
        let mut seen = HashSet::new();
        for e in page
            .descendants()
            .filter(|d| d.local() == "drawables")
            .flat_map(Element::elements)
        {
            let (shape, geometry) = match e.local() {
                "title-placeholder-ref" | "body-placeholder-ref" => {
                    let id = attr(e, "IDREF").ok_or(Error::Invalid)?;
                    if seen.len() >= 1024 {
                        return Err(Error::Limit);
                    }
                    if !seen.insert(id) {
                        continue;
                    }
                    let kind = e.local().trim_end_matches("-ref");
                    let Some(item) = s
                        .elements()
                        .find(|c| c.local() == kind && attr(c, "ID") == Some(id))
                    else {
                        continue;
                    };
                    // XML placeholders generally store a dummy box and inherit layout
                    // from the master. Give them separate title and body regions.
                    (item, None)
                }
                "shape" => (e, rect(e)),
                "tabular-info" => {
                    if let Some(model) = child(e, "tabular-model") {
                        let cells = tables::xml_table(model, "", &mut budget)?;
                        deck.push(rect(e), false, table_text(cells)?, &mut budget)?;
                    }
                    continue;
                }
                _ => continue,
            };
            let Some(body) = child(shape, "text")
                .and_then(|t| child(t, "text-storage"))
                .and_then(|t| child(t, "text-body"))
            else {
                continue;
            };
            let mut content = String::new();
            for p in body.descendants().filter(|n| n.local() == "p") {
                if !content.is_empty() {
                    content.push('\n')
                }
                content.push_str(&text(p)?);
                if content.len() > 1 << 20 {
                    return Err(Error::Limit);
                }
            }
            deck.push(
                geometry,
                shape.local() == "title-placeholder",
                content,
                &mut budget,
            )?;
        }
    }
    Ok(deck)
}

fn pair(data: &[u8]) -> Result<[f64; 2]> {
    let mut result = [0.; 2];
    for (i, item) in result.iter_mut().enumerate() {
        let Some(Value::Fixed(v)) = iwa::find(data, i as u64 + 1)? else {
            return Err(Error::Invalid);
        };
        *item = f32::from_le_bytes(v.try_into().map_err(|_| Error::Invalid)?) as f64;
    }
    Ok(result)
}
fn binary_rect(mut data: &[u8], depth: usize) -> Result<[f64; 4]> {
    for _ in 0..depth {
        data = bytes(data, 1)?
    }
    let [x, y] = pair(bytes(data, 1)?)?;
    let [w, h] = pair(bytes(data, 2)?)?;
    Ok([x, y, w, h])
}

fn binary(a: &Archive) -> Result<Presentation> {
    let pres = a.object(reference(a.object(1, 1)?, 2)?, 2)?;
    let mut deck = Presentation::new(pair(bytes(pres, 4)?)?)?;
    let mut budget = Budget::default();
    let tree = bytes(pres, 3)?;
    let mut stack = Vec::new();
    for key in [2, 1] {
        for r in repeated(tree, key, 512)?.into_iter().rev() {
            stack.push(number(r, 1)?)
        }
        if !stack.is_empty() {
            break;
        }
    }
    let mut seen = HashSet::new();
    while let Some(id) = stack.pop() {
        if !seen.insert(id) {
            return Err(Error::Invalid);
        }
        let node = a.object(id, 4)?;
        for r in repeated(node, 1, 512)?.into_iter().rev() {
            stack.push(number(r, 1)?)
        }
        if stack.len() > 512 {
            return Err(Error::Limit);
        }
        // Some older files place a hierarchy root above the first slide.
        if iwa::find(node, 2)?.is_none() && !stack.is_empty() {
            continue;
        }
        let slide = a.object(reference(node, 2)?, 5)?;
        deck.begin()?;
        for r in repeated(slide, 7, 4096)? {
            let Some((kind, item)) = a.get(number(r, 1)?)? else {
                continue;
            };
            match kind {
                7 | 2011 => {
                    let shape = if kind == 7 { bytes(item, 1)? } else { item };
                    let Some(Value::Bytes(storage)) = iwa::find(shape, 2)? else {
                        continue;
                    };
                    let Some((2001, body)) = a.get(number(storage, 1)?)? else {
                        continue;
                    };
                    let title = kind == 7 && iwa::optional(item, 2)? == Some(2);
                    deck.push(
                        binary_rect(shape, 3).ok(),
                        title,
                        iwa::storage(body)?,
                        &mut budget,
                    )?;
                }
                6000 => {
                    let table = tables::binary_table(a, item, "", &mut budget)?;
                    deck.push(
                        binary_rect(item, 2).ok(),
                        false,
                        table_text(table)?,
                        &mut budget,
                    )?;
                }
                _ => (),
            }
        }
    }
    Ok(deck)
}
